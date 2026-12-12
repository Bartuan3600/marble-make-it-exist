"""Make a reproducible macOS ZIP without extracting symlinks on Windows."""
import hashlib
import io
import json
from pathlib import Path
import plistlib
import posixpath as posix
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent
PINS = json.loads((HERE / "pins.json").read_text())
CONTENTS = "Pip.app/Contents/"
RES = CONTENTS + "Resources/"
PY = RES + "python/"
APP = RES + "app/"
BUNDLE = "local.marble.pip"
ARCH = {"x64": 0x01000007, "arm64": 0x0100000C}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def checksum(path):
    text = sha(path) + "  " + path.name + "\n"
    path.with_name(path.name + ".sha256").write_bytes(text.encode())
    print(text.strip(), flush=True)


def fetch(base, name, digest, offline):
    cache = HERE / "build/cache"
    cache.mkdir(parents=True, exist_ok=True)
    dest = cache / name
    if not dest.exists():
        require(not offline, "Offline cache missing " + name)
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            part = Path(tmp) / name
            print("Fetching", name, flush=True)
            with urllib.request.urlopen(base + name, timeout=120) as source, part.open("wb") as target:
                require(source.url.startswith("https://"), "Insecure redirect")
                shutil.copyfileobj(source, target)
            require(sha(part) == digest, "Bad upstream digest: " + name)
            part.replace(dest)
    require(not dest.is_symlink() and sha(dest) == digest, "Bad cached digest: " + name)
    return dest


def component(kind, arch, offline):
    pin = PINS[kind]
    name, digest = pin[arch]
    if not offline or (HERE / "build/cache" / pin["checksums"]).exists():
        sums = fetch(pin["base"], pin["checksums"], pin["digest"], offline)
        verified = {line.split()[1].lstrip("*"): line.split()[0] for line in sums.read_text().splitlines() if line}
        require(verified.get(name) == digest, "Upstream manifest mismatch: " + name)
    return fetch(pin["base"], name, digest, offline)


def safe(path):
    return (path.startswith(CONTENTS) and "\\" not in path and ":" not in path and
            posix.normpath(path) == path and not path.endswith("/"))


