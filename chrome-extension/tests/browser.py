"""End-to-end proof. Only the installed extension can mount Pip in this browser."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import sys
import tempfile
from threading import Event
from unittest.mock import patch
from zipfile import ZipFile

from playwright.sync_api import sync_playwright, expect
from toolbar import invoke, pin
from replies import exercise_replies

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from demo import API_PORT, DESK_PATH, HOST, ROOT, URL, demo, serve
from backend.api.server import PipApp, create_server

EXT = HERE / "dist/unpacked"
OUT = HERE / "artifacts"
OUT.mkdir(exist_ok=True)
events = []
waiting = Event()
resume = Event()
resume.set()
handle = PipApp.handle


def observe(self, method, path, payload=None):
    events.append((method, path, payload))
    if path == "/api/v1/notice" and not resume.is_set():
        waiting.set()
        assert resume.wait(8), "Test held a reply too long"
    return handle(self, method, path, payload)


def notices():
    return [body for _, path, body in events if path == "/api/v1/notice"]


@contextmanager
def browser(extension=EXT, archive_name="pip.zip"):
    assert sys.platform == "win32", "Toolbar automation requires a Windows test host"
    if archive_name:
        with ZipFile(HERE / "dist" / archive_name) as archive:
            assert set(archive.namelist()) == {p.name for p in extension.iterdir()}
            for name in archive.namelist():
                assert archive.read(name) == (extension / name).read_bytes()
    with tempfile.TemporaryDirectory(dir=OUT) as profile, sync_playwright() as pw:
        exe = Path(os.environ.get("PIP_CHROMIUM", pw.chromium.executable_path))
        if not exe.is_file():
            raise SystemExit("Set PIP_CHROMIUM to a Playwright Chromium executable.")
        context = pw.chromium.launch_persistent_context(
            str(Path(profile).resolve()), executable_path=str(exe), headless=False,
            viewport={"width": 1360, "height": 900}, timeout=45000,
            args=["--headless=new", "--force-renderer-accessibility", "--disable-background-networking",
                  "--disable-sync", "--no-proxy-server", "--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1",
                  f"--disable-extensions-except={extension}", f"--load-extension={extension}"])
        try:
            context.set_default_timeout(20000)
            yield context
        finally:
            resume.set()
            context.close()


def run():
    with demo(offline=True), browser() as ctx, patch.object(PipApp, "handle", observe):
        page = ctx.pages[0]
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        pid = pin(ctx, page)
        print(f"Chromium {ctx.browser.version}, fresh profile, packaged MV3 extension", flush=True)

        def toolbar(title="Pip added"):
            invoke(ctx, page, pid, title)

        def fresh(activate=True):
            response = page.goto(URL)
            body = response.body()
            assert body == (ROOT / DESK_PATH[1:]).read_bytes(), (response.status, len(body))
            expect(page.locator("#pip-extension-root")).to_have_count(0)
            page.evaluate("""() => {
                window.saves = []
                for (const id of ['saveDate','saveDraft']) {
                    document.getElementById(id).addEventListener('click', () => window.saves.push(id), true)
                }
            }""")
            if activate:
                toolbar()
                expect(watch).to_have_attribute("aria-checked", "false")
                expect(page.locator("#pip-extension-root .pip-tools, #pip-extension-root .pip-panel")).to_have_count(0)

        def saves():
            return page.evaluate("window.saves")

        def read(case="204"):
            page.locator("#queue button", has_text="INV-" + case).click()
            page.locator("#read").click()

        def quiet():
            page.wait_for_timeout(1150)
            expect(pill).to_be_hidden()

        def shot(name):
            page.screenshot(path=OUT / (name + ".png"), animations="disabled")

        def preview(case="204"):
            read(case)
            expect(review).to_be_visible(timeout=6000)
            review.click()
            expect(approve).to_be_visible()

        watch = page.locator(".pip-watch")
        pill = page.locator(".pip-pill")
        review = page.get_by_role("button", name="Review", exact=True)
        approve = page.get_by_role("button", name="Approve", exact=True)
        date = page.locator("#date")
        body = page.locator("#body")

        with serve(create_server(HOST, API_PORT)):
            fresh()
            expect(page.locator("#pip-try-reply")).to_have_count(0)
            watch.click()

            def inspect_offer(field, value, quote):
                expect(review).to_be_visible()
                review.click()
                expect(approve).to_be_visible()
                expect(page.locator(".pip-card blockquote")).to_contain_text(quote)
                return approve.element_handle()

            def cancelled(stale):
                expect(pill).to_be_hidden()
                assert not stale.evaluate("el => el.isConnected")
                assert not saves()

            exercise_replies(page, notices=notices, waiting=waiting, resume=resume,
                             inspect_offer=inspect_offer, cancelled=cancelled, saves=saves)
            expect(page.locator(".pip-mascot .pip-ears")).to_have_count(1)
            expect(page.locator(".pip-card .what .lbl")).to_have_text("WHAT")
            date.fill("")
            expect(approve).to_be_disabled()
            expect(page.locator(".pip-card .what")).not_to_contain_text("2026-12-21")
            assert not saves()
            date.fill("2026-12-22")
            expect(page.locator(".pip-card")).to_contain_text("2026-12-22")
            expect(pill).to_contain_text("2026-12-22")
            # Test the shared narrow layout with the extension's own shadow styles applied.
            original_size = page.viewport_size
            for width in (320, 580, 760, 1080, original_size["width"]):
                page.set_viewport_size({**original_size, "width": width})
                for control in (pill, approve, page.locator('[data-action="wave_off"]'),
                                page.locator(".pip-badge"), page.locator(".pip-card")):
                    expect(control).to_be_in_viewport(ratio=1)
            print("PASS review controls, trust card and Simulated badge fit 320–1360px", flush=True)
            shot("custom-reply")
            approve.dblclick()
            expect(page.locator("#status")).to_have_text("Status: Follow-up on 2026-12-22")
            assert saves() == ["saveDate"]
            print("PASS custom reply · edited 22 Dec, exactly one verified Save", flush=True)
            events.clear()
            fresh(False)
            shot("01-original")
            toolbar()
            toolbar("Pip is already here")
            expect(watch).to_have_count(1)
            expect(watch).to_have_attribute("aria-checked", "false")
            expect(page.locator("html")).to_have_attribute("data-pip-surface", "extension")
            read()
            quiet()
            assert not events and not saves()
            watch.click()
            page.locator("#read").click()
            expect(review).to_be_visible()
            expect(date).to_have_value("")
            expect(watch).to_contain_text("Local mock API")
            expect(pill).to_contain_text("Simulated")
            assert len(notices()) == 1 and notices()[0]["idle_ms"] >= 600
            shot("02-offer")
            review.dblclick()
            assert not saves(), "Double-clicking Review must not approve"
            expect(date).to_have_attribute("data-pip-ghost", "true")
            expect(page.locator(".pip-card")).to_contain_text("We will pay this Friday")
            shot("03-ghost")
            date.fill("2026-12-17")
            expect(page.locator(".pip-card")).to_contain_text("2026-12-17")
            shot("04-edited")
            approve.dblclick()
            page.keyboard.press("Alt+ArrowRight")
            expect(page.locator("#status")).to_have_text("Status: Follow-up on 2026-12-17")
            expect(page.locator("#notice")).to_have_text("Saved locally.")
            expect(pill).to_contain_text("Saved locally")
            assert saves() == ["saveDate"]
            shot("05-approved")
            print("PASS repeated toolbar, watch off, real notice, edited INV-204, double click + key = 1 save", flush=True)

            page.wait_for_timeout(1050)  # shared detector suppresses offers for 1s after editing
            read("118")
            expect(review).to_be_visible()
            page.keyboard.press("Escape")
            expect(pill).to_contain_text("INV-118 muted")
            shot("06-muted")
            before = len(events)
            read("118")
            quiet()
            assert len(events) == before and saves() == ["saveDate"]
            print("PASS INV-118 wave-off persisted on reopen", flush=True)

            fresh()
            watch.click()
            read()
            page.locator("#draft summary").click()
            body.fill("Synthetic operator note")
            before = len(events)
            quiet()
            assert len(events) == before
            expect(body).to_have_value("Synthetic operator note")
            preview()
            expect(date).to_have_attribute("data-pip-ghost", "true")
            page.locator("#queue button", has_text="INV-118").click()
            expect(pill).to_be_hidden()
            expect(date).to_have_value("")
            expect(body).to_have_value("")
            page.keyboard.press("Alt+ArrowRight")
            assert not saves()
            print("PASS typing suppressed notice, switching case cleared review without saving", flush=True)

            for reason in ("switch", "off", "dismiss"):
                waiting.clear()
                resume.clear()
                read()
                assert waiting.wait(5)
                if reason == "switch":
                    page.locator("#queue button", has_text="INV-118").click()
                elif reason == "off":
                    watch.click()
                else:
                    page.keyboard.press("Escape")
                resume.set()
                if reason == "dismiss":
                    read()
                quiet()
                expect(date).to_have_value("")
                assert not saves()
                if reason == "off":
                    watch.click()
            assert notices()[-1]["case_id"] == "INV-204"
            count = len(events)
            read()
            quiet()
            assert len(events) == count
            print("PASS delayed responses rejected after switch, disabling, and dismissal", flush=True)

            preview("118")
            assert notices()[-1]["waved_off_cases"] == ["INV-204"]
            expect(body).to_have_attribute("data-pip-ghost", "true")
            body.fill("Synthetic draft for Alder Studio.")
            page.keyboard.press("Enter")
            expect(approve).to_be_visible()
            assert not saves()
            approve.click()
            expect(page.locator("#status")).to_have_text("Status: Reminder drafted")
            assert saves() == ["saveDraft"]
            shot("07-draft")
            print("PASS edited draft saved once, no send", flush=True)

            fresh(False)
            before = len(events)
            page.evaluate("document.documentElement.dataset.pipSurface = 'demo-site'")
            for _ in range(2):
                toolbar("This page already has Pip")
            read()
            quiet()
            expect(page.locator("#pip-extension-root, .pip-watch, .pip-dock")).to_have_count(0)
            expect(page.locator("html")).to_have_attribute("data-pip-surface", "demo-site")
            assert len(events) == before and not saves()
            print("PASS synthetic demo-site marker × 2: 0 UI, 0 requests, 0 saves", flush=True)

            fresh()
            watch.click()
            preview()
            before = len(events)
            # Mount the real #26 renderer late, in a test fixture only. Serve exactly its
            # checked-in dependencies to this page without broadening the demo server.
            modules = ["browser/" + name + ".js" for name in ("pip-browser", "ghost-overlay", "notice", "api-client")]
            modules.extend("desktop/" + name + ".mjs" for name in ("keys", "pill-state", "pip-ui"))
            for name in modules:
                page.route(URL.removesuffix(DESK_PATH) + "/" + name,
                           lambda route, request=None, *, path=ROOT / name: route.fulfill(path=path, content_type="text/javascript"))
            page.evaluate("""async () => {
                const {mountPipBrowser} = await import('/browser/pip-browser.js')
                mountPipBrowser({cssHref:false, watching:false})
            }""")
            expect(page.locator("#pip-extension-root")).to_have_count(0)
            expect(date).to_have_value("")
            page.keyboard.press("Alt+ArrowRight")
            toolbar("This page already has Pip")
            expect(pill).to_have_count(1)
            expect(watch).to_have_count(1)
            expect(watch).to_have_attribute("aria-checked", "false")
            assert not saves() and len(events) == before
            page.unroute_all()
            print("PASS real #26 team pill cancels review and repeated activation", flush=True)

            page.goto(URL + "?unsupported")
            toolbar("Pip only supports")
            expect(page.locator("#pip-extension-root")).to_have_count(0)
            print("PASS unsupported URL declined", flush=True)

        before = len(events)
        fresh()
        watch.click()
        page.locator("#queue button", has_text="INV-204").click()
        page.locator("#pip-try-reply").click()
        page.locator("#pip-practice-reply").fill("We'll pay on 16 December.")
        page.locator("#pip-check-reply").click()
        expect(page.locator("#pip-reply-status")).to_contain_text("Local check unavailable")
        expect(pill).to_be_hidden()
        assert not saves()
        page.locator("#pip-original-reply").click()
        page.wait_for_timeout(1100)
        preview()
        expect(watch).to_contain_text("Offline mock")
        date.fill("2026-12-18")
        watch.click()
        expect(date).to_have_value("2026-12-18")
        page.keyboard.press("Alt+ArrowRight")
        assert not saves() and len(events) == before
        watch.click()
        page.wait_for_timeout(1050)
        preview()
        approve.click()
        expect(page.locator("#status")).to_have_text("Status: Follow-up on 2026-12-14")
        assert saves() == ["saveDate"]
        shot("08-offline")
        print("PASS disconnected API, labelled fallback, disable preserves inline edit, local approval", flush=True)
        assert not errors, errors
        assert all(path in ("/api/v1/health", "/api/v1/notice") for _, path, _ in events)
        assert all("Synthetic" not in json.dumps(event) for event in notices())
        print("PASS no execution/send traffic or edit leakage. Evidence:", OUT)


if __name__ == "__main__":
    run()
