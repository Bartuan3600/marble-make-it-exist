// Shared, platform-neutral packaging logic for the macOS build. build-replay.mjs uses it
// on a Mac; verify-replay.mjs runs it against a fake Electron.app tree on any OS (CI).
import { createHash } from "node:crypto";
import {
  closeSync, copyFileSync, cpSync, createReadStream, lstatSync, mkdirSync, openSync,
  readFileSync, readSync, readdirSync, renameSync, rmSync, writeFileSync,
} from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";
import { deskPath, modules } from "../desktop-shell/assets.mjs";

export const here = dirname(fileURLToPath(import.meta.url));
export const repo = resolve(here, "..");
export const shell = join(repo, "desktop-shell");
export const exeName = "Pip";
export const bundleId = "dev.pip.practice";
export const appRel = "Contents/Resources/app";

// Same extra files as desktop-shell/portable.mjs. verify-replay.mjs asserts that both
// builders ship exactly the same set, so the Windows and macOS lists cannot drift.
export const extraFiles = [
  "contracts/schemas.json", "desktop/contract-validate.mjs", "desktop/mock-backend.mjs",
  ...["main.cjs", "desk-preload.cjs", "overlay-preload.cjs", "assets.mjs",
    "service.mjs", "backend.mjs", "shell.html", "overlay.html"].map(name => "desktop-shell/" + name),
];

export function appFiles() {
  const files = [...modules, deskPath, ...extraFiles];
  if (new Set(files).size !== files.length) throw new Error("Duplicate entry in the app allowlist.");
  return files.sort();
}

// The file list that desktop-shell/portable.mjs ships, read from its source text.
// portable.mjs refuses to run off Windows, so it is parsed instead of imported.
export function portableFiles(source = readFileSync(join(shell, "portable.mjs"), "utf8")) {
  const match = source.match(/const files = (\[[\s\S]*?\n[ \t]*\]);/);
  if (!match) throw new Error("Could not find `const files = [...]` in desktop-shell/portable.mjs.");
  return Array.from(vm.runInNewContext(match[1], { modules: [...modules], deskPath })).sort();
}

// Same minimal package.json as portable.mjs. Key order is fixed, no timestamps.
export function appPackage(meta) {
  return JSON.stringify({
    name: meta.name, productName: meta.productName, version: meta.version, main: "desktop-shell/main.cjs",
  });
}

// Sorted list of every entry below dir: {rel, type} with type file | dir | link | other.
export function walk(dir) {
  const out = [];
  (function visit(rel) {
    const names = readdirSync(rel ? join(dir, rel) : dir).sort();
    for (const name of names) {
      const path = rel ? rel + "/" + name : name;
      const stat = lstatSync(join(dir, path));
      const type = stat.isSymbolicLink() ? "link" : stat.isDirectory() ? "dir" : stat.isFile() ? "file" : "other";
      out.push({ rel: path, type });
      if (type === "dir") visit(path);
    }
  })("");
  return out;
}

// Copy Electron.app, keep its framework symlinks as they are, drop the default app
// and rename the main executable (this is what makes app.isPackaged true).
export function copyRuntime(electronApp, bundle) {
  cpSync(electronApp, bundle, { recursive: true, verbatimSymlinks: true, errorOnExist: true, force: false });
  rmSync(join(bundle, "Contents/Resources/default_app.asar"), { force: true });
  renameSync(join(bundle, "Contents/MacOS/Electron"), join(bundle, "Contents/MacOS", exeName));
}

export function placeApp(bundle, meta, files = appFiles(), source = repo) {
  const app = join(bundle, appRel);
  for (const file of files) {
    const dst = join(app, file);
    mkdirSync(dirname(dst), { recursive: true });
    copyFileSync(join(source, file), dst);
  }
  writeFileSync(join(app, "package.json"), appPackage(meta));
  return checkApp(app, files);
}

// Only allowlisted regular files may sit in Resources/app, and all of them must.
export function checkApp(app, files = appFiles()) {
  const expected = new Set(["package.json", ...files]);
  const found = [];
  for (const item of walk(app)) {
    if (item.type === "dir") continue;
    if (item.type !== "file" || !expected.has(item.rel)) {
      throw new Error("Unexpected " + item.type + " in " + appRel + ": " + item.rel + ". Build in a clean folder.");
    }
    found.push(item.rel);
  }
  const missing = [...expected].filter(file => !found.includes(file));
  if (missing.length) throw new Error("Missing from " + appRel + ": " + missing.join(", "));
  return found.sort();
}

