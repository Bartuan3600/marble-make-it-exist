# "Is this your work?"

The film's first chapter shows Eti finding a job that repeats every month, labelled "Early preview". This is a prototype of
that search. The app does not show its proposals yet.

```sh
python3 -m backend.discover --sample   # a made-up quarter: three jobs repeat, the rest is noise
python3 -m backend.discover            # what Eti kept on this Mac
```

**What it sees:** which kind of document was opened, which label filled which column, and when. Never a value or a keystroke.
By default it reads what Eti keeps anyway: finished table runs and work learned by hand. It can also read a step log, but
nothing in the app writes one. A log line with any other key is refused.

**How it decides** (plain code, all numbers are first guesses):

1. *Cut:* a new piece of work starts after 10 quiet minutes, or with the next document after a save or a mail draft.
2. *Compare:* same table, then half for the order of the steps and half for label → column pairs. 0.75 to every member of a
   group is needed, so groups cannot drift.
3. *Ask:* only after three different days. Six rows in one sitting count once.
4. *Rhythm:* said from four times on and only if it is clear. It never starts anything.
5. *Answer:* a yes or no is only noted. After a no it stays quiet for two weeks, and until the work was done again.
   Writing still needs the normal plan and its own yes.

**Checked so far:** on the made-up quarter it finds the three jobs and none of the decoys (a lot on one day, done only twice,
read but never filled). We wrote that quarter ourselves, so it shows the rules work, not how well they do on real days.
For that we need a log from people who agreed to it.

Tests: `python3 -m unittest backend.tests.test_discover`
