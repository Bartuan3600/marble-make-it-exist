import { build, transform } from "esbuild";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { createMockBackend } from "../desktop/mock-backend.mjs";
import { validateDef, ENDPOINT_DEFS } from "../desktop/contract-validate.mjs";
import { buildNoticeEvent, MIN_IDLE_MS } from "../browser/notice.js";
import { buildExecutionRequest } from "../desktop/pill-state.mjs";

process.chdir(fileURLToPath(new URL(".", import.meta.url)));
const read = file => readFileSync(file, "utf8").replaceAll("\r\n", "\n");
const json = file => JSON.parse(read(file));
const schema = json("../contracts/schemas.json");
const mock = createMockBackend();
function replay(path, input) {
  const {request, response} = ENDPOINT_DEFS[path];
  assert.deepEqual(validateDef(schema, request, input), []);
  const output = mock.handle(path, input);
  assert.deepEqual(validateDef(schema, response, output), []);
  return output;
}

// Only the two public-practice invoices. Check them against the desk and traces.
const fixtures = json("../spikes/pip/agent/cases.json");
const reference = read("../docs/marble-reference/upstream/app/index.html");
const cases = ["INV-204", "INV-118"].map((id, i) => {
  const {name, reply} = fixtures.find(c => c.id === id);
  for (const text of [id, name, reply]) assert(reference.includes(text));
  const trace = json("../docs/marble-reference/upstream/data/invoice-follow-up/rollouts/demo-0" + (2-i) + ".json");
  assert.equal(trace.provenance, "synthetic");
  assert(trace.events[0].target.includes(id));
  const proposal = replay("/api/v1/notice", buildNoticeEvent({
    sessionId: "check", caseId: id, caseTitle: name, visibleText: reply,
    idleMs: MIN_IDLE_MS, replyVisible: true, userTyping: false,
  }));
  assert.equal(proposal.evidence_quote, reply);
  assert.equal(proposal.ghost_fields[0].field_id, i ? "reminder-draft" : "followup-date");
  const execution = buildExecutionRequest(proposal);
  if (!i) assert.equal(execution.edited_values["followup-date"], "2026-12-14");
  const receipt = replay("/api/v1/execute", execution);
  assert.equal(receipt.status, i ? "awaiting_send_confirmation" : "done");
  if (i) {
    const kept = replay("/api/v1/confirm-send", {run_id: receipt.run_id, confirmed: false});
    assert.equal(kept.status, "done");
    assert.equal(kept.undo_token, receipt.undo_token);
  }
  assert.equal(replay("/api/v1/undo", {undo_token: receipt.undo_token}).status, "undone");
  return {id, name, reply};
});

