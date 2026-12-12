"""Exercise native packaging safeguards with synthetic paths, never macOS tools."""
from contextlib import ExitStack, redirect_stdout
import io
import json
import os
from pathlib import Path
import plistlib
import stat
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from zipfile import ZipFile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import bundle
import native


class PackagingTests(unittest.TestCase):
    def test_only_bundle_paths(self):
        for name in ("../profile", "/tmp/file", "Pip.app/Contents/../profile",
                     "Pip.app/Contents/C:/data", "Pip.app/Contents/Resources\\bad"):
            self.assertFalse(bundle.safe(name))

    def test_cached_components_must_match(self):
        with tempfile.TemporaryDirectory() as work, patch.object(bundle, "HERE", Path(work)):
            cache = Path(work) / "build/cache"
            cache.mkdir(parents=True)
            for name in ("electron", "python"):
                file, _ = bundle.PINS[name][ARCH]
                (cache / file).write_bytes(b"partial download")
                with self.assertRaisesRegex(ValueError, "Bad cached digest"):
                    bundle.component(name, ARCH, True)

    def test_minimum_os_for_pip(self):
        with ZipFile(ARCHIVE) as z:
            info = plistlib.loads(z.read(bundle.CONTENTS + "Info.plist"))
            self.assertEqual(info["LSMinimumSystemVersion"], "13.0")

    def test_wrong_chip_rejected(self):
        with ZipFile(ARCHIVE) as z:
            binary = z.read(bundle.CONTENTS + "MacOS/Pip")
        other = "arm64" if ARCH == "x64" else "x64"
        with self.assertRaisesRegex(ValueError, "Wrong Mach-O architecture"):
            bundle.macho(binary, "Pip", other)

    def test_nested_sign_order_covers_real_bundle(self):
        # Reconstruct only native file names from the actual ZIP. Standalone
        # binaries, including app_shim_loader, must be signed before their
        # enclosing frameworks. Apple tools and external processes stay off.
        with tempfile.TemporaryDirectory() as work, ZipFile(ARCHIVE) as z:
            root = Path(work)
            app = root / "Pip.app"
            expected = {app}
            for item in z.infolist():
                mode = item.external_attr >> 16
                if stat.S_ISLNK(mode) or not (mode & 0o111 or item.filename.endswith((".so", ".dylib"))):
                    continue
                with z.open(item) as f:
                    if f.read(4) != b"\xcf\xfa\xed\xfe":
                        continue
                path = root / item.filename
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()
                if path.parent.name == "MacOS":
                    expected.add(path.parents[2])
                elif path.parents[2].suffix == ".framework" and path.stem == path.parents[2].stem:
                    expected.add(path.parents[2])
                else:
                    expected.add(path)
            with patch.object(native, "run") as run:
                native.seal(app)
            calls = [c.args for c in run.call_args_list]
            self.assertEqual(calls.pop(), ("/usr/bin/codesign", "--verify", "--deep", "--strict", app))
            for call in calls:
                self.assertEqual(call[:-1], ("/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none"))
            signed = [call[-1] for call in calls]
            self.assertIn("app_shim_loader", {p.name for p in signed})
            self.assertCountEqual(signed, expected)
            self.assertEqual(signed[-1], app)
            for path in signed:
                for parent in path.parents:
                    if parent in expected:
                        self.assertLess(signed.index(path), signed.index(parent))

    def test_mounted_failure_always_detaches(self):
        calls = []

        def fake_run(*args, **kwargs):
            calls.append(args[1])
            if args[1] == "create":
                Path(args[-1]).touch()
            # Simulate the missing Applications alias on a damaged image.

        with tempfile.TemporaryDirectory() as work, patch.object(native, "run", fake_run), \
                patch.object(native.os, "symlink"), patch.object(native.os, "readlink", return_value="/invalid"):
            root = Path(work)
            folder = root / "volume"
            folder.mkdir()
            with self.assertRaisesRegex(ValueError, "Applications link"):
                native.make_dmg(folder, folder / "Pip.app", root, "", root, ARCH, True)
            self.assertEqual(calls, ["create", "verify", "attach", "detach"])

    def test_preflight_requires_native_mac_or_explicit_opposite_chip(self):
        with patch.object(native.sys, "platform", "win32"), self.assertRaisesRegex(ValueError, "require macOS"):
            native.preflight("arm64", True)
        with patch.object(native.sys, "platform", "darwin"), patch.object(native.platform, "machine", return_value="x86_64") as cpu, \
                patch.object(native.platform, "mac_ver", return_value=("15.8.3",)), \
                patch.object(native.subprocess, "run", return_value=Mock(stdout="0")) as sysctl, \
                patch.object(native.os, "access", return_value=True), redirect_stdout(io.StringIO()):
            native.preflight("x64")
            native.preflight("arm64", True)
            with self.assertRaisesRegex(ValueError, "native architecture"):
                native.preflight("arm64")
            with self.assertRaisesRegex(ValueError, "matching hardware"):
                native.preflight("x64", True)
            cpu.return_value = "arm64"
            native.preflight("arm64")
            native.preflight("x64", True)
            cpu.return_value = "x86_64"
            sysctl.return_value.stdout = "1"
            for arch, package_only in (("x64", False), ("arm64", True)):
                with self.assertRaisesRegex(ValueError, "Rosetta"):
                    native.preflight(arch, package_only)

    def test_package_only_cannot_launch_either_copy(self):
        # Exercise main and the actual image-control flow, replacing host tools
        # and the temporary test app's content only. An accidental launch fails.
        for package_only in (True, False):
            with self.subTest(package_only=package_only), tempfile.TemporaryDirectory() as work, ExitStack() as stack:
                root = Path(work)
                source = "a" * 40
                archive = root / "Pip.app.zip"
                with ZipFile(archive, "w") as z:
                    z.writestr(bundle.APP + "package.json", json.dumps({"source": source}))
                archive.with_name(archive.name + ".sha256").write_text(bundle.sha(archive))
                calls = []
                readlink = os.readlink

                def link(path, *args, **kwargs):
                    if Path(path).name == "Applications":
                        return "/Applications"
                    return readlink(path, *args, **kwargs)

                def fixture(app):
                    app.mkdir()
                    (app / "sample").write_bytes(b"synthetic")

                def system(*args, **kwargs):
                    self.assertIn(args[0], ("/usr/bin/ditto", "/usr/bin/codesign", "/usr/bin/hdiutil"))
                    calls.append(args[1])
                    if args[1] == "-x":
                        fixture(args[-1] / "Pip.app")
                    elif args[0] == "/usr/bin/ditto":
                        self.assertEqual(args[1].parent.name, "mount")
                        fixture(args[-1])
                    if args[1] == "create":
                        note = (args[-2] / "Install Pip.txt").read_text()
                        self.assertEqual("Not launch-tested" in note, package_only)
                        args[-1].touch()
                    if args[1] == "attach":
                        for flag in ("-readonly", "-nobrowse", "-noautoopen"):
                            self.assertIn(flag, args)
                        fixture(args[-2] / "Pip.app")
                output = stack.enter_context(redirect_stdout(io.StringIO()))
                argv = ["native.py", "--arch", ARCH, "--source-sha", source, "--zip", str(archive), "--dmg"]
                if package_only:
                    argv.append("--package-only")
                stack.enter_context(patch.object(native.sys, "argv", argv))
                stack.enter_context(patch.object(native, "HERE", root))
                stack.enter_context(patch.object(native.os, "symlink"))
                stack.enter_context(patch.object(native.os, "readlink", link))
                stack.enter_context(patch.object(native, "run", system))
                gate = stack.enter_context(patch.object(native, "preflight"))
                static = stack.enter_context(patch.object(native, "verify_layout"))
                checked = stack.enter_context(patch.object(native, "validate_app"))
                smoke = stack.enter_context(patch.object(native, "smoke"))
                native.main()
                gate.assert_called_once_with(ARCH, package_only)
                static.assert_called_once_with(archive.resolve(), ARCH)
                self.assertEqual(checked.call_count, 2)
                self.assertEqual(smoke.call_count, 0 if package_only else 2)
                self.assertEqual(calls[-1], "detach")
                self.assertIn("--force", calls)
                self.assertIn("verify", calls)
                self.assertEqual("NOT LAUNCH-TESTED" in output.getvalue(), package_only)
                self.assertEqual("package-only.dmg" in output.getvalue(), package_only)

    def test_native_smoke_requires_the_edit_and_undo(self):
        worker = Mock(stdout=json.dumps({"ready": True, "mock": True, "playbooks": 2,
                                        "watch": False, "python": [3, 13, 18]}))
        with patch.object(native, "run", side_effect=[worker, Mock(stdout=b"PIP_OFFLINE_OK")]), \
                self.assertRaisesRegex(ValueError, "edit and Undo"):
            native.smoke(HERE, HERE)

    def test_copy_fingerprint_covers_resources(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            (root / "worker.py").write_text("first")
            before = native.fingerprint(root)
            (root / "worker.py").write_text("second")
            self.assertNotEqual(before, native.fingerprint(root))


if __name__ == "__main__":
    ARCH = sys.argv.pop()
    if ARCH not in bundle.ARCH:
        raise SystemExit("Pass x64 or arm64 after building the matching ZIP")
    ARCHIVE = HERE / "dist" / ARCH / "Pip-macOS.app.zip"
    unittest.main()
