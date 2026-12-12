import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  appendFileSync, copyFileSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync,
  readdirSync, rmSync, writeFileSync,
} from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assemble } from "../portable.mjs";
import { windowsSigner } from "../signing/authenticode.mjs";
import { buildSigned } from "../signing/package.mjs";

// No real SDK, PowerShell, Electron, certificates or network. Even the success
// case uses text in place of a PE file and a reserved .invalid hostname.
const env = {
  SystemRoot: "C:\\Windows",
  PIP_SIGNTOOL: "C:\\Fake SDK\\signtool.exe",
  PIP_SIGN_THUMBPRINT: "ab".repeat(20),
  PIP_SIGN_PUBLISHER: "CN=Synthetic Pip, O=Test",
  PIP_SIGN_TIMESTAMP_URL: "https://timestamp.invalid/test",
};
const valid = {
  status: "Valid", type: "Authenticode", publisher: env.PIP_SIGN_PUBLISHER,
  thumbprint: env.PIP_SIGN_THUMBPRINT.toUpperCase(), timestampTrusted: true,
};
const exe = "C:\\Synthetic [work]\\Pip.exe";
const root = dirname(dirname(fileURLToPath(import.meta.url)));
const windows = { skip: process.platform !== "win32" && "Requires Windows tar.exe" };
const digest = file => createHash("sha256").update(readFileSync(file)).digest("hex");

test("no identity, malformed identity, missing publisher, SDK or approved timestamp configuration", () => {
  for (const [key, value] of [
    ["PIP_SIGN_THUMBPRINT", undefined], ["PIP_SIGN_THUMBPRINT", "1234"],
    ["PIP_SIGN_PUBLISHER", " "], ["PIP_SIGNTOOL", "signtool.exe"],
    ["PIP_SIGN_TIMESTAMP_URL", undefined], ["PIP_SIGN_TIMESTAMP_URL", "http://tsa.invalid"],
    ["PIP_SIGN_TIMESTAMP_URL", "https://user:example@tsa.invalid"],
    ["PIP_SIGN_TIMESTAMP_URL", "https://tsa.invalid/?example"],
  ]) {
    assert.throws(() => windowsSigner({ ...env, [key]: value }, assert.fail), new RegExp(key));
  }
});

test("only the chosen identity, SHA-256 digests and timestamp URL are passed to the stub", () => {
  const calls = [];
  const signer = windowsSigner({ ...env, UNRELATED: "omit" }, (cmd, args, options) => {
    calls.push({ cmd, args, options });
    return { status: 0, stdout: JSON.stringify(valid) };
  });
  signer.sign(exe);
  signer.verify(exe);
  assert.equal(calls.length, 3);
  assert.equal(calls[0].cmd, env.PIP_SIGNTOOL);
  assert.deepEqual(calls[0].args, ["sign", "/q", "/s", "My", "/sha1", env.PIP_SIGN_THUMBPRINT,
    "/fd", "SHA256", "/tr", env.PIP_SIGN_TIMESTAMP_URL, "/td", "SHA256", exe]);
  assert.deepEqual(calls[1].args, ["verify", "/q", "/pa", "/all", "/tw", exe]);
  assert.equal(calls[2].options.env.PIP_VERIFY_FILE, exe);
  assert.ok(calls[2].args.includes("-NonInteractive") && calls[2].args.includes("-NoProfile"));
  assert.ok(!calls[2].args.at(-1).includes(exe));
  for (const { options } of calls) {
    assert.equal(options.env.UNRELATED, undefined);
    assert.equal(options.windowsHide, true);
    assert.equal(options.stdio[0], "ignore");
  }
});

test("missing SDK, unavailable identity, timestamp warnings and verification errors fail without tool logs", () => {
  for (const [method, result, error] of [
    ["sign", { error: { code: "ENOENT" } }, /Missing Windows signing tool/],
    ["sign", { status: 1 }, /identity/],
    ["sign", { status: 2 }, /timestamp/],
    ["sign", { error: { code: "ETIMEDOUT" }, status: null }, /Signing/],
    ["verify", { status: 1 }, /trust/],
    ["verify", { status: 2 }, /timestamp/],
  ]) {
    const signer = windowsSigner(env, () => ({ ...result, stderr: "private diagnostic" }));
    assert.throws(() => signer[method](exe), e => error.test(e.message) && !e.message.includes("private diagnostic"));
  }
});

for (const [name, change, reason] of [
  ["wrong publisher with matching prefix", { publisher: valid.publisher + " Labs" }, /publisher/],
  ["wrong certificate for the same publisher", { thumbprint: "00".repeat(20) }, /certificate/],
  ["untrusted signer", { status: "NotTrusted" }, /trusted/],
  ["modified executable", { status: "HashMismatch" }, /intact/],
  ["unsigned executable", { status: "NotSigned" }, /embedded/],
  ["catalog signature", { type: "Catalog" }, /embedded/],
  ["missing timestamp", { timestampTrusted: undefined }, /timestamp/],
  ["untrusted timestamp", { timestampTrusted: false }, /timestamp/],
  ["malformed inspection output", null, /inspection/],
]) {
  test("reject " + name, () => {
    const signer = windowsSigner(env, () => ({
      status: 0, stdout: change ? JSON.stringify({ ...valid, ...change }) : "not json",
    }));
    assert.throws(() => signer.verify(exe), reason);
  });
}

function fixture(t) {
  const artifacts = join(root, "artifacts");
  mkdirSync(artifacts, { recursive: true });
  const temp = mkdtempSync(join(artifacts, "pip stub "));
  t.after(() => rmSync(temp, { recursive: true, force: true, maxRetries: 5 }));
  const input = join(temp, "runtime");
  mkdirSync(join(input, "resources"), { recursive: true });
  writeFileSync(join(input, "electron.exe"), "text only");
  writeFileSync(join(input, "resources", "default_app.asar"), "exclude");
  writeFileSync(join(input, "icudtl.dat"), "synthetic resource");
  return { temp, input };
}

