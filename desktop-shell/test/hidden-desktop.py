"""Launch only this test on a new, non-input Windows desktop. Never switch desktops."""
import ctypes as c
from ctypes import wintypes as w
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import uuid

if sys.platform != "win32":
    raise SystemExit("The isolated Electron test requires Windows.")

user = c.WinDLL("user32", use_last_error=True)
kernel = c.WinDLL("kernel32", use_last_error=True)


def check(ok):
    if not ok:
        raise c.WinError(c.get_last_error())
    return ok


def verify_window(hwnd, owner, name, *point):
    # Electron calls this synchronously while each app window is still hidden.
    pid = w.DWORD()
    thread = check(user.GetWindowThreadProcessId(w.HWND(hwnd), c.byref(pid)))
    user.GetThreadDesktop.restype = w.HANDLE
    desktop = check(user.GetThreadDesktop(thread))
    actual = c.create_unicode_buffer(256)
    check(user.GetUserObjectInformationW(w.HANDLE(desktop), 2, actual, c.sizeof(actual), None))
    if pid.value != owner or actual.value != name or not name.startswith("PipTest-"):
        raise SystemExit("Window isolation check failed.")
    if point:
        # Renderer-targeted events bypass Windows hit testing. Check the real
        # shape of this owned HWND before sending each overlay click.
        gdi = c.WinDLL("gdi32", use_last_error=True)
        gdi.CreateRectRgn.restype = w.HANDLE
        region = w.HANDLE(check(gdi.CreateRectRgn(0, 0, 0, 0)))
        try:
            check(user.GetWindowRgn(w.HWND(hwnd), region))
            if gdi.PtInRegion(region, 8, 8) or not gdi.PtInRegion(region, *map(int, point)):
                raise SystemExit("Unexpected overlay hit region.")
        finally:
            gdi.DeleteObject(region)


class StartupInfo(c.Structure):
    _fields_ = [
        ("cb", w.DWORD), ("reserved", w.LPWSTR), ("desktop", w.LPWSTR), ("title", w.LPWSTR),
        ("dimensionsAndFlags", w.DWORD * 8), ("show", w.WORD), ("reservedSize", w.WORD),
        ("reservedPtr", w.LPVOID), ("standardHandles", w.HANDLE * 3),
    ]


class ProcessInfo(c.Structure):
    _fields_ = [("process", w.HANDLE), ("thread", w.HANDLE), ("pid", w.DWORD), ("tid", w.DWORD)]


def run(profile):
    shell = Path(__file__).resolve().parents[1]
    electron = subprocess.check_output(
        [shutil.which("node.exe"), "-p", "require('electron')"], cwd=shell,
        creationflags=subprocess.CREATE_NO_WINDOW, encoding="utf-8",
    ).strip().splitlines()[-1]  # First use can print installer output before the path.
    if not Path(electron).is_absolute() or not Path(electron).is_file():
        raise FileNotFoundError("Electron did not resolve to a local executable.")
    name = "PipTest-" + uuid.uuid4().hex
    user.CreateDesktopW.restype = w.HANDLE
    # The returned desktop is never activated. No global input or screen capture.
    desktop = check(user.CreateDesktopW(name, None, None, 0, 0x01FF, None))
    try:
        env = {k: os.environ[k] for k in ("PATH", "SystemRoot", "WINDIR", "ComSpec", "ProgramFiles",
                                          "ProgramFiles(x86)") if k in os.environ}
        # Chrome needs a valid profile layout to distinguish its disposable
        # Playwright user-data-dir from the default Chrome data directory.
        env.update(TEMP=profile, TMP=profile, USERPROFILE=profile)
        for key, folder in (("APPDATA", "Roaming"), ("LOCALAPPDATA", "Local")):
            path = Path(profile, "AppData", folder)
            path.mkdir(parents=True)
            env[key] = str(path)
        env.update(PIP_TEST_DESKTOP=name, PIP_TEST_PYTHON=sys.executable)
        variables = c.create_unicode_buffer("".join(f"{k}={env[k]}\0" for k in sorted(env, key=str.upper)))
        args = [electron, str(shell / "test/local-electron.cjs"), "--user-data-dir=" + str(Path(profile, "electron"))]
        command = c.create_unicode_buffer(subprocess.list2cmdline(args))
        startup, proc = StartupInfo(), ProcessInfo()
        startup.cb = c.sizeof(startup)
        startup.desktop = name
        # CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW, with no inherited handles.
        check(kernel.CreateProcessW(electron, command, None, None, False, 0x08000400, variables,
                                    str(shell), c.byref(startup), c.byref(proc)))
        kernel.CloseHandle(w.HANDLE(proc.thread))
        process = w.HANDLE(proc.process)
        try:
            # Bound cold Electron startup separately from the service's action deadline.
            if kernel.WaitForSingleObject(process, 360000) != 0:
                kernel.TerminateProcess(process, 1)
                kernel.WaitForSingleObject(process, 5000)
                raise TimeoutError("Isolated Electron did not exit.")
            code = w.DWORD()
            check(kernel.GetExitCodeProcess(process, c.byref(code)))
            report = Path(profile, "result.txt")
            text = report.read_text("utf-8") if report.exists() else "No test report."
            print(text, flush=True)
            if code.value != 0 or not text.endswith("PASS"):
                raise SystemExit(f"Electron test failed (exit {code.value}).")
        finally:
            kernel.CloseHandle(process)
    finally:
        user.CloseDesktop(w.HANDLE(desktop))


if __name__ == "__main__":
    if len(sys.argv) in (4, 6):
        verify_window(int(sys.argv[1]), int(sys.argv[2]), *sys.argv[3:])
    elif len(sys.argv) == 1:
        with tempfile.TemporaryDirectory(prefix="pip-electron-") as directory:
            run(directory)
    else:
        raise SystemExit("Unexpected arguments.")
