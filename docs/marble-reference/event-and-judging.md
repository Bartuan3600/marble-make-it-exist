# Event logistics, judging and deliverables

> Sources: Hack&More event pages (team, event, Marble challenge, submission; read Fri 11 Dec, about 18:40)
> and Marble's kickoff slides ([marble-brief-slides.pdf](marble-brief-slides.pdf)).
> The starters, datasets and trace formats are covered in [README.md](README.md), [starters.md](starters.md)
> and [datasets-and-traces.md](datasets-and-traces.md).

## Key facts

| | |
|---|---|
| Platform | https://app.hackandmore.de/h/csee-x-openai-hackathon |
| Team | **Fabulous Astra**: Maximilian Huang, Kai Qin, Sparsh Roy, Mert Ayvazoglu (locked) |
| Track | Marble Cognition Track (our first choice) |
| **Submission** | **Sat 12 Dec, 23:59 CET. This is a hard deadline.** Our feature freeze is about 20:30 (AGENTS.md). |
| Judging | Sun 13 Dec, 09:00–12:00, first round. Winners at 12:30, online. |
| Organizer contact | info@csee.tech |

Meals at the CSEE Office: Fri dinner 19:00 · Sat breakfast 09:30 · lunch 12:30 · dinner 19:00.

## How we are judged

The challenge page lists four criteria: **timing, trust, depth and fit.**

| Criterion | Question from the challenge page |
|---|---|
| **Timing** | Does it help at the right moment and stay quiet otherwise? |
| **Trust** | Does it ask instead of surprising? |
| **Depth** | Is it real computer use? |
| **Fit** | Does it fit into someone's day? |

The challenge page also says the person must be able to **steer the agent or wave it off without leaving
their desktop app or browser tab**. We choose the workflow and the interface: a shortcut, a quiet nudge,
or something new.

## What we hand in

1. **Demo video**
2. **Code with a README**
3. **Short pitch deck**

On the platform, a **title** is required and the description is optional. Whoever presses *Start Submission*
becomes the submitter. Teammates can read the draft and take it over. Agree on one submitter.

## The bar Marble showed (slides, p. 9–10: "Done in 7 seconds")

- **Setup:** a mail inbox next to an *AP Invoice Log* spreadsheet. The user opens a vendor invoice email
  (Northwind Supplies, INV-4471, €1,284.50, PO-2209).
- **The recognized-task card:** a card appears reading **"RECOGNIZED TASK: Log a vendor invoice in the AP tracker.
  Matched to 37 past runs · 6 steps · about 2 min by hand"**.
- **The six steps:** open the invoice email → open the PDF attachment → enter vendor and invoice number →
  copy date, amount and due date → set GL code and status → reply to confirm receipt.
- **The result:** the row is logged as *Pending approval*, and the reply "logged and sent for approval" is sent.
  **"Done in 7 s. This usually takes about 2 min by hand." "You never left the task."**

What the card shows:

- the recognized task name;
- the number of past runs it matched;
- the step count;
- the time it takes by hand;
- live step checkmarks;
- the final time saved.

The "Coworker inline" pattern from their product (slide p. 5) works like this:

- a step list with the tool each step uses (Outlook, SAP, Policy v3);
- **Ready for review → Edit / Approve**;
- skills that get versioned and loosen over time ("v14: refunds under €500 now run without review").

**Human in the loop:** drafts wait for approval where judgement matters, and exceptions go to a person.

## Marble context for the pitch

- **What they build:** "AI coworkers" that learn how work actually gets done from recorded desktop work.
- **The pipeline:**
  1. **Capture:** a desktop client records screenshots, keystrokes, clicks, the accessibility tree and app events.
  2. **Understand:** the recordings become a process ontology covering variants, handovers and the happy path.
  3. **Identify:** each workflow is scored for automation and ranked by hours.
  4. **Automate:** AI coworkers take over, with human approval.
  5. **Measure:** impact, drift and adoption are tracked over time.
- **Their thesis:** *"Agents are no longer limited by what they can do, but by what they know."*
- **Target industries:** financial services (KYC, reconciliation), insurance (claims triage, underwriting),
  professional services (proposals, intake) and private equity (one playbook rolled out across portfolio companies).
- **Their core brief (slide p. 8):** Notice → Recall → Ask → Finish. On that slide, **Notice** is the step
  marked "WE WANT YOU!". It is the part they most want teams to solve.

## Open questions for the team

These are questions only. The plan and tasks come from Sparsh (AGENTS.md).

- Who owns the demo video, the pitch deck and the platform submission, and by when on Saturday?
- Which workflow, and which "notice" trigger and wave-off interaction, does the demo show?
