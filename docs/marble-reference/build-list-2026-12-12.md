# What to build, biggest gap first (Saturday 12 December 2026)

Proposal from four agents that read the [Marble transcript](marble-qa-2026-12-12-transcript.md), the judging
criteria and the code at `4100087`. Hours are estimates. Nothing here is decided: scope is the team's call.

**The goal in one line:** Lena starts, Eti names the process and why, shows the plan, and finishes after one yes.

## The case: monthly commission statements

Lena works at a made-up insurance broker. Four insurers send statements as PDFs, each worded differently.

1. She opens a statement PDF, then her commission log in Numbers.
2. Eti: "Looks like: Log commission statements", with the reasons (statement PDF, commission log open, columns match).
3. The plan: read the statements, fill the log, prepare the summary mail. "You send it."
4. One yes. Progress per step, every row read back, then Undo.
5. A supplier invoice gets another name and another plan. Unrelated work gets nothing.

Why this one: it is Marble's own example, it starts with messy input, and it isn't the invoice demo Marble
already showed. Three places (PDF, Numbers, Mail) make it a handover instead of autofill.

## Priority 1: without these there is no recognition

| # | Feature | Gap today | Hours | Files |
|---|---|---|---|---|
| 1 | **Process library and matcher.** About ten sample processes. Matches the last minute to one, with reasons. Silent on a tie or weak match | The Mac app has none. The Python matcher has 3 cards and takes an invoice table for an invoice mail | 1.5 | new in `PipCore` |
| 2 | **Offer before the first row is typed.** Map by known column names | The engine needs a full example row. That is "record and automate" | 1.5 | `TableTransfer.swift` |
| 3 | **See what the person does.** Front app, window title and open file for the last 60 to 90 s, in memory only. Feed PDFs into live Numbers | Nothing connects these today | 1.5 to 2 | `TableWatcher.swift`, `AppModel.swift`, new file |
| 4 | **Process name, reasons and a You/Eti plan on the card.** It becomes the progress list, then the receipt | The card shows rows only | 1 to 1.5 | `PillLook.swift`, `RoutineCard.swift` |
| 5 | **Read differently worded PDFs.** "Statement no." and "Abrechnungsnr." are the same field. Plus the sample PDFs | All files must use the same labels, or the whole set fails | 1.5 | `PDFFields.swift`, fixtures |

## Priority 2: makes the handover impressive

| # | Feature | Gap today | Hours |
|---|---|---|---|
| 6 | **A second step in another app:** open a prepared summary mail, never sent | Only one kind of step per yes | 1 to 1.5 |
| 7 | **A second process by name:** supplier invoice, with another plan | Needs 1 and 4 | 0.5 |
| 8 | **Unsure:** "Invoice or commission statement?" with two buttons | Only offers or stays silent | 1 |
| 9 | **New wording:** "Start. Eti knows the rest." A page "Processes Eti knows", marked as sample data | Home says "Do it once" | 0.5 |

## Priority 3: only if 1 to 5 run by 17:00

| # | Feature | Hours |
|---|---|---|
| 10 | **Demo ERP:** a small web page. Eti enters the statements as drafts, reads them back and can discard them | 3 to 4 |
| 11 | CSV export for an ERP upload | 0.5 to 1 |

## Not now

- More ways to click: #160, #163, #164, #165. Marble calls execution solved.
- #151, #147 and #143 change the same files as 2 and 3. Ask Maxi whether they can wait until after filming.
- More connectors, scans and PDF tables, process discovery, checking the person's mistakes.

## Who could start now, without conflicts

Agree on the type for a process and its steps first (10 minutes). Then 1, 2, 4 and 5 touch different files.
One person does 3 and 6 after that. 3 has to be tested on the Mac with macOS 26.

## Times

- **16:00** Record the current Numbers flow as a safe take.
- **17:30** Recognition runs live: two processes told apart, quiet on a third. If not, keep the old pitch and
  don't claim recognition.
- **18:00** Three clean runs in a row. After 18:30 no more code.

## Never show as real

- A match percentage, "37 past runs" or an unmeasured time. Show the reasons instead.
- "Ten processes" unless ten are loaded. Say "recognises ten, finishes one" if that is true.
- The mail as sent, or an AI model doing the matching. The matching is fixed code.
- `--demo-*` modes, or Eti switched off to make it look quiet.
