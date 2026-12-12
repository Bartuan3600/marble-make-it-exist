# Etc. on macOS

Open a fictional invoice reply in Apple Mail. Etc. can suggest a follow-up day.
A click or Control–Return approves one Reminder. After the item is read back, switch
messages and use Undo. History keeps the original item ID across restarts.

## Check without personal data

Run from the repository root with Python 3.9 or later.

```sh
sh desktop-native/verify.sh
```

Every platform copies the engine into a temporary app folder and imports its helpers
outside the repo with the host Python and no site packages. It also checks that a
release cannot opt out of bundled Python. The Mac release check runs the actual bundled
interpreter. Every platform replays six fictional messages against the local watcher and API.
The window reader and saved-item reports are simulated. No mailbox, microphone or
real Reminders are needed. On macOS the script also builds the app and runs the
Swift tests with a fake store. The app targets macOS 15 or newer with Swift 6.1 or later.
Building with Xcode 26 enables Liquid Glass and SpeechAnalyzer on macOS 26.
The Command Line Tools alone may lack XCTest.

## Teach Eti on Home

Preview runs use made-up steps. Choose **On this Mac** to review one of the four
bundled file sets. Drop unchanged inputs from the demo kit on the card or choose
**Review files**. Confirm with Control-Return. Escape dismisses the offer.

* PDF and notes produce new copies in Application Support/Pip/Teach. Each copy
  includes the taught example once. Finder reveals it after read-back. Undo
  trashes only a copy whose contents still match.
* ClearLedger submits four expenses to a private, local WebKit form. Undo closes
  the form. It never types into your browser.
* Reminders needs one writable list called Etc Demo. Creation and completing the
  existing paid reminder require separate approval. Undo checks for later edits.

To teach a routine, enable watching and select **On this Mac**. **Apps for this
routine** lets you select running apps for Teach Eti without changing background
watching. New installations include Mail, Preview (Vorschau), Numbers, Microsoft
Excel, Microsoft Word, Pages, Safari, Google Chrome and TextEdit. Existing
custom selections are preserved.

**Settings → Watch / record all apps** expands the local text watcher and Teach
Eti to eligible foreground apps, including ones opened later. This switch starts
off. Changing it stops the current routine and resets the routine picker.
Switching it off restores your saved Settings list. A saved routine can run
only when all its recorded apps are in scope. Preview and Vorschau match either
way. Background watching stays text-only. Etc. skips itself, known password
managers and detected secure fields. Keep sensitive windows closed, especially
in apps without accessibility information.

Press **Record a routine** and use fictional data. The packaged
recorder needs Accessibility, Input Monitoring and Screen Recording. Save within
two minutes. Cancel discards the session. Saved workflow JSON, labels and window
images stay under Application Support/Pip/Teach.

Open **Saved routines** to select a recording. Alternatively **Match recording**
listens for the first click or copy in selected apps for up to 45 seconds. A
unique match at or above 70% opens the same routine on Home. The matching click
has already happened, so it is skipped. Use the example picker separately for
the bundled files.

Review the steps and enter fresh, single-line values for this run. A copy and
its pastes share one input. Eti does not save the characters or read the clipboard.
For live controls, switch to each requested app. Control-Return confirms each
target, including any correction. Escape stops future steps. Check the target app
for earlier edits and use its own Undo. A changed window, ambiguous label or
detected secure field stops the run. A click is checked for a visible state
change, which cannot verify delivery to an external service.

### Visual clicks in custom apps

1. Enable **Visual clicks** before recording. Open the selected app, pause briefly
   after switching windows and click a distinctive icon. Wait for the screen to
   respond before the next click. Save the routine.
2. Select it from **Saved routines** with **Visual clicks** enabled. Automatic
   matching uses accessible events only. Older visual recordings need re-recording.
3. Choose **Run routine**. Switch to each requested app. Check the orange ring
   before pressing Control-Return. Escape cancels the remaining steps.

