"""Hidden Windows Chromium. Real toolbar + tab, disposable loopback transport and shared pill harness."""
from contextlib import contextmanager
import json
import os
from queue import Queue
from pathlib import Path
import subprocess
import tempfile
from threading import Thread
from time import monotonic
from unittest.mock import patch

from browser import (browser, demo, DESK_PATH, events, expect, HERE, invoke, notices, observe, OUT,
                     pin, PipApp, resume, ROOT, URL, waiting)
from replies import exercise_replies


@contextmanager
def receiver():
    with tempfile.TemporaryDirectory(prefix="bridge-", dir=OUT) as directory:
        session = Path(directory) / "session.json"
        extension = Path(directory) / "extension"
        proc = subprocess.Popen(["node", "tests/harness.mjs", str(session)], cwd=HERE, text=True,
                                encoding="utf-8", stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                creationflags=subprocess.CREATE_NO_WINDOW)
        inbox, history = Queue(), []

        def collect():
            for line in proc.stdout:
                inbox.put(json.loads(line))

        thread = Thread(target=collect, daemon=True)
        thread.start()

        def wait(predicate):
            deadline = monotonic() + 6
            while monotonic() < deadline:
                event = inbox.get(timeout=max(0.01, deadline - monotonic()))
                history.append(event)
                if predicate(event):
                    return event
            raise AssertionError("Desktop never received the expected event")

        def command(action, view=None):
            data = {"action": action}
            if view:
                data.update(revision=view["revision"], binding=view["binding"])
            proc.stdin.write(json.dumps(data) + "\n")
            proc.stdin.flush()
            if action != "pause":
                result = wait(lambda e: "forwarded" in e)
                assert result["replay"] is False
                return result["forwarded"]

        try:
            wait(lambda e: e.get("ready"))
            subprocess.run(["node", "build.mjs", "--loopback-test", str(extension)], cwd=HERE,
                           check=True, timeout=30, creationflags=subprocess.CREATE_NO_WINDOW)
            yield extension, wait, command, history
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
            thread.join(timeout=2)
            proc.stdout.close()
            assert proc.returncode == 0 and not session.exists()


def presenter(browser):
    # A separate hidden context paints the actual shared renderer. There is no Electron IPC here.
    window = browser.new_context()
    panel = window.new_page()
    panel.set_default_timeout(5000)
    base = "http://127.0.0.1:48088"
    files = {"/desktop/" + name + ".mjs": ROOT / "desktop" / (name + ".mjs")
             for name in ("keys", "pip-ui", "pill-state")}
    shell = ROOT / "desktop-shell"
    use_overlay = (shell / "overlay.mjs").is_file()
    if use_overlay:
        files["/desktop-shell/overlay.mjs"] = shell / "overlay.mjs"

    def local(route, request=None):
        path = route.request.url.removeprefix(base)
        if path in files:
            route.fulfill(path=files[path], content_type="text/javascript")
        elif path == "/":
            route.fulfill(body="<title>Desktop presenter test harness</title><body>Simulated · Test harness</body>",
                          content_type="text/html")
        else:
            route.abort()

    panel.route("**/*", local)
    panel.goto(base)
    panel.add_style_tag(path=ROOT / "desktop/pip.css")
    if use_overlay:
        # On main with #35, exercise the actual overlay module. Substitute its preload only.
        panel.add_style_tag(path=shell / "overlay.css")
        panel.evaluate("""async () => {
            let paintOverlay, sequence = 0, current
            window.pipOverlay = {
                windows: true, layout() {}, onPaint(fn) { paintOverlay = fn },
                action(action, seq) {
                    if (seq === sequence) window.clickMessage = {action, ...current}
                }
            }
            await import('/desktop-shell/overlay.mjs')
            document.querySelector('.pip-watch').hidden = true
            window.paint = view => {
                current = view
                window.clickMessage = null
                paintOverlay({revision: ++sequence, state: view.state, settings: {}})
                const button = document.querySelector('[data-action="accept"]')
                if (button) button.textContent = view.state.detailsOpen ? "Approve" : "Review"
            }
        }""")
        print("Using desktop-shell/overlay.mjs with a TEST preload", flush=True)
        return panel
    panel.evaluate("""async () => {
        const {mountPip} = await import('/desktop/pip-ui.mjs')
        window.paint = view => {
            window.ui?.destroy()
            window.clickMessage = null
            const send = action => () => { window.clickMessage = {action, ...view} }
            window.ui = mountPip({
                getState: () => view.state, subscribe: () => () => {},
                accept: send("accept"), waveOff: send("waveOff"),
                openDetails: () => {}, toggleDetails: send("toggleDetails")
            }, {listenKeys:false})
            ui.watch.remove()
            const button = ui.pill.querySelector('[data-action="accept"]')
            if (button) button.textContent = view.state.detailsOpen ? "Approve" : "Review"
        }
    }""")
    return panel


