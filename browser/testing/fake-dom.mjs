/** Tiny dependency-free DOM + fake clock for browser/test_notice.mjs (not shipped to the page). */

export function createFakeClock(start = 1000) {
  let t = start;
  let seq = 0;
  let timers = [];
  return {
    now: () => t,
    setTimer(fn, ms) {
      const id = ++seq;
      timers.push({ id, at: t + ms, fn });
      return id;
    },
    clearTimer(id) {
      timers = timers.filter((x) => x.id !== id);
    },
    pending: () => timers.length,
    /** Advance time, running due timers in order (microtasks flushed between them). */
    async advance(ms) {
      const end = t + ms;
      for (;;) {
        const due = timers.filter((x) => x.at <= end).sort((a, b) => a.at - b.at || a.id - b.id)[0];
        if (!due) break;
        timers = timers.filter((x) => x !== due);
        t = Math.max(t, due.at);
        due.fn();
        await flush();
      }
      t = end;
      await flush();
    },
  };
}
export const flush = async () => {
  for (let i = 0; i < 20; i++) await Promise.resolve();
};

class FakeClassList {
  constructor() { this.set = new Set(); }
  add(c) { this.set.add(c); }
  remove(c) { this.set.delete(c); }
  contains(c) { return this.set.has(c); }
  toggle(c, force) { const on = force === undefined ? !this.set.has(c) : Boolean(force); if (on) this.set.add(c); else this.set.delete(c); return on; }
}

export class FakeElement {
  constructor(tagName, doc) {
    this.tagName = tagName.toUpperCase();
    this.ownerDocument = doc;
    // Browser-shaped tree: only parentNode / parentElement exist (no ad-hoc ".parent"), like a real DOM.
    this.parentNode = null;
    this.children = [];
    this.dataset = {};
    this.classList = new FakeClassList();
    this.attrs = {};
    this.listeners = {};
    this.hidden = false;
    this.value = "";
    this.textContent = "";
    this.open = false;
    this.id = "";
    this.className = "";
    this.style = {};
    this.type = "";
    this.title = "";
  }
  get parentElement() { return this.parentNode && this.parentNode.tagName ? this.parentNode : null; }
  get isConnected() { let n = this; while (n.parentNode) n = n.parentNode; return n === this.ownerDocument.body; }
  get nextSibling() { const p = this.parentNode; if (!p) return null; return p.children[p.children.indexOf(this) + 1] || null; }
  contains(n) { for (let x = n; x; x = x.parentNode) if (x === this) return true; return false; }
  replaceChildren(...nodes) { for (const c of this.children) c.parentNode = null; this.children = []; this.append(...nodes); }
  append(...nodes) { for (const n of nodes) { n.remove(); n.parentNode = this; this.children.push(n); } }
  appendChild(n) { this.append(n); return n; }
  insertBefore(n, ref) {
    n.remove();
    n.parentNode = this;
    const i = ref ? this.children.indexOf(ref) : -1;
    if (i < 0) this.children.push(n); else this.children.splice(i, 0, n);
    return n;
  }
  after(...nodes) { const p = this.parentNode; if (!p) return; let ref = this.nextSibling; for (const n of nodes) p.insertBefore(n, ref); }
  remove() { if (this.parentNode) this.parentNode.children = this.parentNode.children.filter((c) => c !== this); this.parentNode = null; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return this.attrs[k] ?? null; }
  addEventListener(type, fn, opts) {
    const capture = typeof opts === "boolean" ? opts : Boolean(opts && opts.capture);
    (this.listeners[type] ||= []).push({ fn, capture });
  }
  removeEventListener(type, fn, opts) {
    const capture = typeof opts === "boolean" ? opts : Boolean(opts && opts.capture);
    this.listeners[type] = (this.listeners[type] || []).filter((l) => l.fn !== fn || l.capture !== capture);
  }
  matches(sel) {
    if (sel.startsWith("#")) return this.id === sel.slice(1);
    if (sel.startsWith(".")) return String(this.className).split(/\s+/).includes(sel.slice(1));
    const m = sel.match(/^\[([\w-]+)="([^"]*)"\]$/);
    if (m) return (this.attrs[m[1]] ?? null) === m[2];
    return this.tagName === sel.toUpperCase();
  }
  closest(sel) {
    const parts = sel.trim().split(/\s+/);
    if (parts.length === 2) {
      // "<ancestor> <self>"
      if (!this.matches(parts[1])) return null;
      for (let p = this.parentNode; p; p = p.parentNode) if (p.matches?.(parts[0])) return this;
      return null;
    }
    for (let n = this; n; n = n.parentNode) if (n.matches?.(sel)) return n;
    return null;
  }
  all() { return this.children.flatMap((c) => [c, ...c.all()]); }
  querySelector(sel) { return this.all().find((n) => n.matches(sel)) || null; }
  querySelectorAll(sel) { return this.all().filter((n) => n.matches(sel)); }
  focus() { this.ownerDocument.activeElement = this; }
  /**
   * Dispatch an event with the browser's phase order: document capture -> ancestors capture -> target
   * (registration order) -> ancestors bubble -> document bubble. stopPropagation is honoured between nodes.
   */
  fire(type, init = {}) {
    const doc = this.ownerDocument;
    const e = { type, target: this, defaultPrevented: false, stopped: false, preventDefault() { this.defaultPrevented = true; }, stopPropagation() { this.stopped = true; }, ...init };
    const chain = [];
    for (let n = this.parentNode; n; n = n.parentNode) chain.push(n); // nearest ancestor first
    const run = (node, phase) => {
      for (const l of [...(node.listeners[type] || [])]) {
        if ((phase === "capture" && !l.capture) || (phase === "bubble" && l.capture)) continue;
        l.fn(e);
      }
    };
    for (const node of [doc, ...[...chain].reverse()]) { run(node, "capture"); if (e.stopped) return e; }
    run(this, "target"); if (e.stopped) return e;
    for (const node of [...chain, doc]) { run(node, "bubble"); if (e.stopped) return e; }
    return e;
  }
}

