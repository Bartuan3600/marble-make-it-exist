# Etc.

Etc. is a Mac app with an assistant called Eti. You open a document, and Eti recognises the office work it belongs to.
It names the work, says why it thinks so and shows its plan. After one yes it fills the table, reads every row back and
offers Undo. It also prepares the mail for that work, and never sends it.

Built at the CSEE × OpenAI Hackathon 2026 for Marble's track "Task Autocomplete". Every example uses fictional data.

[How Eti decides](docs/architecture.md) · [Mac app in detail](desktop-native/README.md) · [When Eti should speak, measured with Langfuse](docs/langfuse-reference/when-to-speak.md) · [Langfuse evidence](docs/langfuse-reference/README.md)

## See it work

<!-- TEAM: replace the next line with the link to the film. -->
**Film:** link follows.

The film's work, step by step:

1. Open `Nordlicht.pdf`, a commission statement, in Preview, then the empty commission log in Numbers.
2. Eti says "Looks like: Log commission statements", names the two things it saw, and shows the rows and the plan.
3. Say yes with Control-Return or a click. Eti reads the statements in that folder, writes a row, reads it back, then writes the next.
4. Eti opens a summary mail in Mail. You check it and send it.
5. Undo empties the rows Eti wrote. It cannot close the mail, and says so.

## Try it

You need macOS 15 or later and Swift 6.1 or later. The first build downloads a pinned Python.

```sh
sh desktop-native/build.sh        # builds desktop-native/dist/Etc.app
sh desktop-native/check-app.sh    # starts the engine inside that app and asks it one fictional question
```