Eti prefers a unique accessible control. For a canvas or missing control it
searches the current window for the recorded image patch. Each visual step
checks the app, window and patch again after approval. If another window covers
the target, several icons look alike, or there is too little detail, replay stops.
After a click Eti looks for a visible change nearby or the appearance of the next
recorded target in the same window. It can wait for a delayed
response and will never repeat a click to force a change. Check the app if a
click has no visible local effect.

Image matching runs locally with the bundled macOS bridges. It needs no model
download or API key. Window screenshots may show private text even when the app
does not expose it through Accessibility. Keep sensitive windows closed. Use
ordinary, visible windows and single left clicks. Dragging, scrolling, protected
screens, global menus and typing into custom canvases are outside this mode.
Text entry still requires a verifiable accessible field.

For recordings with named next-row columns, choose a CSV, TSV or XLSX file with
matching headers. For a plain unnamed editor in a TXT or Markdown recording,
choose a text file. Eti writes a verified copy and offers Undo. Unsupported
anchors and mixed table/UI flows require manual review. Spoken refinements are
notes and never authorize an action.

## Make a download

```sh
sh desktop-native/release.sh
```

This builds `dist/Etc-<version>-<arch>.dmg`, then starts the engine from a copy of the app
with an empty environment and checks one answer. For a DMG that opens without a warning on
other Macs, the Mac needs a Developer ID Application identity (paid Apple developer account)
and a saved notary profile in `ETC_NOTARY_PROFILE`. Without both, the script says the result
is a test build. The signed and notarized path has not been run yet.

If a local helper stops on its own, Etc. starts it again up to three times in ten minutes.
Recovery uses the current list of allowed apps, even when it changes during setup.
The log of the run that ended stays in `logs/previous-server.log` or `previous-watcher.log`.

## First start

The setup has the window to itself: what Eti watches and needs, a short walk past the work
apps installed on this Mac, then where Eti can start. The walk checks only which apps are
installed. It opens and reads none of them. Apps without a connection say "Not yet".

Choose **Allow next** to request one permission at a time. macOS makes each
decision. The checklist refreshes every 1.5 seconds and when Etc. becomes active.

| Permission | Feature |
| --- | --- |
| Accessibility | Read controls and perform approved actions |
| Screen Recording | Capture window images and locate visual targets |
| Input Monitoring | Detect clicks and copy/paste during recording |
| Numbers (Automation) | Read and fill a table. Open Numbers first if it is closed. |
| Reminders | Save approved follow-ups |
| Microphone and speech recognition | Answer by voice |

Teach Eti checks the first three before starting a recording. You can continue
setup without the others. If macOS asks you to quit and reopen, relaunch the
same copy of Etc. after changing access.

To revisit the checklist use **Settings → Run permission setup again**. To start
at setup after reinstalling, quit Etc. and launch the installed copy with
`open /Applications/Etc.app --args --reset-setup`. This resets the onboarding
flag only. Saved routines, app selections and macOS grants stay in place.

For the film, `open desktop-native/dist/Etc.app --args --demo-setup` plays the walk through
Outlook, SAP, Teams and Salesforce with made-up work. It's labelled as a preview, switches
nothing on, and Eti has no connection to those four apps.

## Try the real Numbers connection

On a Mac with Numbers and Swift 6, open [NumbersCheck.command](NumbersCheck.command)
in Finder. Quit Etc. first so the two checks don't compete. Allow Terminal to
control Numbers for the test. Wait for the Terminal prompt while Numbers finishes
saving. If Numbers also opens an untitled original, use only the saved local copy
in the temporary folder printed by Terminal. The check leaves the files open.

1. In the lower table, enter `K19`, `Birch` and `Ira` across row 2 in any order.
   Commit the last cell, then return to Terminal and press Return.
2. Review the three proposed rows. Type `SAVE` to approve them. Once the first
   row is verified, press Return to test Stop or type `MORE` to finish.
3. Type `UNDO` and check that only your example remains. Run again with a
   different column order. The suggestions should change with your example.

