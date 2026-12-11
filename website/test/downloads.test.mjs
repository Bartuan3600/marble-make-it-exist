import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { DOWNLOADS, isAllowedHref, REPO, DEMO_URL } from "../downloads.mjs";

const STANDALONE_ZIP = "dist/pip.zip";
const chromeSource = (name) => readFileSync(new URL("../../chrome-extension/" + name, import.meta.url), "utf8");

// --- Tiny static readers for the Chrome packaging sources (no build, no binaries) ---

// Split source into top-level statement strings (";" or newline outside brackets/strings).
function statements(src, { hashComments }) {
  const out = [];
  let cur = "", depth = 0, quote = null;
  for (let i = 0; i < src.length; i++) {
    const c = src[i];
    if (quote) {
      cur += c;
      if (c === "\\") { cur += src[++i] ?? ""; continue; }
      if (c === quote) quote = null;
      continue;
    }
    if (c === '"' || c === "'" || c === "\`") { quote = c; cur += c; continue; }
    if ((hashComments && c === "#") || (!hashComments && c === "/" && src[i + 1] === "/")) {
      while (i < src.length && src[i] !== "\n") i++;
      if (depth === 0) { out.push(cur); cur = ""; } else cur += " ";
      continue;
    }
    if ("([{".includes(c)) depth++;
    if (")]}".includes(c)) depth--;
    if (depth === 0 && (c === ";" || c === "\n")) { out.push(cur); cur = ""; continue; }
    cur += c;
  }
  out.push(cur);
  return out.map((s) => s.trim()).filter(Boolean);
}

