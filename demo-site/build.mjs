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

// Parse the sprite literals as data. Do not execute or ship the spike's scripts.
const source = read("../spikes/pip/agent/pip-sprites.js");
const palette = JSON.parse(source.match(/PIP_PALETTE = (\{.*?\});/)[1]);
const sprites = JSON.parse(source.match(/PIP_SPRITES = (\{[\s\S]*?\});/)[1]);
function picture(name) {
  const paths = {};
  sprites[name].forEach((row, y) => [...row].forEach((c,x) => {
    if (c === ".") return;
    assert.match(palette[c], /^#[a-f0-9]{6}$/i);
    paths[c] = (paths[c] || "") + "M" + x + " " + y + "h1v1h-1z";
  }));
  return '<svg xmlns="http://www.w3.org/2000/svg" shape-rendering="crispEdges" viewBox="0 0 18 18">' +
    Object.entries(paths).map(([key,d]) => '<path fill="' + palette[key] + '" d="' + d + '"/>').join("") + '</svg>';
}
const faces = Object.fromEntries(["header","curious","working","waving","happy"].map(k => [k, picture(k)]));
const shared = [
  "<define:FACES>", "<define:INVOICES>",
  "../browser/notice.js", "../browser/ghost-overlay.js", "../desktop/mock-backend.mjs",
  "../desktop/pill-state.mjs", "../desktop/keys.mjs", "desk.js",
];
const bundle = await build({
  entryPoints: ["desk.js"], write: false, bundle: true, minify: true, legalComments: "none",
  target: "es2022", format: "iife", metafile: true, charset: "utf8",
  define: { INVOICES: JSON.stringify(cases), FACES: JSON.stringify(faces) },
});
assert.deepEqual(Object.keys(bundle.metafile.inputs).sort(), shared.sort(), "Review dependencies before bundling");
const js = bundle.outputFiles[0].text.trim();
const digest = createHash("sha256").update(js).digest("base64");
const css = (await transform(read("desk.css"), {loader: "css", minify: true})).code;
const parts = {css, scene: read("scene.svg"), js, digest, favicon: encodeURIComponent(faces.header)};
const html = read("index.html").replace(/\{\{(\w+)\}\}/g, (_, key) => parts[key]);
assert.match(html, /<html\b[^>]*\bdata-pip-surface="demo-site"/, "Keep the ownership marker on the packaged document");
assert(!/localhost|127\.0\.0\.1|\bfetch\(|WebSocket|XMLHttpRequest|sendBeacon|mailto:|https?:\/\/(?!www\.w3\.org\/2000\/svg)|[\w.+-]+@[\w.-]+\.[a-z]+|LANGFUSE|OPENAI_API_KEY|sourceMappingURL/i.test(html));
mkdirSync("dist", {recursive: true});
assert(readdirSync("dist").every(f => f === "index.html"), "Unexpected output file in dist");
writeFileSync("dist/index.html", html);
console.log("Shared contracts and mock replay OK · dist/index.html ·", Buffer.byteLength(html), "bytes");