def connected():
    with receiver() as (extension, wait, command, history), browser(extension, None) as ctx:
        page = ctx.pages[0]
        pid = pin(ctx, page)
        print("Loaded Chromium", ctx.browser.version, "· TEST loopback presenter, no Electron", flush=True)
        page.add_init_script("""(() => {
            window.saves = []
            document.addEventListener('click', e => {
                if (['saveDate','saveDraft'].includes(e.target.id)) window.saves.push(e.target.id)
            }, true)
        })()""")
        assert page.goto(URL).body() == (ROOT / DESK_PATH[1:]).read_bytes()
        page.evaluate("document.documentElement.dataset.pipSurface = 'demo-site'")
        watch = page.locator(".pip-watch")
        date = page.locator("#date")

        def saves():
            return page.evaluate("window.saves")

        def read(case="204"):
            page.locator("#queue button", has_text="INV-" + case).click()
            page.locator("#read").click()

        def view(mode="offer", details=False, date=None):
            def matches(e):
                state = (e.get("view") or {}).get("state")
                return (state and state["mode"] == mode and state["detailsOpen"] == details and
                        (not date or state["proposal"]["ghost_fields"][0]["value"] == date))
            return wait(matches)["view"]

        def click(current, label):
            panel.evaluate("v => paint(v)", current)
            expect(panel.locator(".pip-pill")).to_have_count(1)
            expect(panel.locator(".pip-pill")).to_contain_text("Simulated")
            panel.get_by_role("button", name=label, exact=True).click()
            msg = panel.evaluate("window.clickMessage")
            assert command(msg["action"], msg)

        def review():
            read()
            click(view(), "Review")
            expect(date).to_have_attribute("data-pip-ghost", "true")
            return view(details=True)

        def connect():
            watch.click()
            expect(watch).to_contain_text("Watch ON · Desktop", timeout=5500)
            expect(page.locator(".pip-dock,.pip-pill")).to_have_count(0)

        for _ in range(2):
            invoke(ctx, page, pid, "This page already has Pip")
        read()
        page.wait_for_timeout(900)
        expect(page.locator("#pip-extension-root, .pip-watch, .pip-dock")).to_have_count(0)
        assert not events, [path for _, path, _ in events]
        assert not saves(), saves()
        page.evaluate("delete document.documentElement.dataset.pipSurface")
        invoke(ctx, page, pid, "Pip added")
        invoke(ctx, page, pid, "Pip is already here")
        expect(watch).to_have_attribute("aria-checked", "false")
        read()
        page.wait_for_timeout(900)
        assert not events, [path for _, path, _ in events]
        assert not saves(), saves()
        print("PASS demo-site × 2, repeated toolbar, Watch off · 0 requests/saves", flush=True)
        panel = presenter(ctx.browser)
        connect()

        def inspect_offer(field, value, quote):
            incoming = view()
            proposal = incoming["state"]["proposal"]
            assert "evidence_quote" not in proposal
            assert proposal["ghost_fields"][0]["field_id"] == field
            if value:
                assert proposal["ghost_fields"][0]["value"] == value
            click(incoming, "Review")
            return view(details=True, date=value)

        def cancelled(stale):
            wait(lambda e: e.get("view", 1) is None)
            assert not command("accept", stale)

        token, previous = exercise_replies(page, notices=notices, waiting=waiting, resume=resume,
                                           inspect_offer=inspect_offer, cancelled=cancelled, saves=saves)
        assert token not in json.dumps(history)
        assert sum(1 for e in history if e.get("view") and e["view"]["state"]["mode"] == "offer"
                   and not e["view"]["state"]["detailsOpen"]) == 3
        date.fill("")
        empty = view(details=True)
        assert not empty["state"]["canApprove"] and not command("accept", empty) and not saves()
        date.fill("2026-12-17")
        edited = view(details=True, date="2026-12-17")
        assert not command("accept", previous)
        page.keyboard.press("Alt+ArrowRight")
        assert not saves()
        click(edited, "Approve")
        done = view(mode="done")
        assert done["state"]["receipt"]["receipt_text"] == "Follow-up on 2026-12-17"
        expect(page.locator("#status")).to_have_text("Status: Follow-up on 2026-12-17")
        assert wait(lambda e: "item" in e)["item"]["caseId"] == "INV-204"
        assert saves() == ["saveDate"]
        print("PASS presenter Review → edit → Approve + replay · INV-204 exactly 1 verified save", flush=True)

        page.wait_for_timeout(1100)
        read("118")
        click(view(), "Not now")
        view(mode="waved_off")
        wait(lambda e: "item" in e)
        before = len(events)
        read("118")
        page.wait_for_timeout(1100)
        assert len(events) == before
        assert saves() == ["saveDate"]
        # The same document retains its cooldown. A new document requires another toolbar opt-in.
        panel.context.close()
        page.reload()
        invoke(ctx, page, pid, "Pip added")
        panel = presenter(ctx.browser)
        connect()
        first = review()
        page.locator("#queue button", has_text="INV-118").click()
        expect(date).to_have_value("")
        wait(lambda e: e.get("view", 1) is None)
        assert not command("accept", first)
        other = review()
        second = ctx.new_page()
        second.bring_to_front()
        wait(lambda e: e.get("view", 1) is None)
        assert not command("accept", other)
        second.close()
        expect(watch).to_have_attribute("aria-checked", "false")
        expect(date).to_have_value("")
        connect()
        fresh = review()
        assert first["revision"] == fresh["revision"] and first["binding"] != fresh["binding"]
        assert not command("accept", first)
        command("pause")
        expect(watch).to_have_attribute("aria-checked", "false")
        expect(date).to_have_value("")
        assert not command("accept", fresh)
        expect(page.locator("#status")).to_have_text("Status: Open")
        connect()
        read("118")
        click(view(), "Review")
        draft = view(details=True)
        page.locator("#body").fill("Private test edit")
        changed = view(details=True)
        assert changed["revision"] > draft["revision"] and not command("accept", draft)
        assert "Private test edit" not in json.dumps(history + events)
        watch.click()
        expect(page.locator("#body")).to_have_value("Private test edit")
        wait(lambda e: e.get("view", 1) is None)
        assert not command("accept", changed)
        page.wait_for_timeout(1100)
        connect()
        late = review()
        page.evaluate("document.body.insertAdjacentHTML('beforeend', '<div data-pip-ui=1></div>')")
        expect(watch).to_have_count(0)
        expect(date).to_have_value("")
        wait(lambda e: e.get("view", 1) is None)
        assert not command("accept", late)
        assert not saves()
        assert len([e for e in history if "item" in e]) == 2
        assert all(path in ("/api/v1/health", "/api/v1/notice") for _, path, _ in events)
        print("PASS wave-off, case/tab switch, repeated revision, disconnect and late pill all fail closed", flush=True)
        panel.context.close()