Then, with Numbers installed (these two open windows, so the automated checks don't cover them):

```sh
sh desktop-native/fixtures/statements/setup.sh ~/etc-demo    # fictional PDFs and two empty Numbers logs
open desktop-native/dist/Etc.app
```

macOS asks for Accessibility and for control of Numbers. Open a PDF from `~/etc-demo/statements` in Preview, then
`Commission log.numbers`.

Checks that need no permissions, no key and no model:

```sh
sh desktop-native/verify.sh                                           # engine, mail replay; on a Mac also build and Swift tests
python3 -m unittest discover -s backend/tests                         # engine, recorder, replay
python3 -m backend.telemetry.nudge_eval '13c3718^1' 13c3718 .         # the table under "When it speaks"
```

## What it can do today

| Work | Eti does | You do |
|---|---|---|
| **Commission statements** (PDF) | reads the folder, fills the Numbers log, prepares the mail | say yes, check and send the mail |
| **Supplier invoices** (PDF) | the same for an invoice log | the same |
| **A table you started** | you copy one row from a second table, it offers the rest; Numbers, or a saved Excel, CSV, Word or text file you choose | say yes |
| **A promise to pay in an open mail** | suggests a follow-up Reminder for the next working day | say yes |
| **A routine you recorded** | replays it with the values you type in | approve each action |

Eti compares documents with ten kinds of office work. It can finish the first two above. The other eight, such as
delivery notes, travel expenses and bank statements, it **only recognises**.
Eti then says so once, for example "Looks like a delivery note. I can't finish this yet."

## When it speaks and when it stays quiet

- While you type, Eti waits. A mail offer needs a pause of at least 0.6 seconds, 2 by default.
- If two kinds of work fit equally well, it says once that it isn't sure. If the evidence is thin, it says nothing.
- A row that differs from its document is left to you. A log with a column Eti doesn't know gets one line, no rows.
- "Already paid" or "please resend the invoice" gives no payment follow-up.
- The same work is offered once. After a no, it stays quiet until the files change or you restart watching.

We tested the mail part on 104 fictional replies. 46 contain a promise Eti should catch, 58 should get no offer.

| Version | Promises caught | False nudges | The 40 blind replies only |
|---|---:|---:|---|
| Before we fixed the nagging | 33/46 | 13/58 | 13/20 caught, 3/20 false |
| After that fix | 14/46 | 0/58 | 9/20 caught, 0/20 false |
| **Today, rules only (default)** | **36/46** | **0/58** | **12/20 caught, 0/20 false** |
| Today, rules plus `gpt-6-luna` | 40/46 | 0/58 | 16/20 caught, 0/20 false |

Quote the blind column. A separate AI agent wrote those replies without seeing our rules, and our own cases flattered us.
We chose the model's threshold after seeing these replies, so its row still needs a test on fresh ones. Eti misses German replies and
replies that cancel one day and name another. The replies are made up, so they don't show how often each wording
occurs in real mail. There is no such measurement for recognising documents.
[Method and limits](docs/langfuse-reference/when-to-speak.md)

## How it decides

Rules and plain code come first. They recognise the document, read dates and amounts, and write and check the rows. A
model is optional and off by default. It can pick one of the options code gives it when a mail is worded in an unknown
way, read a spoken change to the rows, or find a renamed button in a replay. It never writes, sends or approves
anything. [Who may do what, and what happens when they disagree](docs/architecture.md)

## What leaves the Mac

- **By default nothing goes to a model.** The app sends no usage data and no Langfuse traces.
- **If you add your own OpenAI key and turn on "Ask OpenAI when unsure":** text from the mail in question, the rows you
  want changed, or the button names of a replay. Card-like numbers, IBANs and common key formats are masked. Names, mail addresses and
  short account numbers are not. [Details](docs/architecture.md#what-leaves-the-mac)
- **Voice** is off until you allow it. Speech is recognised on the Mac where macOS supports that. Otherwise Apple's speech service gets the audio.
- **Kept on this Mac:** receipts, table runs with their values, rules, recorded routines with window images, the labels and columns of work you do often (no values), and logs, in `~/Library/Application Support/Pip`.

## Real, practice or earlier experiment

| Part | Status | What that means |
|---|---|---|
| [Etc. for the Mac](desktop-native/README.md) | **Real** | Reads the open documents and writes to Numbers, your chosen file or Reminders. |
| Teach Eti › On this Mac › **Record a routine** | **Real** | Records the apps you choose and replays with a yes per action. Not yet checked from start to finish. |
| Teach Eti › On this Mac › **bundled examples** | **Practice** | Accepts only the unchanged files in `demo-kit/`. It writes real new copies and real Reminders, but example 3 fills Eti's own local page, not a real portal. |
| [ERP posting](backend/erp/README.md) | **Practice** | Posts rows Eti filled and checked into a small ERP on this Mac: one yes, read-back, Stop, Undo by reversal. Runs from the Terminal, not yet from the app. The film's ERP scene is drawn. |
| ["Is this your work?"](backend/discover/README.md) | **Prototype** | Finds jobs that repeat, and their rhythm, in the history Eti keeps. Runs from the Terminal, not yet in the app. The film's scene is an animation. |
| Teach Eti › **Preview** | **Scripted** | Made-up steps, marked "Sample". Nothing is read or written. |
| `--demo-…` start flags | **Scripted** | Made-up items for showing the design. The pill has no demo tag. The window says it is a demo. `--demo-table` runs the real table code on made-up tables in memory. |
| [Practice desk](app/README.md) in the browser | **Earlier experiment** | Two practice forms. Pip, the assistant's old name, works on a copy. The default is a replay. |
| [Cua](app/README.md#watch-real-computer-use) | **Earlier experiment** | Real clicks in an isolated Docker desktop, on the practice forms only. |
| [Chrome extension](chrome-extension/README.md) | **Earlier experiment** | Works with the two built-in practice invoices only. |
| [Website](website/README.md) and [judge desk](demo-site/README.md) | **Earlier experiment** | Product page and tutorial for Pip, simulated in the browser tab. |
| [Windows](desktop-shell/README.md) and [macOS practice app](desktop-macos/README.md) | **Earlier experiment** | The practice desk as a desktop app. Etc. itself runs on macOS only. |

## Known limits

**Not tested from start to finish on a real Mac yet:**

- a real Mail window to a saved Reminder; tests use simulated windows and a fake Reminders store
- the real microphone; tests use a fake one
- recording a routine and replaying it in live apps
- OpenAI from inside the app; we called the same engine code from tests and the evaluation
- the signed and notarized download

**Built in:**

- PDFs need text with `Label: value` lines. Scans and values that exist only in a PDF table are not read.
- A row is left out and named if a value is missing, unclear or contradictory.
- The check before a saved Reminder repeats the date rules. It cannot tell a payment date from another date in the mail.
- Undo refuses to touch a row or Reminder you changed afterwards.

## For the team

[Team desk](TEAM-DESK.md) · [Contributor rules](AGENTS.md) · [API](contracts/openapi.yaml) · [Combined concept](docs/combined-concept.md) · [Track brief](docs/marble-reference/event-and-judging.md)
