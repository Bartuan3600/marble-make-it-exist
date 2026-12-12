# The ERP step

The film shows Eti posting commission statements into a company ERP, labelled "Simulated". This is the code for that step,
against a practice ERP on this Mac. It is not connected to a real one.

```sh
python3 -m backend.erp            # the commission rows Eti filled and checked last in Numbers
python3 -m backend.erp --sample   # the film's four fictional statements, without the app
```

The page opens in the browser, the Terminal shows the plan. `yes` starts it, Control-C stops it, `undo` takes it back.

- **Input:** only rows Eti wrote and read back, from the newest finished run that was not undone.
- **Formats:** the log says "Nov 2026" and "€1,240.00", the ERP wants 11/2026 and 1240.00. Another currency or an unclear
  number is never guessed. That row is left to the person, with the reason.
- **One yes, one plan:** a yes works once and only for the rows shown.
- **Checks:** the form is read back after every field, the posting after "Post". The first mismatch ends the run.
- **No double posting:** posted statements are left out. If the ERP doesn't answer, Eti looks up what is there and does not
  post again.
- **The person wins:** if somebody types in the form, Eti stops and leaves it alone.
- **Undo** reverses its own postings with a second entry, as accounting does. If one was changed, it touches none.

**For a real ERP** you write one adapter with the five calls in `ERP` (`poster.py`). The rules above stay the same. Still
missing: the step in the app's plan card, a saved receipt for Undo after a restart, and login and rights.

Tests: `python3 -m unittest backend.tests.test_erp`
