"""`python3 -m backend.watch` entry point: flags, safety checks, wiring."""

from __future__ import annotations

import argparse
import os
import signal
import subprocess
import sys
import threading
import time
import uuid
from typing import Callable, Dict, List, Optional, Tuple
from urllib.parse import urlsplit

from backend.watch.core import (
    DEFAULT_CASE_REGEX,
    DEFAULT_COOLDOWN_MS,
    DEFAULT_INTERVAL_MS,
    DEFAULT_MIN_TEXT_CHARS,
    DEFAULT_PAUSE_MS,
    FLOOR_MS,
    LOOPBACK_HOSTS,
    HttpPoster,
    WatchConfig,
    Watcher,
    check_base_url,
    default_base_url,
    parse_apps,
    parse_hints,
)
from backend.watch.offers import (
    DEFAULT_NOTIFY_GAP_S,
    DEFAULT_MAX_AGE_S,
    FeedServer,
    Notifier,
    OfferBoard,
    OutcomePoster,
    reminder_approval,
)

OFF_MSG = "Pip watch is OFF. Start it with --on or PIP_WATCH=1 (see backend/watch/README.md)."
NO_APPS_MSG = (
    "No apps allowed, so there is nothing to watch.\n"
    'Name the apps Pip may look at, e.g. --apps "Safari,Numbers".\n'
    "Pip reads window titles and takes screenshots only of those apps."
)


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="python3 -m backend.watch", description=__doc__)
    p.add_argument("--on", action="store_true", help="turn watching on (or PIP_WATCH=1)")
    p.add_argument("--all-apps", action="store_true", help="Local text only in eligible foreground apps")
    p.add_argument("--apps", default="", help='comma list of app names, e.g. "Safari,Numbers"')
    p.add_argument("--dry-run", action="store_true", help="print events; no screenshots, no posting")
    p.add_argument("--api", default=None, help="API base URL (default http://127.0.0.1:API_PORT+PORT_OFFSET)")
    p.add_argument("--allow-remote", action="store_true", help="allow a non-loopback API host")
    p.add_argument("--pause-ms", type=int, default=DEFAULT_PAUSE_MS)
    p.add_argument("--floor-ms", type=int, default=FLOOR_MS)
    p.add_argument("--cooldown-ms", type=int, default=DEFAULT_COOLDOWN_MS)
    p.add_argument("--interval-ms", type=int, default=DEFAULT_INTERVAL_MS)
    p.add_argument("--case-regex", default=DEFAULT_CASE_REGEX, help="regex for case_id in window titles")
    p.add_argument("--waved-off", default="", help="comma list of case ids Pip must not notice")
    p.add_argument("--max-px", type=int, default=1024, help="screenshot longest side")
    p.add_argument("--jpeg-quality", type=int, default=60)
    p.add_argument("--duration", type=float, default=None, help="stop after N seconds")
    p.add_argument("--verbose", action="store_true", help="log every detector state change")
    p.add_argument(
        "--min-text-chars", type=int, default=DEFAULT_MIN_TEXT_CHARS,
        help="screenshot only if the window's AX text is shorter than this",
    )
    p.add_argument("--no-screenshots", action="store_true", help="text only, never a screenshot")
    p.add_argument("--check", action="store_true", help="show which permissions this launcher has, then exit")
    p.add_argument(
        "--hint", default="",
        help='routine id when the window cannot say it, e.g. "invoice-follow-up" or "TextEdit=invoice-follow-up"',
    )
    p.add_argument("--notify", action="store_true", help="show offers as macOS notifications (osascript)")
    p.add_argument("--notify-gap-s", type=float, default=DEFAULT_NOTIFY_GAP_S, help="same offer not shown twice within")
    p.add_argument("--feed-port", type=int, default=None, help="serve the current offer on 127.0.0.1:N (0 = any free port)")
    p.add_argument("--offer-max-age-s", type=float, default=DEFAULT_MAX_AGE_S,
                   help="an unanswered offer ends after this (parked or not); default 30 min")
    return p


