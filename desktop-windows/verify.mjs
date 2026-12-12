// Source verification is dependency-free. The full Windows check never runs
// either NSIS wrapper and never attaches to the user's desktop.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createRequire } from "node:module";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, normalize, relative } from "node:path";
import { application, artifacts, clearGenerated, electronVersion, recall, report, root, sha256 } from "./bundle.mjs";
import { hiddenLaunch } from "./test/launch.mjs";

const require = createRequire(import.meta.url);
const windows = process.platform === "win32" && process.arch === "x64";
const full = windows && !process.argv.includes("--source");
const options = { cwd: root, windowsHide: true, timeout: 90000, stdio: "inherit" };
const dist = join(root, "dist");
const zip = join(root, "node_modules/7zip-bin/win/x64/7za.exe");
const pythonArchive = join(root, "build/python-3.14.11-embed-amd64.zip");
const fileHash = file => sha256(readFileSync(file));
const run = (exe, args) => execFileSync(exe, args, options);
run(process.execPath, ["--test", "test/windows.test.mjs"]);
run(windows ? "python" : "python3", ["-I", "-S", "-B", "-X", "utf8", "-m", "unittest",
  "discover", "-s", "test", "-p", "test_watch_windows.py"]);
if (windows) {
  const framework = join(process.env.SystemRoot, "Microsoft.NET/Framework64/v4.0.30319");
  const target = join(root, "build/ReaderTest.exe");
  mkdirSync(join(root, "build"), { recursive: true });
  run(join(framework, "csc.exe"), [
    "/nologo", "/main:ReaderTest", "/target:exe", "/platform:x64", "/out:" + target,
    ...["UIAutomationClient", "UIAutomationTypes", "WindowsBase"].map(name => "/reference:" + join(framework, "WPF", name + ".dll")),
    join(root, "native/Reader.cs"), join(root, "test/ReaderTest.cs"),
  ]);
  run(target, []);
}
if (!full) {
  console.log("Source checks only. The Windows executables and hidden launch were not verified.");
  process.exit(0);
}

function tree(base) {
  const result = {};
  for (const item of readdirSync(base, { recursive: true, withFileTypes: true })) {
    if (item.isDirectory()) continue;
    assert.ok(item.isFile() && !item.isSymbolicLink());
    const path = join(item.parentPath, item.name);
    result[relative(base, path).replaceAll("\\", "/")] = fileHash(path);
  }
  return result;
}

function checkUnsigned(bytes) {
  assert.equal(bytes.toString("ascii", 0, 2), "MZ");
  const pe = bytes.readUInt32LE(60);
  assert.equal(bytes.readUInt32LE(pe), 0x4550);
  const optional = pe + 24;
  const magic = bytes.readUInt16LE(optional);
  assert.ok([0x10b, 0x20b].includes(magic));
  const directories = optional + (magic === 0x10b ? 96 : 112);
  assert.equal(bytes.readBigUInt64LE(directories + 4 * 8), 0n, "Expected an unsigned local PE");
}

// electron-builder's extractAppPackage.nsh stores the complete app-64.7z
// without recompression in each NSIS executable. The 7z start header carries
// its exact length. Use 7za to validate CRCs and extract, never NSIS /S.
function unpack(file, out) {
  const bytes = readFileSync(join(dist, file));
  checkUnsigned(bytes);
  const offset = bytes.indexOf(Buffer.from("377abcaf271c", "hex"));
  assert.ok(offset > 0, "Missing embedded 7z package in " + file);
  const length = 32 + Number(bytes.readBigUInt64LE(offset + 12) + bytes.readBigUInt64LE(offset + 20));
  assert.ok(length > 50000000 && offset + length <= bytes.length);
  const archive = bytes.subarray(offset, offset + length);
  const zipPath = out + ".7z";
  writeFileSync(zipPath, archive);
  execFileSync(zip, ["x", "-y", "-o" + out, zipPath], { ...options, stdio: "pipe", timeout: 180000 });
  return sha256(archive);
}