def put(out, path, data, mode=0o100644):
    require(safe(path) and path not in out.NameToInfo, "Unsafe or duplicate path: " + path)
    info = zipfile.ZipInfo(path, date_time=(2026, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = mode << 16
    out.writestr(info, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=6)


def electron(out, archive, version):
    with zipfile.ZipFile(archive) as z:
        for item in sorted(z.infolist(), key=lambda i: i.filename):
            old = item.filename
            if old in ("LICENSE", "LICENSES.chromium.html"):
                put(out, RES + "Licenses/Electron/" + old, z.read(item))
                continue
            if item.is_dir() or not old.startswith("Electron.app/Contents/"):
                continue
            path = old[len("Electron.app/Contents/"):]
            if path in ("Resources/electron.icns", "Resources/default_app.asar"):
                continue
            body = z.read(item)
            mode = item.external_attr >> 16
            if path == "MacOS/Electron":
                path = "MacOS/Pip"
            if path == "Info.plist" or (path.startswith("Frameworks/Electron Helper") and path.endswith("/Info.plist")):
                info = plistlib.loads(body)
                name = info["CFBundleName"].replace("Electron", "Pip")
                helper = path != "Info.plist"
                suffix = ".helper" + "".join("." + s.lower() for s in re.findall(r"\((\w+)\)", name))
                info.update(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=name,
                            CFBundleIdentifier=BUNDLE + (suffix if helper else ""),
                            CFBundleVersion=version, CFBundleShortVersionString=version)
                if not helper:
                    for key in list(info):
                        if key.endswith("UsageDescription"):
                            del info[key]
                    info.update(CFBundleIconFile="Pip.icns", LSMinimumSystemVersion="13.0", LSApplicationCategoryType="public.app-category.productivity",
                                NSAccessibilityUsageDescription="Pip reads selected apps only after you start Mac Watch.")
                body = plistlib.dumps(info)
            path = path.replace("Electron Helper", "Pip Helper")
            put(out, CONTENTS + path, body, mode)
    put(out, RES + "Pip.icns", (HERE / "Pip.icns").read_bytes())


def python_runtime(out, archive, node):
    # The full release includes third-party notices omitted from install_only.
    # Decompress with the build host's Node 24, never a downloaded executable.
    script = ("const fs=require('node:fs'),z=require('node:zlib');"
              "fs.createReadStream(process.argv[1]).pipe(z.createZstdDecompress()).pipe(process.stdout);")
    tar = subprocess.check_output([node, "-e", script, str(archive)])
    with tarfile.open(fileobj=io.BytesIO(tar), mode="r:") as source:
        for entry in source:
            if not entry.isfile():
                continue
            name = entry.name
            if name.startswith("python/licenses/LICENSE."):
                target = RES + "Licenses/" + name.replace("licenses/", "")
            elif name.startswith("python/install/"):
                file = name[len("python/install/"):]
                if file not in ("bin/python3.13", "lib/libpython3.13.dylib"):
                    if not file.startswith("lib/python3.13/") or not file.endswith((".py", ".so", "LICENSE.txt")):
                        continue
                    if any(s in file.split("/") for s in ("test", "tests", "site-packages", "idlelib", "tkinter",
                                                         "ensurepip", "turtledemo", "__pycache__", "venv")):
                        continue
                    if posix.basename(file).startswith(("_tkinter.", "_test", "_ctypes_test.", "_xxtest", "turtle.")):
                        continue
                target = PY + file
            else:
                continue
            put(out, target, source.extractfile(entry).read(), 0o100755 if entry.mode & 0o111 else 0o100644)


def macho(data, name, arch):
    """Check thin Mach-O headers and collect actual load commands, even on Windows."""
    require(data[:4] == b"\xcf\xfa\xed\xfe" and struct.unpack_from("<I", data, 4)[0] == ARCH[arch],
            "Wrong Mach-O architecture: " + name)
    paths, deps = [], []
    offset = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        cmd, size = struct.unpack_from("<II", data, offset)
        require(8 <= size <= len(data) - offset, "Invalid Mach-O load command: " + name)
        if cmd in (0xC, 0x80000018, 0x8000001C, 0x8000001F, 0x80000023):
            start = offset + struct.unpack_from("<I", data, offset + 8)[0]
            text = data[start:offset + size].split(b"\0", 1)[0].decode()
            (paths if cmd == 0x8000001C else deps).append(text)
        offset += size
    return paths, deps


def verify_layout(archive, arch, expected=None):
    with zipfile.ZipFile(archive) as z:
        names = set(z.namelist())
        require(len({n.casefold() for n in names}) == len(z.infolist()) and all(safe(n) for n in names),
                "Unexpected or case-colliding ZIP entries")
        for path in ["Info.plist", "MacOS/Pip", "Resources/Pip.icns", "Resources/python/bin/python3.13",
                     "Resources/python/lib/python3.13/encodings/__init__.py",
                     "Resources/Licenses/Electron/LICENSE", "Resources/Licenses/Electron/LICENSES.chromium.html",
                     "Resources/Licenses/python/LICENSE.cpython.txt", "Resources/Licenses/python/LICENSE.sqlite.txt",
                     "Resources/Licenses/python/LICENSE.openssl-3.txt"]:
            require(CONTENTS + path in names, "Missing " + path)
        for part in ("_sqlite3", "_ctypes", "_socket"):
            require(any(n.startswith(PY + "lib/python3.13/lib-dynload/" + part + ".") for n in names), "Missing " + part)
        require(not any(re.search(r"/(\.env[^/]*|node_modules|\.git|site-packages|__pycache__|default_app\.asar|"
                                  r"pip-settings\.json|[^/]*\.(?:key|p12|pfx|pem|sqlite3?|db|pyc|log))(/|$)", n, re.I)
                        for n in names), "Unexpected development content")
        for name in names:
            if name.endswith(".app/Contents/Info.plist"):
                plist = plistlib.loads(z.read(name))
                exe = posix.dirname(name) + "/MacOS/" + plist["CFBundleExecutable"]
                require(exe in names and plist["CFBundleIdentifier"].startswith(BUNDLE), "Invalid bundle " + name)
        manifest = json.loads(z.read(RES + "Pip-files.json"))
        if expected is not None:
            changed = sorted(k for k in set(manifest) | set(expected) if manifest.get(k) != expected.get(k))
            require(not changed, "Stale package or different source. Rebuild before verification: " + ", ".join(changed[:5]))
        require(set(n[len(APP):] for n in names if n.startswith(APP)) == set(manifest), "Unexpected app file")
        links, binaries = {}, {}
        for item in z.infolist():
            name, mode = item.filename, item.external_attr >> 16
            if stat.S_ISLNK(mode):
                require(name.startswith(CONTENTS + "Frameworks/") and not any(p.startswith(name + "/") for p in names),
                        "Unexpected symlink: " + name)
                target = z.read(item).decode()
                links[name] = posix.normpath(posix.join(posix.dirname(name), target))
                require(safe(links[name]) and links[name].startswith(CONTENTS + "Frameworks/"), "Escaping link: " + name)
                continue
            require(stat.S_ISREG(mode), "Invalid entry: " + name)
            if name.startswith(APP):
                require(hashlib.sha256(z.read(item)).hexdigest() == manifest[name[len(APP):]], "Changed file " + name)
            if name.endswith((".so", ".dylib", "/python3.13", "/ShipIt")) or "/MacOS/" in name or (
                    "/Frameworks/" in name and mode & 0o111):
                with z.open(item) as f:
                    data = f.read(65536)
                if data.startswith(b"\xcf\xfa\xed\xfe") or name.endswith((".so", ".dylib")) or "/MacOS/" in name:
                    binaries[name] = macho(data, name, arch)
                    if "/MacOS/" in name or name.endswith("/python3.13"):
                        require(mode & 0o111, "Non-executable " + name)
        require(PY + "bin/python3.13" in binaries and len(binaries) >= 20, "Missing native code")

        def resolve(path):
            path = posix.normpath(path)
            for _ in range(10):
                alias = next((p for p in links if path == p or path.startswith(p + "/")), None)
                if alias is None:
                    return path
                path = links[alias] + path[len(alias):]
            raise ValueError("Cyclic link " + path)

        for link in links:
            target = resolve(link)
            require(target in names or any(n.startswith(target + "/") for n in names), "Dangling link " + link)
        for name, (rpaths, deps) in binaries.items():
            parent = posix.dirname(name)
            expand = lambda p: p.replace("@loader_path", parent).replace("@executable_path", parent)
            for dep in deps:
                if dep.startswith(("/System/Library/", "/usr/lib/")):
                    continue
                candidates = [expand(dep)]
                if dep.startswith("@rpath/"):
                    # Framework dependencies can inherit the main executable's LC_RPATH.
                    roots = [expand(p) for p in rpaths]
                    if "/Frameworks/" in name:
                        roots.append(CONTENTS + "Frameworks")
                    candidates = [posix.join(p, dep[len("@rpath/"):]) for p in roots]
                require(any(resolve(p) in binaries for p in candidates), "Unresolved " + dep + " for " + name)
        require(z.testzip() is None, "ZIP CRC mismatch")
        print(f"{arch}: {len(names)} files, {len(binaries)} Mach-O images, {len(links)} symlinks, "
              f"{len(manifest)} allowlisted app files. Static dependencies resolved.", flush=True)


def build(stage, arch, node, offline):
    require(arch in ARCH, "Unknown architecture")
    runtime = component("python", arch, offline)
    shell = component("electron", arch, offline)
    manifest = json.loads((stage / "files.json").read_text())
    meta = json.loads((stage / "app/package.json").read_text())
    out = HERE / "dist" / arch
    out.mkdir(parents=True, exist_ok=True)
    destination = out / "Pip-macOS.app.zip"
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as z:
        electron(z, shell, meta["version"])
        python_runtime(z, runtime, node)
        for name in sorted(manifest):
            put(z, APP + name, (stage / "app" / name).read_bytes())
        put(z, RES + "Pip-files.json", json.dumps(manifest, sort_keys=True).encode())
        put(z, RES + "Licenses/upstream.json", (HERE / "pins.json").read_text().encode())
    verify_layout(archive, arch, manifest)
    temp = stage / destination.name
    archive.seek(0)
    with temp.open("wb") as stream:
        shutil.copyfileobj(archive, stream, 1024 * 1024)
    temp.replace(destination)
    print("Source", meta["source"], destination, flush=True)
    checksum(destination)


if __name__ == "__main__":
    if sys.argv[1] == "--verify":
        path = Path(sys.argv[2])
        verify_layout(path, sys.argv[3], json.loads(Path(sys.argv[4]).read_text()))
        digest = sha(path)
        require(path.with_name(path.name + ".sha256").read_text().split()[0] == digest, "ZIP checksum mismatch")
        print(digest, path)
    else:
        build(Path(sys.argv[1]), sys.argv[2], sys.argv[3], "--offline" in sys.argv)
