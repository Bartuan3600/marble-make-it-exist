# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.59.0"]
# ///
"""A local browser, UI actions and the first checkpoint. Bring your own agent."""
from pathlib import Path
import argparse
import json
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--smoke", action="store_true", help="Headless, stop at the checkpoint")
    args = parser.parse_args()
    graph = json.loads((ROOT / "data/invoice-follow-up/workflow.json").read_text())
    with sync_playwright() as pw:
        browser = pw.chromium.launch(channel="chrome", headless=args.smoke)
        ctx = browser.new_context(offline=True, viewport={"width": 1100, "height": 820})
        page = ctx.new_page()
        page.goto((ROOT / "app/index.html").as_uri())
        page.get_by_role("button", name="INV-118 · Alder Studio").click()
        page.get_by_role("button", name="Read latest reply").click()
        assert page.get_by_role("blockquote").is_visible()
        (ROOT / "out").mkdir(exist_ok=True)
        page.screenshot(path=ROOT / "out/first-run.png")
        print("Checkpoint: " + graph["open_question"])
        print("Screenshot saved to out/first-run.png. No decision or write has been made.")
        # Your agent goes here. Inspect the UI, ask, confirm scope, resume, verify.
        if not args.smoke:
            input("Browser paused for inspection. Press Enter to close. ")
        browser.close()

if __name__ == "__main__":
    main()
