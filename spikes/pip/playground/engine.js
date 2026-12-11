// In-page stand-in for copilot.py, so Pip runs in any browser with no Python.
// Same rules as decide()/act()/record(): routines, asking, learning, case safety, verified receipt.
{
  const $ = (id) => document.getElementById(id);
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const TODAY = new Date(2026, 11, 7);
  const MONTHS = "january february march april may june july august september october november december".split(" ");
  const DATE_RE = new RegExp("\\b(\\d{1,2})\\s+(" + MONTHS.join("|") + ")\\b", "i");
  const VAGUE_RE = /\b(next week|next month|end of (the |this )?month|after|once)\b/i;
  const REQUEST_RE = /\b(resend|send (it|us|me)|can't find|cannot find|copy of|which invoice|wrong (amount|invoice))\b|\?/i;
  const SITUATIONS = {
    date: "a reply names a payment date",
    vague_timing: "a reply gives timing but no date",
    no_timing: "a reply has no date or timing",
    request: "the customer asks for something instead of promising payment",
  };
  const RECORDED = { "demo-01": "INV-118", "demo-02": "INV-204" };
  const iso = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
  const label = (d) => d.toLocaleDateString("en-GB", { weekday: "short", day: "numeric", month: "short" }).replace(",", "");

  window.pipRoutines = [
    { id: "promised-date-followup", match: "date", when: "A reply names a payment date", do: "follow_up", learned_from: ["demo-02"], times_applied: 0 },
    { id: "vague-promise-reminder", match: "no_timing", when: "A reply has no date or timing", do: "reminder", learned_from: ["demo-01"], times_applied: 0 },
  ];
  const changed = () => document.dispatchEvent(new Event("pip-routines"));

  function classify(reply) {
    const m = reply.match(DATE_RE);
    if (m) {
      const d = new Date(2026, MONTHS.indexOf(m[2].toLowerCase()), +m[1]);
      if (d < TODAY) d.setFullYear(2027);
      return ["date", d, m[0]];
    }
    if (REQUEST_RE.test(reply)) return ["request", null];
    if (VAGUE_RE.test(reply)) return ["vague_timing", /next week/i.test(reply) ? new Date(2026, 11, 14) : null];
    return ["no_timing", null];
  }

  function decide({ id, name, reply }) {
    const [kind, d, phrase] = classify(reply);
    const extra = d ? { date: iso(d), date_label: label(d) } : {};
    extra.reason =
      kind === "date" ? `${name} promised "${phrase}".`
      : kind === "request" ? `${name} is asking for something, not promising payment.`
      : kind === "vague_timing" ? `${name} gave timing but no date.`
      : "No payment date in the reply.";
    const r = window.pipRoutines.find((r) => r.match === kind);
    if (!r) return { ...extra, action: "ask", question: `${extra.reason} What should I do?`, reason: "None of my routines cover this yet.", match: kind, situation: SITUATIONS[kind] };
    extra.reason += ` Learned from ${r.learned_from.map((x) => (RECORDED[x] ? "your recorded run on " + RECORDED[x] : x)).join(", ")}.`;
    if (r.do === "reminder") extra.draft = `Hi ${name},\n\nA friendly reminder that invoice ${id} is overdue. Could you confirm a payment date?\n\nThanks!`;
    return { ...extra, action: r.do, routine: r.id };
  }

  window.copilotTraces = { pause_s: 2.6, other_step_s: 1.1, by_hand_s: 6.6, runs: 2 };
  window.copilotDecide = async (c) => (await wait(350), decide(c));

  async function point(el) {
    el.scrollIntoView({ block: "nearest" });
    const r = el.getBoundingClientRect();
    window.copilotCursor(r.left + Math.min(r.width / 2, 60), r.top + r.height / 2);
    await wait(520);
  }

  async function act(d) {
    let n = 2;
    const onCase = async (el) => {
      if (!$("heading").textContent.endsWith(d.id)) throw new Error("wrong case");
      window.copilotStep?.(n++);
      await point(el);
    };
    let expected;
    try {
      if (d.action === "follow_up") {
        await onCase($("follow").querySelector("summary"));
        $("follow").open = true;
        await onCase($("date"));
        $("date").value = d.date;
        await onCase($("saveDate"));
        $("saveDate").click();
        expected = "Follow-up on " + d.date;
      } else {
        await onCase($("draft").querySelector("summary"));
        $("draft").open = true;
        await onCase($("body"));
        $("body").value = d.draft;
        await onCase($("saveDraft"));
        $("saveDraft").click();
        expected = "Reminder drafted";
      }
    } catch {
      return { ok: false, status: `Stopped: ${d.id} is no longer open, nothing was saved` };
    }
    window.copilotStep?.(5);
    await wait(350);
    const status = $("status").textContent;
    return { ok: $("heading").textContent.endsWith(d.id) && status.includes(expected), status };
  }
  window.copilotAct = (d) => act(d).then((r) => window.copilotDone(r));

  window.copilotFeedback = (e) => {
    if (e.outcome === "always") {
      const id = `learned-${e.match}-${e.do}`.replaceAll("_", "-");
      window.pipRoutines = window.pipRoutines.filter((r) => r.id !== id);
      window.pipRoutines.unshift({ id, match: e.match, when: SITUATIONS[e.match].replace(/^./, (c) => c.toUpperCase()), do: e.do, learned_from: [e.case], times_applied: 0, learned: true });
      changed();
    } else if (e.outcome === "accepted" && e.routine) {
      const r = window.pipRoutines.find((r) => r.id === e.routine);
      if (r) r.times_applied++;
      changed();
    }
  };
  window.pipForget = (id) => {
    window.pipRoutines = window.pipRoutines.filter((r) => r.id !== id);
    changed();
  };
}