test("default CLI stays unsigned and offline even with signing variables set", windows, t => {
  const { temp, input } = fixture(t);
  // Use only the bundled synthetic app files and a local fake electron module.
  const copy = join(temp, "copy");
  assemble(join(input, "electron.exe"), copy);
  const cwd = join(copy, "resources/app/desktop-shell");
  for (const file of ["package.json", "portable.mjs"]) copyFileSync(join(root, file), join(cwd, file));
  cpSync(join(root, "signing"), join(cwd, "signing"), { recursive: true });
  mkdirSync(join(cwd, "node_modules/electron"), { recursive: true });
  writeFileSync(join(cwd, "node_modules/electron/index.js"),
    "module.exports = " + JSON.stringify(join(input, "electron.exe")));
  const cli = (...args) => spawnSync(process.execPath, ["portable.mjs", ...args], {
    cwd, env: { ...env, SystemRoot: process.env.SystemRoot, PIP_SIGN_THUMBPRINT: "" },
    encoding: "utf8", windowsHide: true,
  });
  const result = cli();
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /Unsigned Pip build/);
  const folder = "Pip-win32-" + process.arch;
  assert.deepEqual(readdirSync(join(cwd, "dist")), [folder]);
  assert.equal(readFileSync(join(cwd, "dist", folder, "Pip.exe"), "utf8"), "text only");
  for (const [flag, error] of [["--sign", /PIP_SIGN_THUMBPRINT/], ["--sing", /Usage/]]) {
    const failure = cli(flag);
    assert.equal(failure.status, 1);
    assert.match(failure.stderr, error);
  }
});

function packageFixture(t) {
  const { temp, input } = fixture(t);
  const tar = join(process.env.SystemRoot, "System32/tar.exe");
  const dist = join(temp, "dist");
  mkdirSync(dist);
  const zip = join(temp, "input.zip");
  execFileSync(tar, ["-a", "-cf", zip, "-C", input, "electron.exe", "resources", "icudtl.dat"], { windowsHide: true });
  const signer = {
    sign(file) {
      assert.ok(existsSync(join(dirname(file), "resources/app/package.json")));
      appendFileSync(file, " + stub");
    },
    verify(file) {
      assert.ok(file.endsWith(join("extracted", "Pip-win32-x64", "Pip.exe")));
      assert.equal(readFileSync(file, "utf8"), "text only + stub");
    },
  };
  return { dist, arch: "x64", commit: "a1".repeat(20), runtime: { zip, sha256: digest(zip) }, assemble, signer };
}

test("real ZIP round trip verifies the extracted stub and records the whole archive separately", windows, async t => {
  const options = packageFixture(t);
  const { destination, record } = await buildSigned(options);
  const zip = join(destination, record.archive);
  assert.deepEqual(JSON.parse(readFileSync(zip + ".json", "utf8")), record);
  assert.equal(record.sourceCommit, options.commit);
  assert.equal(record.architecture, "x64");
  assert.equal(record.archiveSha256, digest(zip));
  assert.equal(record.exeSha256, createHash("sha256").update("text only + stub").digest("hex"));
  assert.equal(readFileSync(zip).subarray(0, 2).toString(), "PK");
  const files = execFileSync(join(process.env.SystemRoot, "System32/tar.exe"), ["-tf", zip],
    { windowsHide: true, encoding: "utf8" });
  assert.match(files, /resources\/app\/desktop-shell\/main.cjs/);
  assert.doesNotMatch(files, /default_app|electron\.exe|node_modules|signing|\.zip|\.env|\.pfx|\.git/);
  await assert.rejects(buildSigned(options), /already exists/);
  appendFileSync(zip, "change outside the EXE");
  assert.notEqual(digest(zip), record.archiveSha256);
});

for (const [name, change, error] of [
  ["missing runtime ZIP", o => { o.runtime.zip += ".missing"; }, /Missing pinned Electron/],
  ["corrupt runtime ZIP", o => appendFileSync(o.runtime.zip, "changed"), /Electron ZIP SHA-256/],
  ["modified input", o => {
    o.assemble = (file, out) => { assemble(file, out); appendFileSync(join(out, "Pip.exe"), "changed"); };
  }, /Modified Pip.exe input/],
  ["signing failure", o => { o.signer.sign = () => { throw new Error("stub failure"); }; }, /stub failure/],
  ["no-op signer", o => { o.signer.sign = () => {}; }, /unchanged/],
  ["failed extracted verification", o => {
    o.signer.verify = () => { throw new Error("unexpected publisher"); };
  }, /unexpected publisher/],
  ["modified extracted executable", o => { o.signer.verify = file => appendFileSync(file, "changed"); }, /Modified file/],
  ["modified app resource", o => {
    o.signer.verify = file => appendFileSync(join(dirname(file), "resources/app/package.json"), "changed");
  }, /Modified file/],
  ["extra file", o => {
    o.signer.sign = file => { appendFileSync(file, " + stub"); writeFileSync(join(dirname(file), "extra"), "stub"); };
  }, /Unexpected files/],
  ["archive changed during verification", o => {
    o.signer.verify = file => appendFileSync(resolve(dirname(file), "../../result/Pip-Practice-Windows-x64.zip"), "changed");
  }, /Final archive SHA-256/],
]) {
  test(name + " leaves no package or staging files", windows, async t => {
    const options = packageFixture(t);
    change(options);
    await assert.rejects(buildSigned(options), error);
    assert.deepEqual(readdirSync(options.dist), []);
  });
}
