"""Offline macOS-only preflight, local ad-hoc sealing and drag-to-Applications DMG."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from bundle import APP, checksum, macho, require, sha, verify_layout

SYSTEM = "/usr/bin:/bin:/usr/sbin:/sbin"


def run(*args, **kwargs):
    return subprocess.run([str(s) for s in args], check=True, timeout=180, **kwargs)


def preflight(arch, package_only=False):
    require(sys.platform == "darwin", "Native verification and DMG creation require macOS")
    host = platform.machine()
    require(host in ("arm64", "x86_64"), "Unsupported build host")
    matches = host == {"arm64": "arm64", "x64": "x86_64"}[arch]
    if package_only:
        require(not matches, "On matching hardware omit --package-only and run the native smoke")
    else:
        require(matches, "Select the native architecture or explicitly request --dmg --package-only")
    translated = subprocess.run(["/usr/sbin/sysctl", "-in", "sysctl.proc_translated"],
                                capture_output=True, text=True, timeout=5)
    require(translated.stdout.strip() != "1", "Use a native terminal, outside Rosetta")
    require(int(platform.mac_ver()[0].split(".")[0]) >= 13, "Electron requires macOS 13 or later")
    for tool in ("ditto", "codesign", "hdiutil", "plutil"):
        require(os.access("/usr/bin/" + tool, os.X_OK), "Missing " + tool)
    print("macOS", platform.mac_ver()[0], host, "target", arch,
          "PACKAGE ONLY · NOT LAUNCH-TESTED" if package_only else "native preflight", flush=True)


def seal(app):
    # Local ad-hoc signatures only. Do not query identities or contact Apple.
    def sign(path):
        run("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", path,
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)

    for path in sorted(app.rglob("*"), key=lambda p: -len(p.parts)):
        if path.is_symlink():
            continue
        if path.is_file() and (path.suffix in (".so", ".dylib") or path.name in (
                "python3.13", "ShipIt", "chrome_crashpad_handler", "app_shim_loader")):
            sign(path)
        elif path.suffix in (".framework", ".app") and path.is_dir():
            sign(path)
    sign(app)
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)


def validate_app(app, source, arch):
    """Read the extracted files without executing any target code."""
    resources = app / "Contents/Resources"
    run("/usr/bin/plutil", "-lint", app / "Contents/Info.plist")
    package = resources / "app"
    manifest = json.loads((resources / "Pip-files.json").read_text())
    require(json.loads((package / "package.json").read_text())["source"] == source, "Source mismatch")
    require({p.relative_to(package).as_posix() for p in package.rglob("*") if p.is_file()} == set(manifest),
            "Unexpected app payload")
    for name in manifest:
        require(sha(package / name) == manifest[name], "App file changed: " + name)
    for path in (app / "Contents/MacOS/Pip", resources / "python/bin/python3.13"):
        require(os.access(path, os.X_OK), "Missing executable permission on " + path.name)
        with path.open("rb") as binary:
            macho(binary.read(65536), path.name, arch)


def fingerprint(app):
    """Compare the full signed tree, including nested code and framework links."""
    entries = {}
    for path in app.rglob("*"):
        if path.is_symlink():
            value = ("link", os.readlink(path))
        elif path.is_file():
            value = ("file", sha(path))
        else:
            continue
        entries[path.relative_to(app).as_posix()] = value
    return entries


def smoke(app, home):
    resources = app / "Contents/Resources"
    package = resources / "app"
    exe = resources / "python/bin/python3.13"
    env = {"HOME": str(home), "PATH": SYSTEM, "MOCK_MODE": "true", "TMPDIR": str(home)}
    worker = [exe, "-I", "-S", "-B", "-X", "utf8", package / "desktop_macos/worker.py"]
    result = run(*worker, "smoke", env=env, cwd=home, stdout=subprocess.PIPE)
    require(json.loads(result.stdout) == {"ready": True, "mock": True, "playbooks": 2, "watch": False,
                                         "python": [3, 13, 18]}, "Bundled worker failed")
    # Exercise Electron's embedded Node and the exact authenticated service. This
    # exits before creating any BrowserWindow, tray, or macOS permission check.
    result = run(app / "Contents/MacOS/Pip", "--pip-offline-smoke", "--user-data-dir=" + str(home),
                 cwd=home, env=env, stdout=subprocess.PIPE)
    require(b"PIP_EDIT_UNDO_OK" in result.stdout and b"PIP_OFFLINE_OK" in result.stdout,
            "Embedded Electron / Recall edit and Undo smoke failed")
    print("Clean system PATH, bundled Python and Electron, INV-204 edited mock approval and Undo, Watch off", app, flush=True)


def make_dmg(folder, app, out, source, home, arch, package_only):
    os.symlink("/Applications", folder / "Applications")
    chip = "Apple silicon" if arch == "arm64" else "Intel"
    warning = f"{arch} package only. Not launch-tested on this architecture.\n" if package_only else ""
    (folder / "Install Pip.txt").write_text(
        f"Pip for {chip} Macs running macOS 13 or later.\n" + warning + "Drag Pip to Applications, then open Pip. The offline tutorial needs no permissions.\n"
        "Local prototype with ad-hoc signatures only. Follow your Mac's security policy.\n", encoding="utf-8")
    dmg = folder.parent / (f"Pip-macOS-{arch}-package-only.dmg" if package_only else f"Pip-macOS-{arch}.dmg")
    original = fingerprint(app)
    run("/usr/bin/hdiutil", "create", "-volname", f"Pip ({chip})", "-format", "UDZO", "-fs", "HFS+",
        "-srcfolder", folder, dmg)
    run("/usr/bin/hdiutil", "verify", dmg)
    mount = folder.parent / "mount"
    mount.mkdir()
    run("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount, dmg)
    try:
        require(os.readlink(mount / "Applications") == "/Applications", "Missing Applications link")
        mounted = mount / "Pip.app"
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", mounted)
        require(fingerprint(mounted) == original, "Mounted app differs")
        copy = folder.parent / "fresh copy/Pip.app"
        copy.parent.mkdir()
        run("/usr/bin/ditto", mounted, copy)
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", copy)
        require(fingerprint(copy) == original, "Fresh copy differs")
        validate_app(copy, source, arch)
        if not package_only:
            smoke(copy, home)
    finally:
        run("/usr/bin/hdiutil", "detach", mount)
    dest = out / dmg.name
    dmg.replace(dest)
    checksum(dest)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--arch", choices=("x64", "arm64"), required=True)
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--zip", type=Path)
    parser.add_argument("--dmg", action="store_true")
    parser.add_argument("--package-only", action="store_true",
                        help="On a different Mac chip, create and check the DMG without launching its binaries")
    args = parser.parse_args()
    if args.package_only and not args.dmg:
        parser.error("--package-only requires --dmg")
    preflight(args.arch, args.package_only)
    require(re.fullmatch("[a-f0-9]{7,40}", args.source_sha), "Invalid source SHA")
    out = HERE / "dist" / args.arch
    out.mkdir(parents=True, exist_ok=True)
    archive = (args.zip or out / "Pip-macOS.app.zip").resolve()
    digest = archive.with_name(archive.name + ".sha256").read_text().split()[0]
    require(sha(archive) == digest, "Bad ZIP checksum")
    verify_layout(archive, args.arch)
    with zipfile.ZipFile(archive) as z:
        source = json.loads(z.read(APP + "package.json"))["source"]
        require(source.startswith(args.source_sha), "Archive does not match the requested source")
    print("Source", source, "ZIP", digest, flush=True)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        folder = Path(tmp) / "Install Pip"
        folder.mkdir()
        home = Path(tmp) / "clean home"
        home.mkdir()
        run("/usr/bin/ditto", "-x", "-k", archive, folder)
        app = folder / "Pip.app"
        seal(app)
        validate_app(app, source, args.arch)
        if not args.package_only:
            smoke(app, home)
        if args.dmg:
            make_dmg(folder, app, out, source, home, args.arch, args.package_only)
        parent = Path(tempfile.mkdtemp(prefix="package-only-" if args.package_only else "verified-", dir=out))
        app.rename(parent / "Pip.app")
        if args.package_only:
            print("PACKAGE ONLY · NOT LAUNCH-TESTED. Verify on a native", args.arch, "Mac before use.")
        print("Ad-hoc only. No Developer ID or notarization.", parent / "Pip.app")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.decode(errors="replace"), file=sys.stderr)
        raise