// Everything outside Resources/app must come unchanged in kind from Electron.app.
export function checkRuntime(electronApp, bundle) {
  const source = new Map(walk(electronApp).map(item => [item.rel, item.type]));
  const main = "Contents/MacOS/" + exeName;
  let hasMain = false;
  for (const item of walk(bundle)) {
    if (item.rel === appRel || item.rel.startsWith(appRel + "/")) continue;
    if (["Contents/MacOS/Electron", "Contents/Resources/default_app.asar"].includes(item.rel)) {
      throw new Error("Left over from Electron.app: " + item.rel);
    }
    if (item.rel === main) hasMain = item.type === "file";
    // codesign writes one seal per signed bundle; nothing else may appear.
    if (/(^|\/)_CodeSignature$/.test(item.rel) && item.type === "dir" ||
        /(^|\/)_CodeSignature\/CodeResources$/.test(item.rel) && item.type === "file") continue;
    const from = item.rel === main ? "Contents/MacOS/Electron" : item.rel;
    if (source.get(from) !== item.type) {
      throw new Error("Unexpected " + item.type + " in the runtime (not from Electron.app): " + item.rel);
    }
  }
  if (!hasMain) throw new Error("Missing executable " + main);
}

const badNames = [
  /^\.env/i, /\.pem$/i, /\.p12$/i, /\.pfx$/i, /^id_(rsa|dsa|ecdsa|ed25519)/i, /^\.git$/, /^\.gitignore$/,
  /^\.npmrc$/, /^\.netrc$/, /^node_modules$/, /\.py[cod]?$/i, /^__pycache__$/, /^\.venv$/, /^\.DS_Store$/,
  /^\.harness$/, /^\.claude$/, /^artifacts$/, /^test-/, /^pip-settings\.json$/, /^(Local State|Cookies|Login Data)$/,
];
const badText = [
  [/\bsk-(?:proj-|lf-|ant-)?[A-Za-z0-9_-]{20,}/, "secret-style key (sk-...)"],
  [/\bpk-lf-[A-Za-z0-9_-]{8,}/, "Langfuse public key"],
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----/, "private key"],
  [/\bgh[pousr]_[A-Za-z0-9]{30,}/, "GitHub token"],
  [/\bAKIA[0-9A-Z]{16}\b/, "AWS access key"],
  [/\bxox[abprs]-[A-Za-z0-9-]{10,}/, "Slack token"],
  [/\bAIza[0-9A-Za-z_-]{35}\b/, "Google API key"],
];

// Names are checked in the whole bundle, contents only in Resources/app (our files).
export function scanForbidden(bundle) {
  const problems = [];
  for (const item of walk(bundle)) {
    const name = item.rel.split("/").pop();
    if (badNames.some(re => re.test(name))) problems.push("Forbidden name: " + item.rel);
    if (item.type === "file" && item.rel.startsWith(appRel + "/")) {
      const text = readFileSync(join(bundle, item.rel), "utf8");
      for (const [re, label] of badText) if (re.test(text)) problems.push("Possible " + label + " in " + item.rel);
    }
  }
  return problems;
}

// CPU types in a Mach-O header (thin or fat), without external tools.
export function machoArchs(path) {
  const buf = Buffer.alloc(4096);
  const fd = openSync(path, "r");
  try { readSync(fd, buf, 0, buf.length, 0); } finally { closeSync(fd); }
  const name = cpu => ({ 0x0100000c: "arm64", 0x01000007: "x64" })[cpu >>> 0] || "cpu-0x" + (cpu >>> 0).toString(16);
  const fat = buf.readUInt32BE(0);
  if (fat === 0xcafebabe || fat === 0xcafebabf) {
    const step = fat === 0xcafebabf ? 32 : 20;
    return Array.from({ length: buf.readUInt32BE(4) }, (_, i) => name(buf.readUInt32BE(8 + i * step))).sort();
  }
  if (buf.readUInt32LE(0) === 0xfeedfacf) return [name(buf.readUInt32LE(4))];
  throw new Error("Not a 64-bit Mach-O executable: " + path);
}

export async function sha256File(path) {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(path)) hash.update(chunk);
  return hash.digest("hex");
}

export const names = arch => ({
  folder: "Pip-darwin-" + arch,
  zip: "Pip-macOS-" + arch + ".zip",
});