// Pip is the German Shepherd mascot (Soft Ambient Variant 4). Same shapes and palette as desktop/pip-ui.mjs,
// drawn as flat inline SVG so several Pips can share one document. Nothing from spikes/ is shipped.
// German Shepherd Pip (Soft Ambient Variant 4): same shapes and palette as desktop/pip-ui.mjs, flat-filled so many can share a page.
function shepherdSvg(pose) {
  const ink = "#3b2d03", ochre = "#b08734", bronze = "#6b4e08", honey = "#f4d36b", brass = "#d9b04a";
  const earOut = "M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z";
  const earIn = "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z";
  const droop = pose === "sleeping";
  const perk = pose === "happy" || pose === "curious" || pose === "thinking";
  const ear = (side) => {
    const flip = side === "r" ? "translate(56 0) scale(-1 1)" : "";
    const cx = side === "r" ? 41 : 15;
    const turn = droop ? (side === "r" ? "rotate(26 41 10) translate(0 3) scale(1 .82)" : "rotate(-26 15 10) translate(0 3) scale(1 .82)")
      : perk ? (side === "r" ? "rotate(9 41 10)" : "rotate(-9 15 10)") : "";
    return '<g transform="' + turn + '"><g transform="' + flip + '"><path d="' + earOut + '" fill="' + ochre + '" stroke="' + ink + '" stroke-width="2.4" stroke-linejoin="round"/><path d="' + earIn + '" fill="' + bronze + '"/><path d="M10.5 -4 C10.5 -8 11 -10.5 11.8 -12.5" fill="none" stroke="' + honey + '" stroke-width="1.3" stroke-linecap="round" opacity=".7"/></g></g>';
  };
  let eyes = '<circle cx="18" cy="20" r="3" fill="' + ink + '"/><circle cx="38" cy="20" r="3" fill="' + ink + '"/>';
  if (pose === "sleeping") eyes = '<path d="M14.5 21h7M34.5 21h7" stroke="' + ink + '" stroke-width="2.2" stroke-linecap="round"/>';
  if (pose === "happy") eyes = '<path d="M13.8 22.2a4.2 4.2 0 0 1 8.4 0M33.8 22.2a4.2 4.2 0 0 1 8.4 0" fill="none" stroke="' + ink + '" stroke-width="2.6" stroke-linecap="round"/>';
  if (pose === "thinking") eyes = '<circle cx="19.5" cy="18.5" r="3" fill="' + ink + '"/><circle cx="39.5" cy="18.5" r="3.4" fill="' + ink + '"/>';
  const nose = '<ellipse cx="28" cy="32.2" rx="5" ry="3.3" fill="' + ink + '"/>';
  const smile = pose === "happy" ? '<path d="M22.5 38.5q5.5 5.5 11 0" fill="none" stroke="' + ink + '" stroke-width="2" stroke-linecap="round"/>' : "";
  const lupe = '<line x1="44.5" y1="26.5" x2="53" y2="34.5" stroke="' + ink + '" stroke-width="5.2" stroke-linecap="round"/><line x1="44.5" y1="26.5" x2="53" y2="34.5" stroke="' + brass + '" stroke-width="2.6" stroke-linecap="round"/><circle cx="38" cy="20" r="9.6" fill="#fffdf7" fill-opacity=".38" stroke="' + ink + '" stroke-width="5"/><circle cx="38" cy="20" r="9.6" fill="none" stroke="' + brass + '" stroke-width="2.6"/><path d="M32.6 17.2A6.2 6.2 0 0 1 36.2 13.9" fill="none" stroke="#fff" stroke-width="1.5" stroke-linecap="round" opacity=".9"/>';
  const brille = '<path d="M10.6 19 3.8 16.6M45.4 19l6.8-2.4M25.6 19.4Q28 16.9 30.4 19.4" fill="none" stroke="' + ink + '" stroke-width="2" stroke-linecap="round"/><circle cx="18" cy="20" r="7.8" fill="#fffdf7" fill-opacity=".3" stroke="' + ink + '" stroke-width="2.2"/><circle cx="38" cy="20" r="7.8" fill="#fffdf7" fill-opacity=".3" stroke="' + ink + '" stroke-width="2.2"/><path d="M13.2 17.4A5.6 5.6 0 0 1 16.6 14.9M33.2 17.4A5.6 5.6 0 0 1 36.6 14.9" fill="none" stroke="#fff" stroke-width="1.4" stroke-linecap="round" opacity=".85"/>';
  const gear = pose === "curious" || pose === "thinking" ? lupe : pose === "working" ? brille : "";
  const spark = pose === "waving" ? '<path d="M50 6l4-5M53 15l6-1.5M48 -2l1-6" fill="none" stroke="' + honey + '" stroke-width="2.4" stroke-linecap="round"/>' : "";
  const tilt = pose === "curious" || pose === "thinking" ? "rotate(-7 28 46)" : pose === "handup" || pose === "waving" ? "rotate(6 28 46)" : "";
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-3 -24 64 82" overflow="visible" aria-hidden="true" focusable="false"><g transform="' + tilt + '">' +
    ear("l") + ear("r") + '<circle cx="28" cy="28" r="26.75" fill="' + ochre + '" stroke="' + ink + '" stroke-width="2.5"/>' +
    '<path d="M10 17C13 8 21 5 29 7" fill="none" stroke="' + honey + '" stroke-width="3.4" stroke-linecap="round" opacity=".75"/>' +
    eyes + nose + smile + gear + '</g>' + spark + '</svg>';
}
const faces = Object.fromEntries(["header","curious","working","waving","happy"].map(k => [k, shepherdSvg(k)]));
// The same Soft Ambient mascot + motion CSS as desktop/pip.css, rescoped from .pip-dock to .dpip so this desk keeps sole ownership of .pip-dock
// (its own offer dock and the conflict guard). Pill, card and watch rules are dropped: this page has its own.
const cutBetween = (css, from, to) => { const a = css.indexOf(from), b = css.indexOf(to); assert(a >= 0 && b > a, "pip.css section moved: " + from); return css.slice(0, a) + css.slice(b); };
let pipCss = read("../desktop/pip.css");
pipCss = cutBetween(pipCss, "/* ---------- Pill ----------", "/* ---------- Keyframes ---------- */");
pipCss = cutBetween(pipCss, "/* ---------- Live Pip on every other surface", "@media (prefers-reduced-motion");
pipCss = pipCss.replace(/font-family:[^;]+;/, "").replaceAll(".pip-dock", ".dpip");
const shared = [
  "<define:FACES>", "<define:INVOICES>",
  "../browser/notice.js", "../browser/ghost-overlay.js", "../desktop/mock-backend.mjs",
  "../desktop/pill-state.mjs", "../desktop/keys.mjs", "../desktop/pip-ui.mjs", "../desktop/pip-live.mjs", "desk.js",
];
const bundle = await build({
  entryPoints: ["desk.js"], write: false, bundle: true, minify: true, legalComments: "none",
  target: "es2022", format: "iife", metafile: true, charset: "utf8",
  define: { INVOICES: JSON.stringify(cases), FACES: JSON.stringify(faces) },
});
assert.deepEqual(Object.keys(bundle.metafile.inputs).sort(), shared.sort(), "Review dependencies before bundling");
const js = bundle.outputFiles[0].text.trim();
const digest = createHash("sha256").update(js).digest("base64");
const css = (await transform(pipCss + read("desk.css"), {loader: "css", minify: true})).code;
const parts = {css, scene: read("scene.svg"), js, digest, favicon: encodeURIComponent(faces.header)};
const html = read("index.html").replace(/\{\{(\w+)\}\}/g, (_, key) => parts[key]);
assert.match(html, /<html\b[^>]*\bdata-pip-surface="demo-site"/, "Keep the ownership marker on the packaged document");
assert(!/localhost|127\.0\.0\.1|\bfetch\(|WebSocket|XMLHttpRequest|sendBeacon|mailto:|https?:\/\/(?!www\.w3\.org\/2000\/svg)|[\w.+-]+@[\w.-]+\.[a-z]+|LANGFUSE|OPENAI_API_KEY|sourceMappingURL/i.test(html));
mkdirSync("dist", {recursive: true});
assert(readdirSync("dist").every(f => f === "index.html"), "Unexpected output file in dist");
writeFileSync("dist/index.html", html);
console.log("Shared contracts and mock replay OK · dist/index.html ·", Buffer.byteLength(html), "bytes");