The check uses the live table adapter with Terminal controls. It does not test
the floating pill, voice or the app’s own permissions. The app’s
`--demo-numbers` flag plays a scripted example.

## Saved files: Excel, Word, CSV, text and PDF

Etc. can also fill a table in a saved file that you name at launch (#150). It uses
the same engine as Numbers: one example row from you, a review, a yes, a read-back
after every row, Stop and Undo.

```sh
open dist/Etc.app --args \
  "--document-target=$PWD/fixtures/documents/Payment log.csv" \
  "--document-source=$PWD/fixtures/documents/Invoices.csv"
```

1. Open `Payment log.csv` in a text editor, type `Birch & Co,INV-101,€120.00`
   on line 2 and save.
2. Etc. offers the other three invoices. Approve; the file gains three rows.
3. Undo removes them, and the file is byte for byte as you saved it.

Without flags: menu bar › Use Files… picks the file to fill (and which table,
list or form when it has several), then the files to copy from. The choice stays
until Stop Using … in the same menu. Launch flags win over it.

- Destinations: `.xlsx` (one table per sheet, headers in row 1), `.docx` (each
  top-level table), `.csv`/`.tsv`, `.txt` (tab-separated blocks), `.md` (pipe
  tables) and `.rtf`. Add `#Sheet` to the target when the file has several tables.
- Lists in `.txt`, `.md`, `.rtf` and `.docx`: items with one marker (`- `, `* `,
  `• `, `1. `, or Word's own bullets and numbering), split by one separator
  (` · `, ` — `, ` | `, `, `…). Type one item with the ID, for example
  `- INV-101 · Birch & Co · €120.00`, and Etc. offers the other items.
- Forms in the same files: lines like `Customer: ____`. Type a source ID into
  one field (`Invoice: INV-103`) and Etc. offers to fill the empty fields whose
  labels match the source's column names. A field that already disagrees with
  that record stops the offer. Undo puts the blanks back and keeps your ID.
- Sources: the same formats, read-only, and PDFs. Several PDFs become one table of
  their `Label: value` lines (for example `Invoice: INV-201`), one row per file.
- Only the named files are read. Nothing is written without a yes.
- A file that is open in Excel, Word or LibreOffice (a `~$` or `.~lock` file sits
  next to it) is not written. Close it and approve again.
- Excel: text goes in as inline text, plain numbers as numbers; each cell keeps
  its style. Rows with a formula in the written columns are refused. A cell in an
  added row takes the format of the nearest cell above it (currency, date).
- Word: a written cell keeps its cell, paragraph and character style. Tables with
  merged cells are skipped.

Tests: `swift test --filter DocumentTableTests` (made-up files, every format, Undo
checked byte for byte; RTF by text).

## One example, two possible column orders

The table trial runs without a spreadsheet app. Two runs use the same booking data
and headings. Only the first completed row changes. Putting the room before the host
predicts `R77 / Ash / Lee`. Reversing them predicts `R77 / Lee / Ash`. The test
supplies confirmation, checks the saved rows and verifies that Undo restores the file.

```sh
cd desktop-native
trial=$(mktemp -d)
swiftc -swift-version 6 -strict-concurrency=complete -warnings-as-errors -parse-as-library \
  Sources/PipCore/TableTransfer.swift Tests/TransferCheck.swift -o "$trial/check"
"$trial/check"
```

[TableBatch](Sources/PipCore/TableTransfer.swift) needs a selected source, unique ID
column and destination. It infers exact copies from an unambiguous example. It waits
on conflicting values or headers. Each approval belongs to a single preview. A stop
takes effect between rows. Undo requires unchanged verified rows.

The trial also exercises `TableShadow`, a read-only experiment. After explicit selection,
it checks a prediction against the next complete row. A switch cancels the pending
comparison. Earlier rows from outside this session cannot teach it. The caller must
discard it on pause or loss of consent. It retains only row offsets and temporary
hashes. It has no desktop listener, suggestion display or write path.

[NumbersDocument](Sources/PipCore/NumbersDocument.swift) connects to a named table in
the selected, saved foreground document on macOS. It accepts a single header row,
no footer or formulas, and up to 512 cells. Body cells can contain text or
nonnegative numbers and symbol-marked amounts with up to two decimal places.
The adapter checks the stored number against its display. It stops on hidden
rounding, unsupported formats or a currency mismatch. When both amounts are
text, the example can use another locale if both show the same symbol and
unambiguous amount. IDs and text read back after writing stay exact.
For two tables on the same sheet, one Numbers request checks both tables,
writes one row and reads back the result. Stop prevents the next row. Undo
checks all owned rows before clearing any and verifies each removal.
Run `node --test desktop-native/Tests/NumbersCells.mjs` from the repo root to
exercise the automation script with simulated cells. Use a Mac for Apple Events.

## Return to a waiting review

The optional `ReviewReminder` starts off. Pass `await batch.pendingReviewID` and
the current away and pause flags to `update` on each change and timer tick.
It can nudge once after 45 seconds away. Snooze requests another check in five
minutes. A review expires for nudges after 30 minutes. Dismissal leaves the
work untouched. This measures absence from a review, not distraction or time in
other apps. The host supplies presence and decides how to present the notice.

## Correct or approve a preview

[OfferInput](Sources/PipCore/OfferInput.swift) starts silent with automatic
listening off. Press and release work independently of the automatic setting.

1. Connect `onStatus` to the visible microphone indicator. After explicit opt-in
   and permission, set `listenAfterOffers`. Changing the setting starts no capture.
2. When a new offer is visible, call `show(target, cue: .rows(count))` or use
   `.followUp`. If spoken hints are on, capture waits for Eti to finish speaking.
   One final utterance or five seconds ends automatic capture. A further three
   seconds allow on-device processing with the mic off. Silence does nothing.
3. Use `show(target)` without a cue for edits. Call `cancel()` on typing or
   manual mic stop. Call `show(nil)` when hiding, pausing, accepting or switching.
   Remove the status observer when the indicator disappears.

Say **“Yes”** to fill the reviewed Numbers rows or create one follow-up in
Reminders. Both use the same checked save and Undo as the key. A spoken
answer cannot send mail, make a payment or approve an unknown action.
“No” or “stop” declines. “Yes, but …” edits the proposal and needs a fresh
approval. Typing “yes” in a correction field never saves.

Automatic listening ignores casual replies like “okay” or “yeah”. Partial words
never save. If the recognizer drops a correction and returns just “yes”, or
the five-second limit cuts the answer short, use the talk key or click to approve.
Keep transcripts out of logs.

[MacVoice](Sources/PipCore/MacVoice.swift) requires the microphone and speech
usage descriptions in the app bundle and both permissions. It streams US English
word by word: `SpeechAnalyzer` + `SpeechTranscriber` on the Mac when that model is
installed, otherwise `SFSpeechRecognizer` with partial results (on-device when supported).
In the automatic window, a refusal ends after about 600 ms of quiet. Other answers
get 1.5 seconds of quiet to allow a pause before “but”. Word confidence counts only when
the recognizer reports it (above 0). `OfferInput` lets macOS
ask once, on the first new offer with “Listen after offers” on; audio starts only on
a later offer or a press. If access is denied, there is no mic chip: keys only.
Unit tests use a fake microphone and never request access.

Both paths produce an [Instruction](Sources/PipCore/Steering.swift) tied to the
original offer. For three rows, “Yes, but skip the last one and use Wednesday”
previews two rows. “Only the first two” also narrows a review. The revised
items and their read-back state are in `TableRun.face.routine`. A date change
requires one unambiguous ISO date column named Date, Due
or Due date. A weekday means its next occurrence. The same weekday as today
needs clarification. A new review invalidates the old approval. Review the
changes, then hold the talk key to say “yes”, click or use the approval key.

For Mail, `PillDriver.respond` answers why locally and sends corrections to the
[watcher](../backend/watch/README.md) using the note protocol from #120. A
pending correction can be stopped. No correction request can authorize a write.
The watcher, app controls and Mac permissions must all be connected for a live run.

## Run on a recording Mac

Use a test account with only fictional documents and messages open. Quit any
previous Etc. instance. From the repository root, build and launch once.

```sh
sh desktop-native/build.sh
open -n --env PIP_TODAY=2026-12-12 desktop-native/dist/Etc.app
```

The app carries its own engine and Python. It needs no checkout, Xcode or system Python
to run, and can be moved to Applications. The first build downloads the pinned Python
(22 MB, checksum verified) and keeps it in `~/Library/Caches/etc-build`. Builds with
Teach Eti also cache five checksum-pinned PyObjC wheels. The first release build
needs network access or a populated cache. The isolated app check imports the
Mac bridges without starting a recording or sending input. Rebuild after changing
`backend/`, or set `PIP_REPO_ROOT` to run the engine from a checkout.
Watching must be on. Rehearse permissions before recording. Use the regular app
without `--demo-*` flags. The date above fixes the clock for the fictional Mail examples.

### Numbers · one example and three proposed rows

1. In Finder, duplicate [Payables (sample).numbers](fixtures/Payables%20%28sample%29.numbers)
   into a local folder. Open the copy in Numbers. Allow Etc. to control Numbers
   under Privacy & Security → Automation when prompted. Keep this copy in front
   with both tables visible, including while you answer. If another workbook is
   in front, Etc. watches that workbook. Wait a few seconds with the log empty.
2. In **Invoice Log** row 2, type `INV-204`, `Alder Studio` and `€1,840.00`
   into separate cells. Press Return. If the offer doesn't appear, check Watching,
   the Automation permission, the ID, vendor, currency and amount. Numbers can
   display the same typed amount as `1.840,00 €`. Retry from a fresh copy.
3. Check that A3:C5 is empty. Press the key shown for Why (Control–/ on a US
   keyboard) to inspect INV-205 through INV-207. Say “yes” while listening, or
   approve once with the key or a click. Compare all three
   rows with **Invoices**. Use **Undo** in Etc. Only the manual row should remain.
   Check the source is unchanged.

To show the rule, start another take and say “leave invoices over €1,000 to me”
while the offer is up, or type it in the window. INV-206 (€2,315.50) drops out,
the offer becomes “Same for the other 2?” and needs a fresh yes. The rule also
applies to later offers until you press **Forget**. Do a dry run without Numbers
with `open desktop-native/dist/Etc.app --args --demo-table=invoices,rule`.

For another take, duplicate the original again. Keep the Terminal diagnostic
separate. It exercises the adapter through a different workbook and permission.

### Mail · a separate Reminder

1. Start with an empty default Reminders list. Allow Accessibility for Etc. to
   read the Mail window. Screenshots are off. Pause Watching to stop observation.
2. Open [the fictional promise](fixtures/01-clear-promise.eml) in its own Mail window. While typing there
   should be no offer. Pause. Payment on Tuesday, December 15 gives a Wednesday,
   December 16 follow-up. Check the list is unchanged before approving.
3. Approve once. If requested, grant Reminders access to the test account. Check
   exactly one all-day `Follow up INV-204` in the default list. Open the already-paid
   message, then Undo. Check only the first item disappears.
4. Repeat with a fresh offer. Edit the Reminder title in Reminders. Restart Etc.
   and try Undo from the window. The changed item must stay. Denied access or a
   read-back mismatch must never report success.

The other examples cover an already-paid invoice, a withdrawn promise, an old
quote, a mismatched invoice ID and an uncertain date. None should create a dated
offer. A draft is not sent. Use Control–Escape to dismiss and Control–/ to inspect
the reason on a US keyboard.

## Known work

Open a commission statement in Preview, then the commission log in Numbers. Etc. says
“Looks like: Log commission statements”, why, and what it would do. One yes reads the
statements in that folder, fills the log and opens a summary mail. You send the mail.

```sh
sh desktop-native/fixtures/statements/setup.sh ~/etc-demo   # fictional PDFs and two empty logs
```

- **Recognition** is plain code (`ProcessMatcher.swift`), not a model. It compares the last 90
  seconds with ten sample processes in `ProcessLibrary.swift`. Two can be taken over: commission
  statements and supplier invoices. Two that fit equally well, or weak evidence: no offer.
- **What is read:** the title of the window in front in Numbers, Preview and your
  selected apps (all eligible foreground apps with the switch on) and, if it shows a PDF,
  that file's text. After a match, also the other PDFs in its
  folder. It stays in memory for about 90 seconds. Needs Accessibility.
- **Different wording is fine:** “Statement no.”, “Abrechnungsnr.” and “Reference” are one field
  (`ProcessDocuments.swift`). A PDF with a missing, unclear or conflicting value is left out
  and named. Scans and values that exist only in a PDF table are not read.
- **After your yes** you can work in another app. Every row still checks the exact file, sheet,
  table and cells. Looking for work needs Numbers in front.
- **You see who does it.** A honey frame with Eti's head stands around the Numbers window while
  Etc. changes it, and the row it writes is selected. The prepared mail gets the same frame for
  a few seconds: “Prepared by Eti · not sent”. If you went on to another app, there is no frame
  and the mail waits in Mail.
- **Stop** works between rows. Etc. waits 0.6 seconds after each checked row, so you can follow
  it and stop it. After a stop it prepares no mail.
- **Undo** empties the rows Etc. filled. It cannot close the mail, and says so.
- The same work is offered once. New PDFs, or Pause and Start watching, allow another offer.

## The window

The sidebar has Home, What Eti knows, Activity, Routines and Settings. Home sums up
today; its counts come from the list below them.

The window describes Eti as a helper for any repeated work and says what is ready. Home
lists the work apps installed on this Mac as **Works now** or **Next**. Routines keeps
what works, with switches, apart from **Eti learns next** (writing text, clicking, any
app). Those are plans: they have no switch and do nothing yet. Connectors shows Numbers,
saved files, Mail and Reminders with their real state and a button to connect. Everything
under **Coming next** is a plan without a button.

Activity lists what Etc. did. Table runs are kept in `table-runs.json` and
reminders in `receipts.json`, both private files in `~/Library/Application Support/Pip`.
`table-runs.json` contains the proposed cell values. Undo for a table run needs the
engine that wrote it, so only the last run since Etc. started has the button.
Reminders can be undone after a restart.

Routines has a switch for each kind of work and lists the table pairs you taught Eti:
fill in one row, say yes, and the pair appears. Its switch stops offers for those
two tables. **Forget** removes it from the list; Eti can learn it again from your
next example. The list is in `learned-routines.json`, with table and column names and
the example row's ID, but no amounts. A listed routine never fills anything by itself: each fill still needs a
typed row and your yes.

What Eti knows shows how the last example row was read, one rule, and any lesson
the local API noticed in mail. A pending lesson does nothing until you press
**Keep this**. The rule is one sentence, “Leave amounts over €1,000 to me”, saved in
`rules.json`. Plain code compares the amount in the source table. A row without a
readable amount, or in another currency, is left to you as well. The rule only
takes rows out. It never approves anything and doesn't apply to mail follow-ups.

**Add** takes any sentence. Eti follows “Leave Fern Press to me” and “Skip Fern Press”:
rows with that name in a cell are left to you. Any other sentence is kept with the tag
Note and changes nothing. These are in `own-rules.json`.

## What counts as a save

The [local protocol](../backend/watch/REMINDERS.md) reserves the exact offer and
revision. Only the native app creates an item. It checks its ID, list, title,
completion and date before reporting success. Lost acknowledgements retry the
receipt only. If the item's identity is unknown, check Reminders manually. Etc.
does not claim ownership from matching text.

Receipts are in `~/Library/Application Support/Pip/receipts.json`. The backend
diary counts verified saves minus verified removals. A synthetic demo offer never
earns a backend run. The app and its logs use the same private support folder.
A passing replay does not certify permissions, live Mail focus or EventKit.
