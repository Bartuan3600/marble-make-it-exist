# Marble reference — "Task Autocomplete for knowledge work"

> Reference material imported from Marble Cognition's public challenge repo
> [`marble-company/make-it-hackathon`](https://github.com/marble-company/make-it-hackathon)
> (upstream commit `9b7ddf1`, "Initial release", 2026-12-10) and the Marble brief slides.
> This folder is **reference only** — it does not define our tasks, architecture or stack.
> The starter choice (Playwright browser vs. Cua + Docker desktop) is **still open / TBD** (team decision).

## The challenge in one paragraph

Marble builds AI coworkers that learn how work actually gets done from recorded desktop work.
The track brief: **Task Autocomplete for knowledge work** — *"Build your own computer-use agent and
explore what it feels like to work alongside it. It should live where people already work: on the desktop
or in the browser. … Show us how your agent knows when to help and when to stay quiet."*
The same nudge can be helpful before a task and distracting halfway through it.

### What "intuitive" looks like (brief slides): Notice → Recall → Ask → Finish

| Step | Meaning (brief) |
|---|---|
| 01 **Notice** | Spots the right moment to take work off your plate. |
| 02 **Recall** | Learns how the job is done from sample traces. |
| 03 **Ask** | Asks before an uncertain step instead of guessing. |
| 04 **Finish** | Finishes the job on screen and hands back control. |

From the brief slides: *"What you build: A task autocomplete that recognizes what you're working on as you
do it and finishes it for you."* / *"What we expect: An agent that lives on your computer and can
autocomplete your tasks."* You get public datasets on SOPs, browser and computer use, and a starter
(OpenAI Agents SDK + Cua).

Marble's own product uses [Electron](https://www.electronjs.org/docs/latest) for the desktop app and
[Cua](https://cua.ai/docs) for agents acting in open apps — but the brief is open about the interface
(a shortcut in a browser tab, a voice cue, …).

## Files in this folder

| File | Contents |
|---|---|
| [event-and-judging.md](event-and-judging.md) | **Deadlines, judging criteria (timing, trust, depth, fit), deliverables (demo video, code + README, pitch deck), Marble's reference demo and pitch context.** |
| [marble-qa-2026-12-12.md](marble-qa-2026-12-12.md) | **What Marble told us in person on Saturday: recognition and handover matter most, execution is "solved". With our gaps and a proposal.** [Transcript](marble-qa-2026-12-12-transcript.md), team only. |
| [build-list-2026-12-12.md](build-list-2026-12-12.md) | **What to build next, biggest gap first, with the demo case and times. Proposal.** |
| [marble-brief-slides.pdf](marble-brief-slides.pdf) | Marble's kickoff slides (11 pages). |
| [starters.md](starters.md) | Both upstream starters compared: Playwright browser starter vs. Cua + OpenAI Agents SDK + Docker (4.7 GB image), replay vs. `--live`, exact setup commands, prerequisites. Choice stays **TBD**. |
| [datasets-and-traces.md](datasets-and-traces.md) | Public datasets (WONDERBREAD, GUIOpsBench, SOP-Bench, PSAI, A11y-CUA) with URLs, plus the exact schema of the synthetic traces/workflows in the repo and the practice apps. |
| [`upstream/`](upstream/) | Verbatim copies of all small upstream text files (READMEs, JSON traces/workflows, practice desk HTML, starter scripts, validator, CI workflow). |

## Upstream links

- Repo: https://github.com/marble-company/make-it-hackathon
- Upstream README: https://github.com/marble-company/make-it-hackathon/blob/main/README.md
- Sample traces: https://github.com/marble-company/make-it-hackathon/tree/main/data
- Starters: https://github.com/marble-company/make-it-hackathon/tree/main/starter
- Practice apps: https://github.com/marble-company/make-it-hackathon/tree/main/app

## Not copied (large binaries — fetch from upstream)

| File | Size | Upstream |
|---|---|---|
| `media/task-autocomplete.gif` | ~2.4 MB | https://github.com/marble-company/make-it-hackathon/blob/main/media/task-autocomplete.gif |
| `data/invoice-follow-up/recordings/demo-01.mp4` | ~102 KB | https://github.com/marble-company/make-it-hackathon/blob/main/data/invoice-follow-up/recordings/demo-01.mp4 |
| `data/invoice-follow-up/recordings/demo-02.mp4` | ~65 KB | https://github.com/marble-company/make-it-hackathon/blob/main/data/invoice-follow-up/recordings/demo-02.mp4 |

(The two `.mp4` files are small but our `.gitignore` ignores any `recordings/` folder, so they are left upstream.
The copied invoice rollouts reference them via `"recording"`; the upstream validator checks that they exist.)

Get everything at once:

```sh
git clone https://github.com/marble-company/make-it-hackathon.git /tmp/make-it-hackathon
```

## Attribution / license

All content under `upstream/` and the descriptions derived from it are © Marble Cognition, taken from
https://github.com/marble-company/make-it-hackathon. The upstream repo has **no LICENSE file** (checked
2026-12-11), so no reuse license is granted explicitly. Our repo is private; keep this material for internal
hackathon use and do not republish it. Upstream's own note: bring only fictional data, never customer or
employee recordings.
