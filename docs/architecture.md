# How Eti decides · architecture

**Rules first, a model only for what the rules cannot read, code before every write, and a person in charge.**

Nothing is written without your yes, with one exception: a Numbers routine you saved yourself may run on its own after three
clean, checked runs. It runs only in the original workbook and while Numbers is in front. An Undo, an error or a change puts it back to asking,
and each routine has a switch that keeps it asking.

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
        W["Watcher<br/>window text of allowed apps"]
        A["Etc. app<br/>pill, voice, keys"]
        subgraph api["Local API · the only process with the key"]
            R["1 · Reflex<br/>rules and code"]
            G["Model gateway<br/>budget, masking, strict answers, call log"]
            C["Code check<br/>ids, dates, risk, unchanged source"]
        end
        X["Reminders, Numbers, files,<br/>replayed clicks"]
    end
    O2["2 · Autocomplete<br/>gpt-6-luna, Decisions API"]
    O3["3 · Thinking<br/>gpt-6.1-terra / luna"]
    W -- "reads ahead" --> R
    W -- "after the pause" --> R
    R -- "clear" --> C
    R -- "unclear wording" --> G
    A -- "spoken change, renamed button" --> G
    G <--> O2
    G <--> O3
    G --> C
    C -- "offer" --> A
    A -- "your yes" --> X
    X -- "read back, Undo" --> A
