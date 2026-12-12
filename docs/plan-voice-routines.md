# Plan: Voice confirm + routine from prediction (thin slice for the demo)
Stand: 12.12.2026, 19:30 (all decisions vorläufig, Kai took the recommendations)

## Goal
Frictionless voice: after every offer the mic opens by itself; you say yes / no / "yes, but…" / a rule.
After Eti finishes the rest and it verified, it asks "Save as a routine?"; a saved routine offers by itself next time.

## Decisions
1. Tonight: thin slice in Numbers only; the rest after the hackathon. Must be usable and work in the live demo.
2. Mic stays open while the offer or card is on screen (no timer); it closes on finish, wave-off, Undo, or when you leave the window. Never before the first-start yes.
3. You can say: yes, no, "yes, but…", a rule ("always round to whole euros", "never for Acme").
4. A rule: Eti repeats it in one line, saved only after a second yes. Scope = this routine, unless "everywhere".
5. "Save as a routine?" right after the first verified finish. After 3 separate cases: quiet suggestion in Routines.
6. Pill while listening: live words + chip (Yes / Not now / Change / New rule / Save) + steady mic dot. No audio stored.
7. Name: Eti suggests one from table and column names; a spoken name replaces it; naming never blocks saving.
8. Next time: a saved routine offers as soon as its source appears, as a sure offer "From your routine '<name>'".
9. First start: opt-in step "Talk to Eti?", yes preselected.
10. Rules are visible under the routine (What Eti knows / Routines) with Remove.
11. Mis-hearing recovery: not for tonight.

## Who
- Maxi: everything not UI (PipCore intents, routine save/store/list, offer from saved routine, rule storage, tests).
- Kai + agent: plan, UI/UX (pill states, save card, rule line, Routines entry, first-start step), live rehearsal.

## Timeline (tonight)
- 20:00 UI sketches picked, backend contract agreed on issue 9
- 21:30 backend + UI on one branch, green verify.sh
- 22:00 live rehearsal on Kai's Mac (Numbers, fictional workbook)
- 22:30 freeze; film the moment; 23:30 submit
- Cut rule: if it is not live by 22:00, film the existing voice yes only and show this as "next".
12. UI: option B (pill + small card above it), card made even more minimal.
