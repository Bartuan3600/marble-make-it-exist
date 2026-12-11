// Keeps the offline fallback mocks in sync with the routine cards (backend/recall/routines/*.json).
//
// The mocks must not hardcode reply rules, and every consumer of desktop/ and browser/ (backend/api/server.py ASSETS,
// chrome-extension, demo-site, desktop-shell) ships a FIXED list of files, so the engine cannot be a new module.
// Instead this script copies the engine region of desktop/offline-rules.mjs plus the cards into both mocks:
//   desktop/mock-backend.mjs   and   browser/api-client.js
// between the "BEGIN/END GENERATED offline rules" markers (a namespace object, no new imports, no new files).
//   node desktop/gen-routines.mjs          rewrite both blocks
//   node desktop/gen-routines.mjs --check  exit 1 when a block is stale (the tests run this check too)
import { existsSync, readFileSync, realpathSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { GENERATED, ENGINE_FILE } from "./offline-rules.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "..");
export const TARGETS = [path.join(HERE, "mock-backend.mjs"), path.join(REPO, "browser", "api-client.js")];
export const BEGIN = "// ==== BEGIN GENERATED offline rules (node desktop/gen-routines.mjs; do not edit by hand) ====";
export const END = "// ==== END GENERATED offline rules ====";

/** The block that is pasted into the mocks: cards as data + the engine region with "export" removed. */
export function renderBlock() {
  const text = readFileSync(ENGINE_FILE, "utf8").replace(/\r\n/g, "\n");
  const a = text.indexOf("// @@engine-begin");
  const b = text.indexOf("// @@engine-end");
  if (a < 0 || b < 0) throw new Error("engine markers missing in offline-rules.mjs");
  const region = text.slice(a + "// @@engine-begin".length, b);
  const names = [...region.matchAll(/^export (?:const|function|class) (\w+)/gm)].map((m) => m[1]);
  const body = region.replace(/^export /gm, "").trim();
  return [
    BEGIN,
    "// Source: desktop/offline-rules.mjs + backend/recall/routines/*.json. The reply rules live in the cards, not here.",
    "const OfflineRules = (() => {",
    "const GENERATED = " + JSON.stringify(GENERATED) + ";",
    body,
    "return { " + names.join(", ") + " };",
    "})();",
    END,
  ].join("\n");
}

export function spliced(file, block = renderBlock()) {
  return spliceBlock(readFileSync(file, "utf8"), block, path.relative(REPO, file));
}

export function spliceBlock(src, block, name = "source") {
  const a = src.indexOf(BEGIN);
  const b = src.indexOf(END);
  if (a < 0 || b < a) throw new Error("GENERATED markers missing in " + name);
  const eol = src.startsWith("\r\n", a + BEGIN.length) ? "\r\n" : "\n";
  return src.slice(0, a) + block.replace(/\r?\n/g, eol) + src.slice(b + END.length);
}

// Node resolves directory junctions in import.meta.url but can leave them in argv[1].
if (process.argv[1] && existsSync(process.argv[1]) && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const block = renderBlock();
  let stale = 0;
  for (const file of TARGETS) {
    const next = spliced(file, block);
    if (process.argv.includes("--check")) {
      if (next !== readFileSync(file, "utf8")) { stale++; console.log("STALE: " + path.relative(REPO, file) + " (run node desktop/gen-routines.mjs)"); }
    } else writeFileSync(file, next);
  }
  console.log(process.argv.includes("--check") ? (stale ? stale + " stale" : "offline rules are up to date") : "wrote " + TARGETS.length + " files");
  process.exit(stale ? 1 : 0);
}
