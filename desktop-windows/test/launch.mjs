import assert from "node:assert/strict";
import { copyFileSync, existsSync, linkSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { spawnSync } from "node:child_process";
import { clearGenerated, root, sha256 } from "../bundle.mjs";

// Copy into a disposable Electron layout. Never launch either NSIS wrapper,
// the unmodified interactive app, a system browser or a pre-existing profile.
export function hiddenLaunch(source, { holdReady = false } = {}) {
  const parent = join(root, "artifacts");
  mkdirSync(parent, { recursive: true });
  const dir = mkdtempSync(join(parent, "check-"));
  try {
    const resources = join(dir, "resources");
    const app = join(resources, "app");
    const profile = join(dir, "profile");
    const payload = join(resources, "payload.asar");
    const original = join(source, "resources/app.asar");
    // The test only reads immutable runtime files. Link them on the same
    // volume so the temporary profile and bootstrap never touch the original.
    for (const entry of readdirSync(source, { recursive: true, withFileTypes: true })) {
      const path = join(entry.parentPath, entry.name);
      const target = join(dir, relative(source, path));
      if (entry.isDirectory()) mkdirSync(target, { recursive: true });
      else if (!["app.asar", "default_app.asar"].includes(entry.name)) {
        assert.ok(entry.isFile());
        linkSync(path, target);
      }
    }
    mkdirSync(app);
    mkdirSync(profile);
    copyFileSync(original, payload);
    assert.equal(sha256(readFileSync(original)), sha256(readFileSync(payload)));
    copyFileSync(join(root, "test/hidden.cjs"), join(app, "hidden.cjs"));
    writeFileSync(join(app, "package.json"), JSON.stringify({ name: "pip-hidden-fixture", main: "hidden.cjs" }));
    assert.ok(!existsSync(join(resources, "app.asar")) && !existsSync(join(resources, "default_app.asar")));
    const system = process.env.SystemRoot;
    const env = {
      SystemRoot: system, WINDIR: system, PATH: join(system, "System32"), TEMP: profile, TMP: profile,
      USERPROFILE: profile, LOCALAPPDATA: profile, APPDATA: profile, HOME: profile, ELECTRON_NO_ATTACH_CONSOLE: "1",
      PIP_FIXTURE_HOLD_READY: holdReady ? "1" : "0",
    };
    const proc = spawnSync(join(dir, "Pip.exe"), ["--user-data-dir=" + profile, "--no-error-dialogs", "--disable-gpu"],
      { env, windowsHide: true, cwd: dir, timeout: 130000, encoding: "utf8", maxBuffer: 1024 * 1024 });
    const output = join(profile, "smoke.json");
    const marker = join(profile, "check.txt");
    if (!existsSync(output)) throw new Error("No hidden result, " + (proc.error?.code || proc.status) + " at " +
      (existsSync(marker) ? readFileSync(marker, "utf8") : "pre-bootstrap") + " " + (proc.stderr || "").slice(-500));
    const result = JSON.parse(readFileSync(output, "utf8"));
    assert.equal(result.error, undefined, JSON.stringify(result));
    assert.equal(proc.status, 0);
    assert.equal(result.startedWorkers, 1);
    assert.equal(result.steps.length, 7);
    assert.equal(result.measurements.delayed, holdReady);
    assert.equal(result.measurements.cleanQuit, true);
    console.log("Hidden Electron · " + result.steps.join(" · "));
    console.log("Timing and layout", JSON.stringify(result.measurements));
    return result.measurements;
  } finally { clearGenerated(dir); }
}
