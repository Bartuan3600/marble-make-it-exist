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
    this.parent = null;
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
  replaceChildren(...nodes) { for (const c of this.children) c.parent = null; this.children = []; this.append(...nodes); }
  append(...nodes) { for (const n of nodes) { n.parent = this; this.children.push(n); } }
  appendChild(n) { this.append(n); return n; }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((c) => c !== this); this.parent = null; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return this.attrs[k] ?? null; }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  removeEventListener(type, fn) { this.listeners[type] = (this.listeners[type] || []).filter((f) => f !== fn); }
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
      for (let p = this.parent; p; p = p.parent) if (p.matches?.(parts[0])) return this;
      return null;
    }
    for (let n = this; n; n = n.parent) if (n.matches?.(sel)) return n;
    return null;
  }
  all() { return this.children.flatMap((c) => [c, ...c.all()]); }
  querySelector(sel) { return this.all().find((n) => n.matches(sel)) || null; }
  querySelectorAll(sel) { return this.all().filter((n) => n.matches(sel)); }
  focus() { this.ownerDocument.activeElement = this; }
  /** Dispatch a bubbling event from this element up through the document. */
  fire(type, init = {}) {
    const e = { type, target: this, defaultPrevented: false, preventDefault() { this.defaultPrevented = true; }, stopPropagation() {}, ...init };
    for (let n = this; n; n = n.parent) for (const fn of [...(n.listeners[type] || [])]) fn(e);
    for (const fn of [...(this.ownerDocument.listeners[type] || [])]) fn(e);
    return e;
  }
}

export function createFakeDocument() {
  const doc = {
    listeners: {},
    activeElement: null,
    createElement: (tag) => new FakeElement(tag, doc),
    createElementNS: (_ns, tag) => new FakeElement(tag, doc),
    addEventListener(type, fn) { (doc.listeners[type] ||= []).push(fn); },
    removeEventListener(type, fn) { doc.listeners[type] = (doc.listeners[type] || []).filter((f) => f !== fn); },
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
  const body = mk("textarea", "body", draftDetails);
  const followDetails = mk("details", "follow");
  const date = mk("input", "date", followDetails);
  // The desk's own behaviour: "Read latest reply" un-hides the reply.
  read.addEventListener("click", () => { msg.hidden = false; });
  return { doc, queue, qBtn, heading, read, msg, draftDetails, body, followDetails, date };
}

export function key(target, k, extra = {}) {
  return target.fire("keydown", { key: k, altKey: false, ctrlKey: false, metaKey: false, shiftKey: false, ...extra });
}
