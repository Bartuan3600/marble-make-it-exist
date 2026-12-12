<p align="center">
  <img src="docs/readme/hero.png" alt="Etc.: You start, Eti knows the rest. Eti's card names the work, says why, and lists what Eti does and what you do." width="100%">
</p>

<p align="center">
  <b>Your editor finishes your line of code. Etc. finishes your paperwork.</b><br>
  A native Mac app that notices which job you just started, shows its plan, and finishes it after one yes.
</p>

<p align="center">
  <a href="#try-it">Try it</a> ·
  <a href="#why-we-built-it">Why</a> ·
  <a href="#what-makes-it-different">What makes it different</a> ·
  <a href="#what-it-can-do">Features</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#does-it-work">Evidence</a> ·
  <a href="#what-is-real-and-what-is-not">What is real</a>
</p>

**Film:** [Etc. – You start. Eti does the rest.](https://www.youtube.com/watch?v=rVPjPjgNtXg) (4 min) · **Langfuse:** [How evals improved our Mac agent](https://www.youtube.com/watch?v=ZYc3Q1g5V_A) (1 min) · Built at the CSEE × OpenAI Hackathon 2026 for Marble's track *Task Autocomplete*. Every example uses fictional data.

Download: [https://etc.maxihuang.com/](https://eti-atelier-astra.vercel.app/)

## The 20-second version

You open a commission statement in Preview, then the commission log in Numbers. You don't type a prompt and you don't
press a button. Eti, the dog at the bottom of your screen, has seen this kind of work before:

| 1 · It asks | 2 · It works, you watch | 3 · It proves it |
|:---:|:---:|:---:|
| <img src="docs/readme/1-ask.png" alt="The offer: the name of the work, two reasons, four rows and a yes key"> | <img src="docs/readme/2-work.png" alt="Row 4 of 4 is being written, three rows are checked, with a stop key"> | <img src="docs/readme/3-done.png" alt="Four rows filled and checked, with Undo"> |
| The job by name, the reasons, every row, and who does what. | One row at a time. You can stop between rows. | Every row is read back from Numbers. Undo empties them again. |

Then Eti opens the summary mail. **You** check it and send it. That step is always yours.

<sub>The pictures in this README are drawn by the app's own interface code with made-up data.</sub>

## Why we built it

Computers have become good at *doing* office work. What is still missing is the moment before:

1. **Someone has to notice.** Most automation waits until you stop, realise "a tool could do this", and go and ask for it.
   In the middle of the fourth invoice nobody does.
2. **Someone has to explain.** You describe in a chat what is already open on your screen.
3. **Someone has to trust it.** An agent that surprises you once in your books gets switched off.

Code editors solved this for programmers. The suggestion appears where you type, one key accepts it, and ignoring it costs
nothing. People who move numbers from PDFs into tables all day don't have that yet. **Etc. is our answer: autocomplete for
the task, not for the text.**

The hard part is not clicking. It is *knowing which job this is, and when to keep quiet*. That is where we put the work.

## What makes it different

| | You have to | It knows the job from | Before it writes | Afterwards |
|---|---|---|---|---|
| **Pattern fill**, such as [Flash Fill](https://support.microsoft.com/en-us/office/using-flash-fill-in-excel-3f9bcf1e-db93-4890-94a0-1578341f73f7) | type an example next to the data | the pattern in one sheet | preview in the column | the app's undo |
| **Recorders**, such as the [Power Automate recorder](https://learn.microsoft.com/en-us/power-automate/desktop-flows/recording-flow) | record the flow, then start it or schedule it | your recorded steps | runs the steps | depends on the flow |
| **Prompted computer-use agents** | write a prompt | your description and the screen | differs by product | differs by product |
| **Etc.** | **just start working** | **the document and the table you have open** | **name, reasons, every row, who does what** | **every row read back, its own Undo** |

This compares how the tools are designed to be used. We have not raced them against each other.

Our edge in five sentences:

- **It comes to you.** No prompt, no flow to build, no window to switch to. One key says yes, one key waves it off.
- **It knows the job, not just the pattern.** "Statement no.", "Abrechnungsnr." and "Reference" are the same field. A
  payment reminder that mentions an invoice stays a payment reminder.
- **It would rather be silent than wrong.** Two jobs fit equally well? Eti says it isn't sure. Weak evidence? Nothing.
- **It earns autonomy.** A saved routine may run by itself only after three clean, checked runs. One Undo takes that away.
- **It works with no model at all.** The main flow runs on your Mac with plain code: no key, no cost per run, and the same
  answer every time.

## What it can do

### Notice

| Feature | What happens |
|---|---|
| **Recognises ten kinds of office work** | Compares the last 90 seconds with a library, in English and German. It **finishes** commission statements and supplier invoices. The other eight, such as delivery notes, travel expenses and bank statements, it **only recognises**, and it says so once. |
| **Continues a table you started** | Copy one row from another table. Eti works out which column feeds which and offers the rest. |
| **Learns new work from two examples** | Type the values of two PDFs of a new kind into Numbers. Eti learns which label fills which column and offers the rest of the folder. No recording and no setup. |
| **Catches a promise in a mail** | "We'll pay on Friday" becomes a Reminder for the next working day. "Already paid" does not. |
| **Takes an order** | Hold one key in any app and say "log these, but leave out Meridian", or type it on Home. |

### Ask

| You are offered something | You change it in your own words | You keep it |
|:---:|:---:|:---:|
| <img src="docs/readme/voice-offer.png" alt="Same for the other 3? with the three invoices listed"> | <img src="docs/readme/voice-change.png" alt="Heard: yes, but skip the last one"> | <img src="docs/readme/voice-save.png" alt="Save as Log invoices?"> |

- **Answer by key, click or voice.** "Yes, but skip the last one" changes the plan and asks for a *fresh* yes. A casual
  "okay" near the microphone is not a yes.
- **Set limits.** "Leave amounts over €1,000 to me" or "Skip Fern Press". Rules can only take rows out. They never approve anything.

### Finish

- **Writes where you work:** Numbers live, or a saved Excel, Word, CSV, text, Markdown or RTF file you choose, including lists and forms.
- **Shows who is driving:** a honey-coloured frame stands around the Numbers window while Eti changes it.
- **Hands over cleanly:** the mail is prepared and marked "not sent". What Eti left out is named, with the reason.
- **Takes it back:** Undo checks each row first and refuses to touch one you changed in the meantime.

### Learn

```mermaid
flowchart LR
    A["You do it<br/>by hand"] --> B["Eti offers<br/>the rest"]
    B -- "your yes" --> C["Every row<br/>read back"]
    C -- "Save as routine" --> D["Offers by itself<br/>next time"]
    D -- "3 clean runs" --> E["Runs by itself<br/>while you watch"]
    E -- "Undo, an error<br/>or a change" --> D
    classDef box fill:#FBEFC9,stroke:#B88A1E,color:#3A2B08
    class A,B,C,D,E box
```

Automatic runs exist only for Numbers routines you saved yourself, only in the original workbook and only while Numbers is in
front. Every routine has a switch to keep it asking. Work from PDFs and mails always asks.

<details>
<summary><b>The window: what Eti knows, did and may do</b></summary>
<br>

| Home | Routines |
|:---:|:---:|
| <img src="docs/readme/window-home.png" alt="Home: tell Eti what to do, today's activity, your apps"> | <img src="docs/readme/window-routines.png" alt="Routines: two kinds of work Eti takes over, eight it recognises, and what comes next"> |

You can also record a routine across apps and replay it with new values, with a yes for every action (**Teach Eti**).

</details>

## Architecture

**Rules first. A model only for what the rules cannot read. Code before every write. A person in charge.**

```mermaid
flowchart TB
    subgraph see["1 · See"]
        direction LR
        N["Numbers<br/>Apple Events"] ~~~ P["Preview<br/>PDF text"] ~~~ M["Mail<br/>Accessibility"] ~~~ F["Saved files<br/>xlsx, docx, csv"]
    end
    subgraph decide["2 · Decide by rules"]
        direction LR
        K["Known work<br/>10 kinds"] ~~~ H["Learned work<br/>labels, no values"] ~~~ R["Mail promises<br/>routine cards"]
    end
    subgraph ask["3 · Ask"]
        direction LR
        C["Plan card<br/>name, reasons, rows"] ~~~ Y["Key, click or voice"]
    end
    subgraph act["4 · Act and prove"]
        direction LR
        W["Write one row"] --> V["Read it back"] --> U["Receipt and Undo"]
    end
    L["Model gateway, optional<br/>masks, limits, checks"]
    O["OpenAI, your key<br/>off by default"]
    see --> decide
    decide --> ask
    ask -- "your yes" --> act
    decide <-. "unclear wording" .-> L
    L <-.-> O
    classDef box fill:#FFFCF3,stroke:#B88A1E,color:#3A2B08
    classDef opt fill:#F4F1E8,stroke:#9A8F74,color:#3A2B08,stroke-dasharray:4 3
    class N,P,M,F,K,H,R,C,Y,W,V,U box
    class L,O opt
    style see fill:#FBEFC9,stroke:#E3C565,color:#3A2B08
    style decide fill:#FBEFC9,stroke:#E3C565,color:#3A2B08
    style ask fill:#F4D06A,stroke:#B88A1E,color:#3A2B08
    style act fill:#FBEFC9,stroke:#E3C565,color:#3A2B08
```

Two parts run on the Mac. **The app** (Swift 6, SwiftUI, AppKit) sees documents and tables, shows the pill, writes and
undoes. **The engine** (Python, bundled in the app) reads mails, replays recorded routines and holds the only connection to a
model. They talk over 127.0.0.1 with a new token at every launch.
The gateway also helps with spoken changes and renamed buttons, always after you asked.

### Three speeds

A suggestion that arrives late is an interruption. So every question takes the fastest lane that is good enough:

| Lane | For | Answered by | Measured |
|---|---|---|---|
| **Reflex** | known documents, clear wording, table rows | rules and code | a few ms |
| **Autocomplete** | "You'll get yours on the 17th, full amount" | `gpt-6-luna`, picks one listed option | 0.43 s median |
| **Thinking** | "Leave out the expensive one and make it the 20th" | `gpt-6.1-terra`, after you asked | 1.5–1.8 s |

Eti offers a mail follow-up only after a pause, but it asks the model while you are still reading. When the pause ends,
the answer is already there: 5 ms instead of half a second.
<sub>One M4 Mac, one network, 12 December 2026, a handful of calls each.</sub>

### Technical decisions, and what they cost us

| Decision | Why | The price |
|---|---|---|
| **Rules before a model** | Fast, free, offline, explainable and testable. The card can always say *why*. | Unknown wording is missed until a rule or the model covers it. |
| **A model may choose, never act** | It picks from options that code listed. Dates, amounts and rows come from code, so a wrong number can't come from the model. | It can't invent a helpful new action. |
| **Talk to the app's data, not to pixels** | Apple Events and file formats give exact values and an exact read-back. Clicking is the fallback for recorded routines. | Every new app needs a connector. |
| **Write one row, read it back, then the next** | "Done" means *checked*, and Stop and Undo stay exact. | Slower than pasting a block. We also wait 0.6 s per row so you can follow. |
| **Learn from finished rows, not from keystrokes** | Two rows are enough, and labels and columns are all we need to keep. Before it counts, the learned mapping must reproduce exactly the row you typed. | Values need a label in the PDF. |
| **Approval belongs to one preview** | If the file, the mail or a rule changes, the old yes is void. | Sometimes you are asked twice. |
| **A native app with its own engine** | One app bundle, a panel that never steals the keyboard, real macOS permissions, the key in the Keychain. | macOS only. |
| **Cloud model over a small local one** | We measured it. The 1.5B local model was faster but nagged: 14 false nudges in 58. | Needs a key and a network, so it is optional. |

More detail: [How Eti decides](docs/architecture.md) · [The Mac app](desktop-native/README.md)

## Does it work?

An assistant that speaks first can fail in two ways: it nags, or it stays silent when it should help. Our own tests
only looked at the first. Now we count both.

<p align="center"><img src="docs/readme/when-to-speak.svg" alt="Promises caught and false nudges for five versions, values in the table below" width="100%"></p>

This paid off. Our first fix for nagging brought false nudges from 13 to 0, and every test was green. Comparing both
mistakes showed that the same fix had also cut the promises Eti catches from 33 to 14. We repaired it and turned the
comparison into [Langfuse experiments](docs/langfuse-reference/when-to-speak.md).

**Seen in Langfuse**, from test runs with fictional data:

<p align="center"><img src="docs/readme/langfuse-dashboard.png" alt="Langfuse dashboard: paid replies left alone rose from 0 to 0.6, requests for an invoice copy from 0 to 1" width="100%"></p>

After the first update, Eti stayed quiet on 3 of 5 "we already paid" replies. An offline replay found
the gap and the dashboard tracks it. With today's rules it is 5 of 5.

<p align="center"><img src="docs/readme/langfuse-trace.png" alt="Langfuse trace of a test run: a cell changes during the read-back, then a verified undo" width="80%"></p>

In this run a cell changes while Eti is writing. Eti notices on the read-back, stops and undoes its row.

| Version | Promises caught | False nudges | Only the 40 blind replies |
|---|---:|---:|---|
| Before the fix | 33/46 | 13/58 | 13/20 caught, 3/20 false |
| After our first fix | 14/46 | 0/58 | 9/20 caught, 0/20 false |
| **Today, rules only (default)** | **36/46** | **0/58** | **12/20 caught, 0/20 false** |
| Today, rules + `gpt-6-luna` | 40/46 | 0/58 | 16/20 caught, 0/20 false |
| Today, rules + local 1.5B model | 42/46 | 14/58 | 18/20 caught, 0/20 false |

**Quote the blind column.** A separate AI agent wrote those replies without seeing our rules. Our own cases flattered us. We
chose the threshold for `gpt-6-luna` after seeing the replies, so that row still needs a fresh test. The local model ran before that threshold existed.

**Recognising documents**, on 100 made-up papers:

| Set | Papers Eti should know | Other papers | Wrong kind |
|---|---|---|---:|
| 84 used while tuning | 32 named, 10 asked "is it this?", 20 missed | 22 of 22 left alone | **0** |
| 16 written before that tuning | 10 of 10 named | 6 of 6 left alone | **0** |

The 16 exposed one mistake on their first run, which we then fixed. Eti misses a lot on the hard set, and it never names the
wrong job. That is the trade we want. All of this is fictional data, so it says nothing about how often each case occurs in a real office.

**Tests:** 415 Swift and 539 Python tests pass on this version. They use simulated windows, a fake microphone and a fake Reminders store.

## Trust and privacy

- **Nothing goes to a model by default.** No usage data and no traces leave the app.
- **With your own OpenAI key and "Ask OpenAI when unsure" on,** the mail in question, the rows you want changed or the button names of a replay are sent.
  Card-like numbers, IBANs and common key formats are masked. **Names, mail addresses and short account numbers are not.**
  [Exactly what is sent](docs/architecture.md#what-leaves-the-mac)
- **The microphone** is off until you allow it. Speech is recognised on the Mac where macOS supports it, otherwise by Apple.
- **Learned work keeps no values.** It stores labels, column names and days. Your activity list and recordings do contain values or window images. They stay in
  `~/Library/Application Support/Pip` on this Mac.
- **Sending is yours.** The mail step only prepares a draft. Nothing is written without your yes, except by the automatic
  Numbers routines described above.

## Try it

You need macOS 15 or later, Swift 6.1 or later, and Numbers. The first build downloads a pinned Python.

```sh
sh desktop-native/build.sh                                        # builds desktop-native/dist/Etc.app
sh desktop-native/fixtures/statements/setup.sh ~/etc-demo         # fictional PDFs and two empty Numbers logs
open desktop-native/dist/Etc.app
```

1. Allow Accessibility and control of Numbers when macOS asks, and start watching.
2. Open a PDF from `~/etc-demo/statements` in Preview, then `Commission log.numbers`.
3. Eti peeks up. Press **⌃⏎** for yes, **⌃⎋** to wave it off.

<details>
<summary><b>Checks without permissions, keys or a model</b></summary>

```sh
sh desktop-native/verify.sh                                           # engine, mail replay; on a Mac also build and Swift tests
python3 -m unittest discover -s backend/tests                         # engine, recorder, replay
python3 -m backend.telemetry.nudge_eval '13c3718^1' 13c3718 .         # the rules-only rows of the table above
sh desktop-native/check-app.sh                                        # starts the engine inside the built app
```

</details>

## What is real and what is not

| Part | Status | What that means |
|---|---|---|
| [Etc. for the Mac](desktop-native/README.md) | **Real** | Reads the open documents and writes to Numbers, your chosen file or Reminders. |
| Teach Eti › **Record a routine** | **Real, early** | Records the apps you choose and replays with a yes per action. Not yet checked from start to finish. |
| Teach Eti › **bundled examples** | **Practice** | Accepts only the unchanged files in `demo-kit/`. Writes real copies and real Reminders. The expense example fills Eti's own local page, not a real portal. |
| [ERP posting](backend/erp/README.md) | **Practice** | Posts rows Eti filled and checked into a small ERP on this Mac: one yes, read-back, Stop, Undo by reversal. Runs from the Terminal, not yet from the app. The film's ERP scene is drawn. |
| ["Is this your work?"](backend/discover/README.md) | **Prototype** | Finds jobs that repeat, and their rhythm, in the history Eti keeps. Runs from the Terminal, not yet in the app. The film's scene is an animation. |
| Teach Eti › **Preview** and `--demo-…` start flags | **Scripted** | Made-up steps for showing the design. The pill has no demo tag. The window says it is a demo. `--demo-table` runs the real table code on made-up tables. |
| [Practice desk and Cua](app/README.md), [Chrome extension](chrome-extension/README.md), [website](website/README.md), [judge desk](demo-site/README.md), [Windows](desktop-shell/README.md) and [macOS practice app](desktop-macos/README.md) | **Earlier experiments** | Our way here, when Eti was still called Pip. Practice data only. |

**Not tested from start to finish on a real Mac yet:** a real Mail window to a saved Reminder, the real microphone (tests use a fake
one), record and replay in live apps, OpenAI from inside the app, and a signed and notarized download.

**Known limits**

- PDFs need text with `Label: value` lines. Scans and values that exist only in a PDF table are not read.
- A row with a missing, unclear or contradictory value is left out and named.
- Eti cannot tell a payment date from another date in the same mail, so it shows you the day before it saves.
- German replies about payments are mostly missed. For documents, the library does include German labels.
- Undo can't close the mail it opened, and says so.

## Where it goes next

- **More work it can finish.** Eight kinds are already recognised. Each needs its own steps and checks.
- **More places.** Excel and Outlook live, then forms in the browser.
- **Messier paper.** Scans and PDF tables.
- **Shared routines.** One person teaches it, the team reviews it, everyone gets the offer.

## The repository

| Folder | Contents |
|---|---|
| [`desktop-native/`](desktop-native/README.md) | The Mac app. `PipCore` holds the logic, `Pip` the interface. |
| [`backend/`](backend/watch/README.md) | The engine: mail recognition, model gateway, recorder and replay, evaluation, practice ERP, search for repeated work |
| [`contracts/`](contracts/README.md) | The local API |
| [`docs/`](docs/architecture.md) | Architecture, Langfuse evidence, the challenge |
| `app/`, `browser/`, `chrome-extension/`, `desktop-shell/`, `website/` and others | Earlier experiments |

**Team Fabulous Astra:** [Sparsh Roy](https://github.com/Bartuan3600) · [Maximilian Huang](https://github.com/maxihuang123-svg) · [Kai Qin](https://github.com/nkai7) · [Mert Ayvazoglu](https://github.com/mert-ayv)
<br><sub>For the team: [Team desk](TEAM-DESK.md) · [Contributor rules](AGENTS.md)</sub>
