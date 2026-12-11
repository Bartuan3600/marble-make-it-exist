"""Exercise activeTab via a pinned toolbar action in a hidden Windows Chromium test window."""
import ctypes as c
from ctypes import wintypes as w
import re
import subprocess
import time

# Only read UI Automation elements below the fresh test browser's toolbar. No
# foregrounding, global input, real browser profiles, or extension test backdoors.
LOCATE = """
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$root = [System.Windows.Automation.AutomationElement]::FromHandle([intptr]HANDLE)
$scope = [System.Windows.Automation.TreeScope]::Descendants
$condition = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::ToolBar)
$bar = $root.FindFirst($scope, $condition)
$controls = $bar.FindAll($scope, [System.Windows.Automation.Condition]::TrueCondition)
$buttons = @($controls | Where-Object {
    $_.Current.Name -like '*Pip*' -and $_.Current.ControlType.ProgrammaticName -eq 'ControlType.Button'
})
if ($buttons.Count -ne 1) { throw 'Expected exactly one pinned Pip button' }
$r = $buttons[0].Current.BoundingRectangle
Write-Output ([int]($r.x + $r.width / 2))
Write-Output ([int]($r.y + $r.height / 2))
"""


def pin(ctx, page):
    worker = ctx.service_workers[0] if ctx.service_workers else ctx.wait_for_event("serviceworker")
    assert worker.url.endswith("/worker.js") and worker.url.startswith("chrome-extension://")
    page.goto("chrome://extensions/?id=" + worker.url.split("/")[2])
    pin_button = page.get_by_role("button", name=re.compile("Pin to toolbar|Symbolleiste anpinnen", re.I))
    pin_button.click()
    assert pin_button.get_attribute("aria-pressed") == "true"
    infos = ctx.browser.new_browser_cdp_session().send("SystemInfo.getProcessInfo")["processInfo"]
    return next(i["id"] for i in infos if i["type"] == "browser")


def invoke(ctx, page, pid, expected):
    user = c.windll.user32
    windows = []

    def owned(hwnd):
        p = w.DWORD()
        user.GetWindowThreadProcessId(hwnd, c.byref(p))
        return p.value == pid and not user.IsWindowVisible(hwnd)

    @c.WINFUNCTYPE(w.BOOL, w.HWND, w.LPARAM)
    def visit(hwnd, _):
        if owned(hwnd):
            cls = c.create_unicode_buffer(256)
            user.GetClassNameW(hwnd, cls, len(cls))
            if cls.value == "Chrome_WidgetWin_1":
                windows.append(hwnd)
        return True

    user.EnumWindows(visit, 0)
    assert len(windows) == 1, "Expected a single hidden Chromium test window"
    hwnd = windows[0]
    xy = subprocess.check_output(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", LOCATE.replace("HANDLE", str(hwnd))],
        timeout=15,
    )
    point = w.POINT(*map(int, xy.split()))
    assert user.ScreenToClient(hwnd, c.byref(point))
    for msg, flags in [(0x0200, 0), (0x0201, 1), (0x0202, 0)]:  # move, left down, left up
        assert owned(hwnd)
        assert user.PostMessageW(hwnd, msg, flags, point.x + (point.y << 16))
        page.wait_for_timeout(70)
    deadline = time.monotonic() + 6
    title = None
    while time.monotonic() < deadline:
        if ctx.service_workers:
            title = ctx.service_workers[0].evaluate("""async () => {
                const [tab] = await chrome.tabs.query({active:true, currentWindow:true});
                return chrome.action.getTitle({tabId:tab.id});
            }""")
            if title.startswith(expected):
                return
        page.wait_for_timeout(100)
    raise AssertionError(f"Expected {expected!r}, saw {title!r}")