def missing_host():
    directory = HERE / "dist/paired"
    manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["permissions"] == ["activeTab", "scripting", "nativeMessaging"]
    assert "host_permissions" not in manifest and "content_scripts" not in manifest
    assert "connect-src 'none'" in manifest["content_security_policy"]["extension_pages"]
    worker = (directory / "worker.js").read_text(encoding="utf-8")
    assert "connectNative" in worker and "Bearer " not in worker
    with browser(directory, "pip-paired.zip") as ctx:
        page = ctx.pages[0]
        pid = pin(ctx, page)
        # No DNS or public traffic. Present byte-identical HTML at a deliberately unsupported URL.
        hosted = "https://pip-desk.pages.dev/"
        page.route("**/*", lambda route, request=None: route.fulfill(path=ROOT / DESK_PATH[1:], content_type="text/html")
                   if route.request.url == hosted else route.abort())
        page.goto(hosted)
        invoke(ctx, page, pid, "Pip only supports")
        expect(page.locator("#pip-extension-root")).to_have_count(0)
        page.unroute_all()
        if os.getenv("PIP_TEST_DEMO_SITE") == "1":
            # Serve the current checkout's compiled demo at the otherwise eligible URL.
            site = ROOT / "demo-site/dist/index.html"
            assert site.is_file(), "Build the current demo-site first"
            page.route("**/*", lambda route, request=None: route.fulfill(path=site, content_type="text/html")
                       if route.request.url == URL else route.abort())
            before = len(events)
            assert page.goto(URL).body() == site.read_bytes()
            for _ in range(2):
                invoke(ctx, page, pid, "This page already has Pip")
            expect(page.locator("html")).to_have_attribute("data-pip-surface", "demo-site")
            expect(page.locator("#pip-extension-root")).to_have_count(0)
            assert len(events) == before
            page.unroute_all()
            print("PASS built demo site × 2 at eligible URL · ownership retained", flush=True)
        page.goto(URL)
        invoke(ctx, page, pid, "Pip added")
        watch = page.locator(".pip-watch")
        watch.click()
        expect(watch).to_contain_text("Desktop disconnected · Watch OFF", timeout=6000)
        expect(page.locator(".pip-dock")).to_have_count(0)
        print("PASS packaged native build without registered host · disarmed, no fallback pill", flush=True)


if __name__ == "__main__":
    with demo(), patch.object(PipApp, "handle", observe):
        connected()
        missing_host()