// Evaluate simple JS expressions (literals, identifiers, member lookups, ===, !==, ||, ?:).
// Returns undefined when the expression is not statically known.
function evalJs(expr, env) {
  const tokens = [];
  const re = /\s*(?:("(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\`(?:[^\`\\$]|\\.)*\`)|(\d+)|([A-Za-z_$][\w$]*)|(===|!==|=>|\|\||[?:.,()[\]{}+\-]))/y;
  let pos = 0;
  expr = expr.trim();
  while (pos < expr.length) {
    re.lastIndex = pos;
    const m = re.exec(expr);
    if (!m) return undefined;
    pos = re.lastIndex;
    if (m[1] !== undefined) tokens.push({ t: "str", v: m[1].slice(1, -1) });
    else if (m[2] !== undefined) tokens.push({ t: "num", v: Number(m[2]) });
    else if (m[3] !== undefined) tokens.push({ t: "id", v: m[3] });
    else tokens.push({ t: m[4] });
  }
  let i = 0;
  const peek = (t) => tokens[i]?.t === t;
  const isLiteral = (v) => v === null || ["string", "number", "boolean"].includes(typeof v);
  function primary() {
    const tok = tokens[i++];
    if (!tok) return undefined;
    if (tok.t === "str" || tok.t === "num") return tok.v;
    if (tok.t === "(") { const v = ternary(); if (!peek(")")) return undefined; i++; return v; }
    if (tok.t === "{") {
      const obj = {};
      while (!peek("}") && i < tokens.length) {
        const key = tokens[i++];
        if (!key || !["str", "id", "num"].includes(key.t) || !peek(":")) return undefined;
        i++;
        obj[String(key.v)] = ternary();
        if (peek(",")) i++;
      }
      if (!peek("}")) return undefined;
      i++;
      return obj;
    }
    if (tok.t === "id") {
      if (tok.v === "true") return true;
      if (tok.v === "false") return false;
      if (tok.v === "undefined") return undefined;
      return env[tok.v];
    }
    return undefined;
  }
  function postfix() {
    let v = primary();
    for (;;) {
      if (peek(".")) {
        const name = tokens[i + 1];
        if (name?.t !== "id") return undefined;
        i += 2;
        v = v && typeof v === "object" ? v[name.v] : undefined;
      } else if (peek("[")) {
        i++;
        const key = ternary();
        if (!peek("]")) return undefined;
        i++;
        v = v && typeof v === "object" && isLiteral(key) ? v[key] : undefined;
      } else if (peek("(")) {
        // Function call: skip arguments; result unknown.
        let depth = 0;
        do { if (peek("(")) depth++; if (peek(")")) depth--; i++; } while (depth > 0 && i < tokens.length);
        v = undefined;
      } else return v;
    }
  }
  function equality() {
    let v = postfix();
    while (peek("===") || peek("!==")) {
      const op = tokens[i++].t;
      const r = postfix();
      v = !isLiteral(v) || !isLiteral(r) ? undefined : op === "===" ? v === r : v !== r;
    }
    return v;
  }
  function or() {
    let v = equality();
    while (peek("||")) { i++; const r = equality(); v = v === undefined ? r : v || r; }
    return v;
  }
  function ternary() {
    const c = or();
    if (!peek("?")) return c;
    i++;
    const a = ternary();
    if (!peek(":")) return undefined;
    i++;
    const b = ternary();
    return typeof c === "boolean" ? (c ? a : b) : undefined;
  }
  const result = ternary();
  return i === tokens.length ? result : undefined;
}

// Values of top-level JS consts when build.mjs runs with the given CLI arguments.
function jsEnv(buildSrc, argv) {
  const env = { process: { argv: ["node", "build.mjs", ...argv], env: {} } };
  for (const st of statements(buildSrc, { hashComments: false })) {
    const m = /^(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*([\s\S]+)$/.exec(st);
    if (m) env[m[1]] = evalJs(m[2], env);
  }
  return env;
}

// Arguments build.mjs passes to package.py (after the script name), or null if it never calls it.
function packagerArgs(buildSrc, env) {
  const call = /\[\s*(?:[^[\]]*?"-B"\s*,\s*)?["']package\.py["']\s*,?([\s\S]*?)\]/.exec(buildSrc.replace(/\/\/[^\n]*/g, ""));
  if (!call) return null;
  const items = [];
  let cur = "", depth = 0, quote = null;
  for (const c of call[1]) {
    if (quote) { cur += c; if (c === quote) quote = null; continue; }
    if (c === '"' || c === "'" || c === "\`") { quote = c; cur += c; continue; }
    if ("([{".includes(c)) depth++;
    if (")]}".includes(c)) depth--;
    if (c === "," && depth === 0) { items.push(cur); cur = ""; continue; }
    cur += c;
  }
  items.push(cur);
  return items.map((s) => s.trim()).filter((s) => s && !s.startsWith("...")).map((s) => evalJs(s, env));
}

// ZIP archives the default (argument-free) Chrome build writes, derived from source only.
function defaultChromeArchives(packagePy, buildSrc) {
  const env = jsEnv(buildSrc, []);
  const args = packagerArgs(buildSrc, env) ?? [];
  const archives = new Set();
  for (const st of statements(packagePy, { hashComments: true })) {
    const m = /^with\s+zipfile\.ZipFile\(\s*([\s\S]+?)\s*,/.exec(st);
    if (!m) continue;
    const target = m[1];
    const lit = /^(["'])(.*)\1$/.exec(target);
    if (lit) { archives.add(lit[2]); continue; }
    const arg = /^sys\.argv\[(\d+)\]$/.exec(target);
    if (arg) {
      const value = args[Number(arg[1]) - 1];
      if (typeof value === "string" && value !== "-") archives.add(value);
      else if (value === undefined) archives.add("<unknown>");
      continue;
    }
    archives.add("<unknown>");
  }
  return [...archives];
}

function assertDefaultStandalone(packagePy, buildSrc, label) {
  assert.deepEqual(defaultChromeArchives(packagePy, buildSrc), [STANDALONE_ZIP],
    label + ": the default Chrome build must produce the standalone " + STANDALONE_ZIP);
}

test("Windows x64 (#35), Chrome kit (#37) and macOS (#38) with honest statuses", () => {
  assert.deepEqual(DOWNLOADS.map((d) => [d.id, d.issue]), [["windows", 35], ["chrome", 37], ["macos", 38]]);
  const win = DOWNLOADS[0];
  assert.match(win.label, /Unsigned Windows preview/);
  assert.equal(win.artifact, "Pip-Practice-Windows-x64.zip");
  assert.match(DOWNLOADS[2].label, /#38/);
});

test("no fabricated checksums or direct binary links", () => {
  const src = readFileSync(new URL("../downloads.mjs", import.meta.url), "utf8") + readFileSync(new URL("../index.html", import.meta.url), "utf8");
  assert.equal(/\b[a-f0-9]{64}\b/i.test(src), false, "no SHA-256 until an approved artifact is published");
  for (const d of DOWNLOADS) {
    assert.equal(d.checksum, null);
    for (const l of d.links) {
      assert.ok(isAllowedHref(l.href), l.href);
      assert.equal(/\.(zip|exe|dmg|crx)$/i.test(l.href), false, "no direct binary link: " + l.href);
    }
  }
});

test("artifact names and build commands exist in the repo", () => {
  const judge = readFileSync(new URL("../../desktop-shell/judge.mjs", import.meta.url), "utf8");
  assert.match(judge, /"Pip-Practice-Windows-" \+ process\.arch \+ "\.zip"/);
  assert.ok(JSON.parse(readFileSync(new URL("../../desktop-shell/package.json", import.meta.url), "utf8")).scripts.judge);
  assertDefaultStandalone(chromeSource("package.py"), chromeSource("build.mjs"), "chrome-extension");
  assert.ok(existsSync(new URL("../../chrome-extension/demo.py", import.meta.url)));
  assert.ok(REPO.endsWith("/marble-make-it-exist"));
  assert.equal(DEMO_URL, "https://pip-desk.pages.dev/");
});

// Packaging layouts: the original one (package.py names dist/pip.zip) and the #34 follow-up
// (build.mjs selects the archive and passes it to package.py).
const LEGACY_PACKAGE = 'root = Path("dist/unpacked")\nfor size in (16, 32):\n    pass\nwith zipfile.ZipFile("dist/pip.zip", "w") as archive:  # standalone\n    pass\n';
const LEGACY_BUILD = 'execFileSync(process.env.PIP_PYTHON || "python", ["-B", "package.py", ...names], { stdio: "inherit" });\nconsole.log("archive dist/pip.zip");\n';
const SELECTED_PACKAGE = 'root = Path(sys.argv[1])\nif sys.argv[2] == "-":\n    sys.exit(0)\nwith zipfile.ZipFile(sys.argv[2], "w") as archive:\n    pass\n';
const SELECTED_BUILD = [
  'const mode = process.argv[2] || "standalone";',
  'const transport = { standalone: "off", "--paired": "native", "--loopback-test": "loopback" }[mode];',
  'const test = transport === "loopback";',
  'const out = test ? resolve(process.argv[3]) : transport === "native" ? "dist/paired" : "dist/unpacked";',
  'const zip = test ? "-" : transport === "native" ? "dist/pip-paired.zip" : "dist/pip.zip";',
  'execFileSync(process.env.PIP_PYTHON || "python", ["-B", "package.py", out, zip, ...names], { stdio: "inherit" });',
  'console.log("archive " + zip);',
  ""
].join("\n");

test("default standalone Chrome archive is dist/pip.zip in both packaging layouts (#72)", () => {
  assertDefaultStandalone(LEGACY_PACKAGE, LEGACY_BUILD, "original layout");
  assertDefaultStandalone(SELECTED_PACKAGE, SELECTED_BUILD, "#34 follow-up layout");
  // The opt-in paired build may add dist/pip-paired.zip, but never replaces the default.
  assert.deepEqual(defaultChromeArchives(SELECTED_PACKAGE, SELECTED_BUILD.replace('"dist/pip-paired.zip"', '"dist/other.zip"')), [STANDALONE_ZIP]);
});

test("a Chrome build that produces only the paired ZIP fails the check (#72)", () => {
  const pairedOnly = [
    [LEGACY_PACKAGE.replace(STANDALONE_ZIP, "dist/pip-paired.zip"), LEGACY_BUILD, "original layout"],
    [SELECTED_PACKAGE, SELECTED_BUILD.replace('transport === "native" ? "dist/pip-paired.zip" : "dist/pip.zip"', '"dist/pip-paired.zip"'), "#34 layout, always paired"],
    [SELECTED_PACKAGE, SELECTED_BUILD.replace('transport === "native" ? "dist/pip-paired.zip" : "dist/pip.zip"', 'transport === "native" ? "dist/pip.zip" : "dist/pip-paired.zip"'), "#34 layout, swapped default"],
    [SELECTED_PACKAGE, SELECTED_BUILD.replace('process.argv[2] || "standalone"', 'process.argv[2] || "--paired"'), "#34 layout, paired by default"],
    [SELECTED_PACKAGE, SELECTED_BUILD.replace(': "dist/pip.zip";', ': "dist/pip-standalone.zip";'), "#34 layout, renamed default"],
    [LEGACY_PACKAGE.replace('"' + STANDALONE_ZIP + '"', '"dist/pip-paired.zip"  # dist/pip.zip'), LEGACY_BUILD, "original layout, pip.zip only in a comment"]
  ];
  for (const [pkg, build, label] of pairedOnly) {
    assert.throws(() => assertDefaultStandalone(pkg, build, label), /standalone dist\/pip\.zip/, label);
  }
});
