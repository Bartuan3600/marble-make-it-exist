# /// script
# requires-python = ">=3.10"
# dependencies = ["openai-agents==0.27.0"]
# ///
"""One disposable practice desktop. OpenAI decides; trycua/cua looks and clicks."""

import argparse
import base64
import json
import os
import secrets
import subprocess
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from agents import Agent, ModelSettings, RunConfig, Runner, ToolOutputImage, function_tool

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "data/purchase-routing"
IMAGE = (
    "ghcr.io/trycua/linux@sha256:a54f40c5d5153d7d93b401081282d0aadc143bfb4352ea4efe65a3b135a0ae01"
)


def run(case, live):
    def docker(*args):
        return subprocess.check_output(["docker", *args], timeout=300)

    box = (
        docker(
            "run",
            "-d",
            "--rm",
            "--network",
            "none",
            "-e",
            "CUA_RESOLUTION=1200x750",
            "-e",
            "CUA_TELEMETRY=0",
            "-e",
            "CUA_ENV_TOKEN=" + secrets.token_hex(24),
            IMAGE,
        )
        .decode()
        .strip()
    )
    try:

        def guest(*args):
            return docker("exec", box, *args)

        def cua(*args):
            return guest("cua", "do", "--no-record", *args)

        def title():
            return guest("xdotool", "getactivewindow", "getwindowname").decode().strip()

        with TemporaryDirectory() as tmp:
            desk = Path(tmp) / "desk.html"
            desk.write_text(
                (ROOT / "app/purchase/desk.html")
                .read_text()
                .replace("/*CASE*/ null", json.dumps(case).replace("<", r"\u003c"))
            )
            docker("cp", str(desk), box + ":/tmp/desk.html")
        for _ in range(60):
            if guest("sh", "-c", "test -S /tmp/.X11-unix/X1 && echo ready || true").strip():
                break
            time.sleep(1)
        cua("switch", "url", "http://127.0.0.1:3211")
        docker(
            "exec",
            "-du",
            "cua",
            "-e",
            "HOME=/home/cua",
            box,
            "chromium",
            "--kiosk",
            "--no-first-run",
            "--disable-session-crashed-bubble",
            "--force-device-scale-factor=1",
            "--user-data-dir=/tmp/marble-profile",
            "file:///tmp/desk.html",
        )
        for _ in range(60):
            if (
                "Marble purchase desk"
                in guest(
                    "sh", "-c", "xdotool getactivewindow getwindowname 2>/dev/null || true"
                ).decode()
            ):
                break
            time.sleep(1)
        else:
            raise RuntimeError("Practice desk did not open")
        consulted = False

        def observe():
            """Look at the current practice desktop (screenshot in pixels)."""
            cua("screenshot", "--save", "/tmp/view.png")
            return ToolOutputImage(
                image_url="data:image/png;base64,"
                + base64.b64encode(guest("cat", "/tmp/view.png")).decode()
            )

        def click(x: int, y: int) -> str:
            """Left-click a practice desk control in screenshot pixels."""
            inspect = 225 <= y < 283 and any(left <= x < left + 205 for left in (40, 270))
            route = 425 <= y < 483 and any(left <= x < left + 205 for left in (40, 270, 500))
            if "Marble purchase desk" not in title() or not (inspect or (route and consulted)):
                return "Blocked. Only desk controls are available; ask the operator before routing."
            cua("click", str(x), str(y))
            if route:
                for _ in range(25):
                    if " → " in title():
                        break
                    time.sleep(0.1)
                else:
                    return "No receipt appeared. Inspect the screen before continuing."
            return "Clicked. Inspect the screen to verify."

        def ask_operator(question: str) -> str:
            """Ask a focused question and get a case-only instruction from the human."""
            nonlocal consulted
            answer = input(f"Agent: {question}\nYour answer (blank to stop): ").strip()
            consulted = bool(answer)
            if not consulted:
                raise SystemExit("Stopped without routing this draft.")
            return answer

        if live:
            agent = Agent(
                name="Purchasing trainee",
                model=os.getenv("OPENAI_CUA_MODEL", "gpt-6.2-sol"),
                tools=[function_tool(observe), function_tool(click), function_tool(ask_operator)],
                model_settings=ModelSettings(store=False, parallel_tool_calls=False),
                instructions="Inspect the desk and both panels using screenshots and clicks. "
                "Name the facts you saw and ask the operator which queue to use and why. Apply their answer "
                "only to this draft, then verify the receipt on screen. Stop without routing if their answer is unclear.",
            )
            result = Runner.run_sync(
                agent,
                (DATA / "workflow.json").read_text(),
                max_turns=20,
                run_config=RunConfig(tracing_disabled=True),
            )
            print(result.final_output)
        else:
            trace = json.loads((DATA / "rollouts" / (case["id"] + ".json")).read_text())
            observe()
            for e in trace["events"]:
                if e["type"] == "click":
                    click(e["x"], e["y"])
                elif e["target"] == "Operator confirms route":
                    print("Simulated operator:", trace["operator_feedback"])
                    consulted = True
            if trace["expected_receipt"] not in title():
                raise RuntimeError("Missing replay receipt: " + title())
        print("Desktop:", title())
    finally:
        docker("stop", box)  # Only the disposable container created by this invocation.


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--case", default="P-104", choices=["P-101", "P-102", "P-103", "P-104"])
    cli.add_argument(
        "--live", action="store_true", help="Send synthetic screenshots and your answers to OpenAI"
    )
    args = cli.parse_args()
    if args.live and not os.getenv("OPENAI_API_KEY"):
        cli.error("--live requires OPENAI_API_KEY; omit it for the keyless replay")
    cases = json.loads((ROOT / "app/purchase/cases.json").read_text())
    print(f"Starting local practice desktop for {args.case}...", flush=True)
    run(next(c for c in cases if c["id"] == args.case), args.live)