export function createFakeDocument() {
  const doc = {
    listeners: {},
    activeElement: null,
    createElement: (tag) => new FakeElement(tag, doc),
    createElementNS: (_ns, tag) => new FakeElement(tag, doc),
    addEventListener(type, fn, opts) { FakeElement.prototype.addEventListener.call(doc, type, fn, opts); },
    removeEventListener(type, fn, opts) { FakeElement.prototype.removeEventListener.call(doc, type, fn, opts); },
    querySelector: (sel) => doc.body.querySelector(sel),
    querySelectorAll: (sel) => doc.body.querySelectorAll(sel),
    getElementById: (id) => doc.body.querySelector("#" + id),
  };
  doc.body = new FakeElement("body", doc);
  doc.head = new FakeElement("head", doc);
  return doc;
}

/** Builds the Marble practice desk skeleton: queue, heading, #read, #msg, details>textarea#body, details>input#date. */
export function createDesk({ caseId = "INV-204", name = "Fern Workshop", reply = "Thanks for checking. We will pay this Friday, 11 December." } = {}) {
  const doc = createFakeDocument();
  const mk = (tag, id, parent) => {
    const n = doc.createElement(tag);
    if (id) n.id = id;
    (parent || doc.body).append(n);
    return n;
  };
  const queue = mk("div", "queue");
  const qBtn = mk("button", "", queue);
  const heading = mk("h2", "heading");
  heading.textContent = name + " / " + caseId;
  const read = mk("button", "read");
  const msg = mk("blockquote", "msg");
  msg.hidden = true;
  msg.textContent = reply;
  const draftDetails = mk("details", "draft");
  // Like the real practice desk: <details><label>Reminder draft <textarea id="body"></label><button>Save</button></details>
  const bodyLabel = mk("label", "", draftDetails);
  const body = mk("textarea", "body", bodyLabel);
  mk("button", "saveDraft", draftDetails);
  const followDetails = mk("details", "follow");
  const dateLabel = mk("label", "", followDetails);
  const date = mk("input", "date", dateLabel);
  mk("button", "saveDate", followDetails);
  // The desk's own behaviour: "Read latest reply" un-hides the reply.
  read.addEventListener("click", () => { msg.hidden = false; });
  return { doc, queue, qBtn, heading, read, msg, draftDetails, body, bodyLabel, followDetails, date, dateLabel };
}

export function key(target, k, extra = {}) {
  return target.fire("keydown", { key: k, altKey: false, ctrlKey: false, metaKey: false, shiftKey: false, ...extra });
}
