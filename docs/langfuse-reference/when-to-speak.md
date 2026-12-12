# When should Pip speak? · Langfuse evidence and one-minute script

**We fixed Pip for nagging, and every test stayed green. Langfuse experiments show the fix also made it stop helping.** The same 104 fictional replies now score both mistakes on every revision.

| Revision | Promises caught | False nudges | Blind replies only |
|---|---:|---:|---|
| `8ad5bdc` before the #116 fix | 33/46 | 13/58 | 13/20 caught, 3/20 false nudges |
| `13c3718` after it, same rules as `main` at `99a1476` | **14/46** | 0/58 | 9/20 caught, 0/20 false nudges |
| This branch | **36/46** | 0/58 | 12/20 caught, 0/20 false nudges |

The built-in evaluation passed 72/72 on both sides of this branch's change, so it could not see the problem.

## How far to trust the numbers

- **Quote the blind column when you quote one number.** A separate AI agent wrote those 40 replies without seeing the rules or our cases. They were opened after the rule change was committed (`651db77`).
- `tuning` (32 replies) was used to write the rules. `held_out` (32) was committed first, but by the same author, who leaned towards wording Pip was likely to miss. It scores 15/16 here against 12/20 on blind replies, so our own cases flattered us.
- The replies are fictional. They say nothing about how often each wording occurs in real mail.
- The drop was found with the offline table below, then published as Langfuse experiments. Do not say that Langfuse alerted us.
- Known misses: German replies, replies that cancel one day and name another, and "Friday 11 December, full amount".

## Run it

Offline, no keys, no network:

```sh
python3 -m backend.telemetry.nudge_eval 13c3718^1 13c3718 .
```

As Langfuse experiments, with the three `LANGFUSE_*` values exported in the shell. Only the fictional replies are sent.

```sh
uv run --no-project --with langfuse==5.3.0 python -m backend.telemetry.nudge_eval --publish 13c3718^1 13c3718 .
```

Add `.+model` to let the OpenAI model read what the rules find unclear. It needs `OPENAI_API_KEY` and logs each call as a generation with its tokens. **No real model run exists yet.** The path was only checked against a fake server, so there is no quality or cost number to quote.

Publishing was checked on a local Langfuse 4.97. The stored scores matched the offline table.

## One-minute script

Use Langfuse's comparison view for the three runs. Filter `split = blind` when you show single replies.

| Time | Screen | Say |
|---|---|---|
| 0–10 s | Reply `nudge-103`: "You'll have the money on Friday, 18 December." Pip stays quiet. Then the evaluation line: 72/72 correct. | "Eti notices your next step and offers to do it. This customer just promised to pay. It said nothing, and all our tests were green." |
| 10–22 s | That item's trace in the `13c3718` run: `stay_silent`, `no_option_fits`, score `missed_help`. | "The trace shows why. It read the reply, but no rule recognised the wording." |
| 22–38 s | Compare `8ad5bdc` with `13c3718`. | "So we ran the same 104 replies through both versions. Our last fix took false nudges from thirteen to zero. It also cut the promises we catch from thirty-three to fourteen." |
| 38–50 s | Add this branch's run. | "Now we score both mistakes. After the new fix we catch thirty-six, still with zero false nudges." |
| 50–60 s | Blind score, then one reply that still fails. | "On replies written by someone who never saw our rules it's twelve of twenty. That's our next job, and now we can see it." |