def main(
    argv: Optional[List[str]] = None,
    env: Optional[Dict[str, str]] = None,
    log: Callable[[str], None] = print,
    system_factory: Optional[Callable[[], object]] = None,
    responsible: Optional[Callable[[], Tuple[int, str]]] = None,
    notify_run: Optional[Callable] = None,
    on_feed: Optional[Callable[[FeedServer], None]] = None,
) -> int:
    args = build_parser().parse_args(argv)
    env = dict(os.environ if env is None else env)
    if args.check:
        return run_check(log, system_factory, responsible)
    if not (args.on or env.get("PIP_WATCH") == "1"):
        log(OFF_MSG)
        return 0
    apps = parse_apps(args.apps)
    if not apps and not args.all_apps:
        log(NO_APPS_MSG)
        return 2
    try:
        base_url = check_base_url(args.api or default_base_url(env), args.allow_remote)
    except ValueError as exc:
        log(f"Pip watch: {exc}")
        return 2
    if args.all_apps:
        if urlsplit(base_url).hostname not in LOOPBACK_HOSTS:
            log("All-app watching requires a local API.")
            return 2
        args.no_screenshots = True
    if args.feed_port is not None and not 0 <= args.feed_port <= 65535:
        log("Pip watch: --feed-port must be 0..65535")
        return 2

    system_factory = system_factory or mac_system_factory(log)
    if system_factory is None:
        return 2
    from backend.watch.macos import PERMISSIONS_HELP, ScreencaptureShot

    system = system_factory()
    screen_ok = system.screen_recording_ok()
    ax_ok = system.accessibility_ok()
    log(PERMISSIONS_HELP)
    log(
        f"Found: Screen Recording {'yes' if screen_ok else 'NO'}, Accessibility {'yes' if ax_ok else 'NO'}."
    )
    if not ax_ok:
        log("-> No Accessibility: no window text or titles (run --check to see which app to enable).")
    if args.no_screenshots:
        log("-> --no-screenshots: text only.")
    elif not screen_ok and not args.dry_run:
        log("-> No Screen Recording: notices are sent without a screenshot.")
    if not screen_ok and not ax_ok:
        log("-> No Screen Recording and no Accessibility: app name only.")

    config = WatchConfig(
        apps=apps, all_apps=args.all_apps,
        pause_ms=args.pause_ms,
        floor_ms=args.floor_ms,
        cooldown_ms=args.cooldown_ms,
        interval_ms=args.interval_ms,
        case_regex=args.case_regex,
        dry_run=args.dry_run,
        session_id="pip-watch-" + uuid.uuid4().hex[:8],
        waved_off=set(parse_apps(args.waved_off)),
        verbose=args.verbose,
        min_text_chars=args.min_text_chars,
        no_screenshots=args.no_screenshots,
        hints=parse_hints(args.hint),
    )
    shot = ScreencaptureShot(args.max_px, args.jpeg_quality) if (screen_ok and not args.no_screenshots) else None
    poster = HttpPoster(base_url)
    board = (OfferBoard(max_age_s=args.offer_max_age_s, log=log, cancel=poster.cancel)
             if args.feed_port is not None else None)
    if board and env.get("PIP_REMINDER_TOKEN"):
        try:
            board.approve_reminder = reminder_approval(base_url, env["PIP_REMINDER_TOKEN"], config.session_id)
        except ValueError as exc:
            log(f"Pip watch: {exc}")
            return 2
    notifier = None
    if args.notify:
        notifier = Notifier(run=notify_run or subprocess.run, gap_s=args.notify_gap_s, log=log)
    watcher = Watcher(
        config,
        reader=system,
        idle_ms=system.idle_ms,
        clock_ms=lambda: int(time.monotonic() * 1000),
        wall_ms=lambda: int(time.time() * 1000),
        screenshot=shot,
        poster=poster,
        log=log,
        board=board,
        notifier=notifier,
        outcome=OutcomePoster(base_url, log=log) if board is not None else None,
    )
    feed = None
    if board is not None:
        try:
            local = urlsplit(base_url).hostname in LOOPBACK_HOSTS
            feed = FeedServer(board, args.feed_port, on_act=watcher.on_feed_action, log=log,
                              on_note=watcher.on_feed_note if local and not args.dry_run else None,
                              verify=watcher.verify_source).start()
        except OSError as exc:
            log(f"Pip watch: cannot open the offer feed on 127.0.0.1:{args.feed_port} ({exc.strerror or exc})")
            return 2
        log(f"Offer feed: http://127.0.0.1:{feed.port}/v1/offer (session {board.session}); loopback only.")
        if on_feed is not None:
            on_feed(feed)
    mode = "dry-run (text read locally; no screenshots, no posting)" if args.dry_run else f"posting to {base_url}/api/v1/notice"
    extras = "".join([", notifications on" if notifier else "", ", feed on" if feed else ""])
    scope = "all eligible foreground apps" if args.all_apps else ", ".join(apps)
    log(f"Pip watch ON for {scope}; pause {watcher.detector.pause_ms} ms; {mode}{extras}. Ctrl-C stops.")
    previous = stop_on_term()
    try:
        watcher.run(duration_s=args.duration)
    finally:
        if previous is not None:
            signal.signal(signal.SIGTERM, previous)
        if feed is not None:
            feed.stop()
    return 0


def stop_on_term():
    """SIGTERM (how a desktop shell stops us) quits like Ctrl-C: the feed says closed, offers end.
    Returns the previous handler (None off the main thread)."""
    if threading.current_thread() is not threading.main_thread():
        return None

    def handler(signum, frame):
        raise KeyboardInterrupt

    return signal.signal(signal.SIGTERM, handler)


def mac_system_factory(log: Callable[[str], None]) -> Optional[Callable[[], object]]:
    if sys.platform != "darwin":
        log("Pip watch runs on macOS only (it reads the front window with macOS tools).")
        return None
    from backend.watch.macos import MacSystem

    return MacSystem


def run_check(
    log: Callable[[str], None],
    system_factory: Optional[Callable[[], object]] = None,
    responsible: Optional[Callable[[], Tuple[int, str]]] = None,
) -> int:
    """--check: real permission state of this launcher and the app to enable. Reads no app content."""
    from backend.watch.macos import check_report, responsible_process

    system_factory = system_factory or mac_system_factory(log)
    if system_factory is None:
        return 2
    rpid, rpath = (responsible or responsible_process)()
    for line in check_report(system_factory(), rpid, rpath):
        log(line)
    return 0
