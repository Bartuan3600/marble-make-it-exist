# Etc. on macOS

[What Etc. is, what it can do and what is untested](../README.md) · [Known work, the main flow](#known-work)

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

Preview runs use made-up steps, marked "Sample": nothing is read, written or checked. Choose **On this Mac** to review one of the four
bundled file sets. Their card says "Bundled example · exact files" because only files identical to the
kit are accepted; that is not a computed match. Drop unchanged inputs from the demo kit on the card or choose
**Review files**. Confirm with Control-Return. Escape dismisses the offer.

* PDF and notes produce new copies in Application Support/Pip/Teach. Each copy
  includes the taught example once. Finder reveals it after read-back. Undo
  trashes only a copy whose contents still match.
* ClearLedger submits four expenses to a private, local WebKit form. Undo closes
  the form. It never types into your browser.
* Reminders needs one writable list called Etc Demo. Creation and completing the
  existing paid reminder require separate approval. Undo checks for later edits.

To teach a routine, choose apps in Settings, enable watching and press
**Record a routine**. Use fictional data and close unrelated windows. The packaged
recorder needs Accessibility, Input Monitoring and Screen Recording. Save within
two minutes. Cancel discards the session. Saved workflow JSON, labels and window
images stay under Application Support/Pip/Teach.

Open **Saved routines** to select a recording. Alternatively **Match recording**
listens for the first click or copy in selected apps for up to 45 seconds. A
unique match at or above 70% (the sum of the signals that fit) opens the same routine on Home. The matching click
has already happened, so it is skipped. Use the example picker separately for
the bundled files.

Review the steps and enter fresh, single-line values for this run. A copy and
its pastes share one input. Eti does not save the characters or read the clipboard.
For live controls, switch to each requested app. Control-Return confirms each
target, including any correction. Escape stops future steps. Check the target app
for earlier edits and use its own Undo. A changed window, ambiguous label, secure
field or visual-only target stops the run. A click is checked for a visible state
change, which cannot verify delivery to an external service.

For recordings with named next-row columns, choose a CSV, TSV or XLSX file with
matching headers. For a plain unnamed editor in a TXT or Markdown recording,
choose a text file. Eti writes a verified copy and offers Undo. Unsupported
anchors and mixed table/UI flows require manual review. The microphone for notes appears only in
Preview runs. Such a note is saved as a note, not applied, and never authorizes an action.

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

## Ask OpenAI when the rules are not enough

Off by default. Settings › When the rules are not enough takes your own OpenAI key, keeps it in the Keychain and restarts
the local API with it. Eti can then offer "Maybe follow up Fri 18 Dec?" for wording its rules don't know, understand
spoken changes such as "leave out Birch and make it the 20th", and find a replay button that was renamed. The row below
the switch says whether OpenAI answers and how fast. "Forget" deletes the key. Starts with a `--demo-*` flag never ask a
model. [What is sent, and what only code may do](../docs/architecture.md).

## First start

The setup has the window to itself: what Eti watches and needs, a short walk past the work
apps installed on this Mac, then where Eti can start. The walk checks only which apps are
installed. It opens and reads none of them. Apps without a connection say "Not yet".
Settings › First start shows it again.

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
`--demo-numbers` flag plays a scripted example. It writes nothing, so its window entry claims no read-back.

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
  Sources/PipCore/{TableTransfer,TableMemory,TableChange}.swift Tests/TransferCheck.swift -o "$trial/check"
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

## Tell Eti what to do

Hold the talk key in any app, speak, let go: "log these", "log the invoices", "log these, but leave out
Meridian", "finish the rest". Or type it on Home. Eti shows the same plan card as for work it noticed by
itself. Nothing is written before the yes.

- The talk key is **fn**, or **right ⌘** when Wispr Flow is installed (both would listen to fn). Settings
  can change it or turn it off. Any other key pressed meanwhile means a shortcut, and Eti forgets the press.
- `SpokenWork` reads the words with plain rules. It knows the kinds of work in `ProcessLibrary`; anything
  else gets "I can't do that yet". The words are never logged.
- "These" is the document that was in front in the last 90 seconds. A named kind finds its newest document.
- The table is the one that was open last, or the one this work went to before. Eti opens it.
- It works in English. Speech is turned into text on the Mac if macOS can do that, otherwise by Apple.

## Live demo (hidden)

For showing Etc. on stage, one key per scene of the film. ⌥-click Eti in the window's sidebar, turn the switch on.
The page lists the scenes, what to say, and what is still missing on this Mac (permissions, a second copy of Etc.).
It stays on across restarts; turn it off there or in the menu bar.

**One key is enough: Page Down** (fn ↓ on a MacBook, or the forward button of a clicker). It does what comes next:
sets up the scene, gives Eti the words, glides the pointer to the button and says yes, takes the first run back,
then goes on to the next scene. It looks at what is on the screen, so you can also speak or click yourself in
between. A second press while something is happening does nothing. **Page Up** (fn ↑) plays the scene again.
⌃⌥→ and ⌃⌥← do the same. 14 presses play everything.

| Key | Scene | What you do |
|---|---|---|
| ⌃⌥1 | It recognises the work, one yes, across apps, Stop and Undo | ⌃⏎. Four rows, then the mail. ⌃⎋ stops |
| ⌃⌥2 | Other work, too: supplier invoice | ⌃⏎ if you want the rows |
| ⌃⌥3 | It learns from what you do: delivery notes (not in the film) | ⌃⏎. Five rows |
| ⌃⌥4 | Your rules | Hold the talk key: “Leave amounts over €1,000 to me”. Or ⌃⌥4 again |
| ⌃⌥5 | Just say it | Hold the talk key: “Log these”. Or ⌃⌥5 again |
| ⌃⌥6 | Office party: Eti stays quiet | Nothing |
| ⌃⌥7 | Coming next: Teach Eti | The labelled preview with made-up steps |
| ⌃⌥0 | Start over | Closes the demo's files |

- **Real:** recognition, offers, rows, checks, Stop, Undo and the mail are the normal app. A scene only opens
  fresh fictional files. The second press of 4 and 5 gives Eti the same words as typed.
- **Made up:** Eti's past. The logs already hold September and October, and Activity, Routines and the rules show
  earlier runs from [fixtures/live-demo](fixtures/live-demo). The window says "sample history".
- **Learning** uses that past for real: `habits.json` is what the normal code keeps after five delivery notes typed by
  hand on five Mondays. With it Eti offers the new ones at once. The five Mondays themselves are made up, so say
  "imagine I did this for five weeks".
- Your own history, rules and settings are set aside and come back when you turn it off.
- Listening after offers is off in the demo, because you talk all the time. Only the held key listens.
- A scene hides other apps and puts other Mail, Numbers and Preview windows in the Dock. The mail draft shows the
  sender set in Mail.
- The files are in `~/Etc Live Demo`.
- **Not proven yet:** the whole film in one go with the one key on the newest build. Rehearse it once, and check that no
  private Mail window shows behind the draft. If Page Down does nothing, the scene keys and ⌃⏎ do the same. Each press is in `logs/pip.log`.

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
- **What is read:** the title of the window in front in Numbers, Preview and the apps you
  listed and, if it shows a PDF, that file's text. After a match, also the other PDFs in its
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

### Work it learns from you

Eti also learns kinds of documents that are not in its library, or that it only knew by name.

1. Open a PDF and type its values into a table in Numbers. Eti compares the finished row with the PDF: which
   label stands in front of each value? It says “I saw how. Do one more and I’ll offer the rest.”
2. Type the row for a second PDF of the same kind. Only what both rows have in common counts. Eti then offers
   the other PDFs of that folder, with the same plan, yes, read-back and Undo as above.
3. Later it offers as soon as such a PDF and a table with the same columns are open: after one yes, or after
   three PDFs typed by hand on two days. The file may be next month's copy.

To try it, use the made-up PDFs in `fixtures/delivery-notes` and a Numbers table with empty rows below the headers
Note, From, Delivered and Order, all formatted as Text. Copy the dates as they are written.

The rules (`Habits.swift`, no model):

- **Every cell must stand in the PDF behind a label**, and exactly one open PDF must explain the row. A column
  of your own, such as a status, means Eti learns nothing from that table.
- **It is proven before it counts:** the code that would fill the table must give back exactly the row you typed.
- Two labels that always had the same value are both kept. If they differ in a file, that file is left out and named.
- Another sender's label is added after one more row typed by hand.
- **Two times no in a row:** quiet for 14 days. **Undo:** no offer until you type another one.
- “You did this on 4 days, mostly on Mondays” is only said. The day never triggers an offer.

**What is kept:** `habits.json`, private to you. It holds the title (“Delivery note”), the labels, the column and
table names, the days, and a scrambled mark per document. Values, file names and document text are not in it. After only
one row, the labels are scrambled too. Keystrokes, the clipboard and screenshots are never used for this.
Routines › **Work you do often** lists it, with a switch, **Forget** and an off switch for all learning.

In Numbers the cells must be text, numbers or amounts. Numbers turns a typed date into a date cell, which Etc. cannot
read yet: format date columns as Text first.

**Not learned:** scans, values without a label, other apps than Numbers and your chosen file, and work without a table.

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
the example row's ID, but no amounts. A listed pair never fills anything by itself: each fill still needs a
typed row and your yes. A routine you saved by name offers without a typed row. After three clean, checked runs it can
run on its own in the original workbook while Numbers is in front. Undo, an error or a change puts it back to asking.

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