function verifySources(dir, scratch) {
  // Compare untouched runtime files to the pinned inputs, independently
  // of win-unpacked. The Electron main PE was renamed and resource-edited.
  const runtime = tree(join(root, "node_modules/electron/dist"));
  const target = tree(dir);
  for (const name of Object.keys(target)) if (name.startsWith("resources/")) delete target[name];
  runtime["LICENSE.electron.txt"] = runtime.LICENSE;
  delete runtime.LICENSE;
  delete runtime["resources/default_app.asar"];
  delete runtime["electron.exe"];
  delete target["Pip.exe"];
  assert.deepEqual(target, runtime, "Unexpected Electron runtime files");
  checkUnsigned(readFileSync(join(dir, "Pip.exe")));
  const asar = require("@electron/asar");
  const path = join(dir, "resources/app.asar");
  const packed = asar.listPackage(path).map(name => name.slice(1))
    .filter(name => !asar.statFile(path, name).files).map(name => name.replaceAll("\\", "/"));
  const app = application();
  assert.deepEqual(packed.sort(), [...app.keys()].sort(), "Unexpected app files");
  for (const [file, text] of app) {
    const actual = asar.extractFile(path, normalize(file)).toString("utf8");
    if (file === "package.json") assert.deepEqual(JSON.parse(actual), JSON.parse(text));
    else assert.equal(sha256(actual), sha256(text), "Stale application file " + file);
  }
  const embedded = join(dir, "resources/recall");
  checkUnsigned(readFileSync(join(embedded, "Pip.UIA.exe")));
  const packaged = tree(embedded);
  const staged = tree(join(root, "build/recall"));
  assert.deepEqual(packaged, staged, "Missing or unexpected sidecar files");
  const code = recall();
  for (const [file, text] of code) assert.equal(packaged[file], sha256(text), "Stale Recall file " + file);
  for (const file of Object.keys(packaged)) {
    assert.ok(code.has(file) || file === "Pip.UIA.exe" || /^runtime\/[^/]+$/.test(file), file);
  }
  const python = join(scratch, "python");
  assert.equal(fileHash(pythonArchive), "52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964");
  execFileSync(zip, ["x", "-y", "-o" + python, pythonArchive], { ...options, stdio: "pipe" });
  const pythonFiles = tree(python);
  pythonFiles["python314._pth"] = sha256("python314.zip\n.\n..\n");
  assert.deepEqual(tree(join(embedded, "runtime")), pythonFiles, "Unexpected embedded Python files");
  for (const name of ["python.exe", "python314.dll", "python314.zip", "_sqlite3.pyd", "_ctypes.pyd", "LICENSE.txt"]) {
    assert.ok(packaged["runtime/" + name], "Missing " + name);
  }
  assert.ok(packaged["Pip.UIA.exe"]);
  assert.deepEqual(readdirSync(join(dir, "resources")).sort(), ["app.asar", "recall"]);
  assert.equal(readFileSync(join(dir, "version"), "utf8").trim().replace(/^v/, ""), electronVersion);
  // Run the same fakes against the extracted Python code and mock PipApp.
  const env = { SystemRoot: process.env.SystemRoot, PATH: join(process.env.SystemRoot, "System32"),
    TEMP: dir, TMP: dir, MOCK_MODE: "true" };
  execFileSync(join(embedded, "runtime/python.exe"), ["-I", "-S", "-B", "-X", "utf8",
    join(root, "test/test_watch_windows.py"), "--bundled"],
    { ...options, cwd: embedded, env });
  console.log(app.size + " app files, " + code.size + " Recall inputs, " + Object.keys(packaged).length + " sidecar files checked.");
  return Object.fromEntries(packed.map(file => [file, sha256(asar.extractFile(path, normalize(file)))]));
}

const parent = join(root, "artifacts");
mkdirSync(parent, { recursive: true });
const dir = mkdtempSync(join(parent, "check-"));
try {
  assert.ok(artifacts.every(name => existsSync(join(dist, name))), "Build both targets first with npm run build");
  const expected = tree(join(dist, "win-unpacked"));
  const packages = {};
  for (const [index, file] of artifacts.entries()) {
    const extracted = join(dir, String(index));
    const hash = unpack(file, extracted);
    const files = tree(extracted);
    assert.deepEqual(files, expected, "Payload differs from win-unpacked: " + file);
    console.log(file, Object.keys(files).length, "files match the packaged Electron folder");
    packages[file] = { archiveSha256: hash, files: Object.keys(files).length };
  }
  // Both independently extracted payloads are byte-for-byte identical.
  const asarFiles = verifySources(join(dir, "0"), dir);
  const launches = {
    installerPayload: hiddenLaunch(join(dir, "0")),
    portablePayload: hiddenLaunch(join(dir, "1"), { holdReady: true }),
  };
  const result = report();
  const inputs = {};
  for (const file of ["package.json", "package-lock.json", "build.mjs", "bundle.mjs", "native/Reader.cs", "after-pack.cjs",
    "../desktop-shell/electron-builder.win.json"]) inputs[file] = fileHash(join(root, file));
  const dirty = execFileSync("git", ["status", "--porcelain", "--untracked-files=normal"],
    { cwd: root, encoding: "utf8" }).trim() !== "";
  const provenance = { ...result, base: execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim(),
    source: dirty ? "Working tree with local changes" : "Clean checkout", node: process.version, electron: electronVersion,
    builder: require("electron-builder/package.json").version, architecture: process.arch, inputs,
    pythonArchiveSha256: fileHash(pythonArchive), packages, payload: expected, asarFiles, launches };
  writeFileSync(join(dist, "windows-provenance.json"), JSON.stringify(provenance, null, 2) + "\n");
  console.log("Verified unsigned payloads. Installation, visible tray, real Watch and clean-machine qualification remain untested.");
} finally { clearGenerated(dir); }