```

## Three speeds

A suggestion that arrives late is an interruption. So each job gets the fastest lane that is good enough.

| Lane | Job | Answered by | Measured |
|---|---|---|---|
| **1 · Reflex** | Clear wording, known documents, table copies | Rules and code | a few ms |
| **2 · Autocomplete** | "You'll get yours on the 17th, full amount" | `gpt-6-luna`, Decisions API. It picks one listed option and writes no text | 0.43 s median |
| **3 · Thinking** | "Leave out the expensive one and make it the 20th"; a replay whose button was renamed | `gpt-6.1-terra` | 1.5–1.8 s, after you asked |
| | "Push it a fortnight" on a mail offer | `gpt-6-luna`, Responses API | 0.6–0.9 s |

**Learning a task.** After two rows typed from two PDFs, Eti knows which label fills which column and offers the rest of the folder. It is plain code and no model: each cell must stand in the PDF behind a label, only what both rows share counts, and the code that fills the table must first give back exactly the typed row. Labels and columns are kept, values and keystrokes are not. [Details](../desktop-native/README.md#work-it-learns-from-you)

**Reading ahead.** Eti offers something only after a two-second pause. The model is asked 0.6 s after your hands come to rest, while you are still reading. When the pause ends the answer is already there: 5 ms instead of half a second. One text is asked once, also when both requests overlap. Reading ahead can never show anything.

Measured on one M4 Mac and one network on 12 December 2026, a handful of calls each. A first call after a break took up to 2.5 s; the local API makes one warm-up call when it starts.

## What each side may do

| A model may | Only code may |
|---|---|
| pick one of the options on a routine card | read dates and amounts, compute the follow-up day |
| say which listed rows stay, and name one later day | copy, write and read back table rows |
| pick one listed control that replaces a renamed one | decide which controls are listed: never one that sends, pays or deletes |
| map a correction to one allowed change | check it, then ask for a fresh yes |

The controls that send, pay or delete come from a fixed list of English and German words
([safety.py](../backend/executor/safety.py)). A button in another language, or with a word that isn't on the list, is not
filtered out. The person still confirms the new name before anything is clicked.

When they disagree:

| Rules | Model | Result |
|---|---|---|
| clear | not asked | offer |
| "already paid", "send a copy" | anything | silent |
| match | agrees | offer |
| no match | sure (0.6 or more), and code finds exactly one day and no veto phrase | "Maybe follow up Fri 18 Dec?" |
| no match | less sure | silent |
| any | slow, offline, refused, wrong shape | the rules alone |

A "Maybe" offer is checked again at your yes. If the mail changed, names a second day or the day does not fit, nothing is saved.
This check is code, but it repeats the same date rules. It can tell that the mail names one day and that the follow-up
fits it. It cannot tell a payment date from another date, such as a meeting.

## What leaves the Mac

Nothing, until you add your own key in Settings and turn on **Ask OpenAI when unsure**.

- **For a mail:** Eti reads up to 4,000 characters of the matched window and cuts them to the latest reply: text
  marked with `>`, "On … wrote:", "Am … schrieb …:" or an Outlook header block is left out. That text goes out with the case ID, the window's case title and the dates and amounts code read from it. If the cut fails to find
  where the reply ends, older text can be in it.
- **For a change to a table or a replay:** what you said and the rows under review, or the app, the window title and the
  names of its controls. [policy.py](../backend/llm/policy.py) lists it per job.
- **Masked first:** card-like numbers (13 to 19 digits), IBANs and common key formats. **Not masked:** names, mail addresses
  and short account numbers.
- **Not part of any request:** the field values of a replay, and notes about other cases from the session.
- **Storage at OpenAI:** requests to the Responses API set `store: false`. The Decisions API, which reads unclear mails,
  gets no such setting from us. OpenAI may keep abuse logs for both.
- **The key** is in the Keychain. While the app runs it is also an environment variable of one child process, the local
  API. Programs running as the same user can read it there. This limits exposure and is not a sandbox. The watcher and the replay helper ask the API and never get the key.
- **On this Mac:** Eti's helpers talk over 127.0.0.1, never through a proxy. The app makes a new token at each launch, and the
  local API and the offer feed refuse requests without it. Only the health check is open. The model is switched in
  Settings, not over HTTP.
- **Your drafts:** Eti does not read ahead while the cursor is in a text field. An offer check after a pause can still
  include text you are writing in that window.
- **Reused answers:** a successful answer for the same mail text is reused for ten minutes, then asked again.
- **The call log** keeps job, model, time, tokens and outcome, no text. It stays in the local API's memory. The app exports no
  model calls to Langfuse. The evaluation in [when-to-speak.md](langfuse-reference/when-to-speak.md) does that separately.

## Why not a local model?

We tried. On our 104 fictional replies a 1.5B model was the fastest (0.25 s) and raised 14 false nudges out of 58. A 3B model added no correct offer over the rules. `gpt-6-luna` caught four more promises than the rules with no false nudge. [Numbers and their limits](langfuse-reference/when-to-speak.md#with-a-real-model).

The gateway still speaks to any OpenAI-compatible server on this Mac (`PIP_LLM_MODE=local`), so a better small model can replace lane 2 without a code change.

## What is scripted

Anything started with a `--demo-*` flag, the preview runs in Teach Eti and the practice website. None of them calls a
model. The pill itself shows no demo tag. The window says that a run is a demo, and Teach Eti marks its previews
"Sample". `--demo-table` is in between: the real table code works on made-up tables in memory.

The bundled examples in Teach Eti accept only the unchanged files from `demo-kit/`. They write real new copies and real
Reminders, but the expense example fills Eti's own local page, not someone else's portal. Everything else acts on
the real app or file.

## Where it is

| Part | File |
|---|---|
| Jobs, models, budgets, fallbacks | [backend/llm/policy.py](../backend/llm/policy.py) |
| Requests, masking, call log | [backend/llm/client.py](../backend/llm/client.py) |
| Row changes and renamed buttons | [backend/llm/assist.py](../backend/llm/assist.py) |
| Who wins when rules and model disagree | `choose_tier` in [backend/recall/engine.py](../backend/recall/engine.py) |
| Reading ahead | `_read_ahead` in [backend/watch/core.py](../backend/watch/core.py) |
| Checks before a save | `reminder_conflict` in [backend/recall/checks.py](../backend/recall/checks.py) |
| Replay and renamed controls | [backend/watch/teach_replay.py](../backend/watch/teach_replay.py) |
| Switch, key, spoken row changes | [ModelAccess.swift](../desktop-native/Sources/PipCore/ModelAccess.swift), [Steering.swift](../desktop-native/Sources/PipCore/Steering.swift) |

```sh
python3 -m unittest backend.tests.test_llm_gateway                # no network
ETC_LIVE_OPENAI=1 OPENAI_API_KEY=… python3 -m unittest \
    backend.tests.test_llm_gateway.UnknownWordingOnTheMac          # one fictional mail, real OpenAI
OPENAI_API_KEY=… python3 -m backend.telemetry.nudge_eval . .+model   # rules against rules + model
```
