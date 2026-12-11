import { parseArgs } from "node:util";
import { execFileSync } from "node:child_process";
import { join, resolve } from "node:path";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { here, root, sourceSHA, stage } from "./stage.mjs";

const { values } = parseArgs({ options: {
  "source-sha": { type: "string" }, arch: { type: "string", default: process.arch },
  zip: { type: "string" }, base: { type: "string" }, ui: { type: "boolean" },
} });
const { arch } = values;
if (!["x64", "arm64"].includes(arch)) throw Error("Choose --arch x64 or arm64.");
const source = sourceSHA(values["source-sha"]);
const folder = mkdtempSync(join(tmpdir(), "pip-offline-"));
const app = join(folder, "app");
const py = process.platform === "win32" ? "python" : "python3";
const python = execFileSync(py, ["-I", "-B", "-c", "import sys; print(sys.executable)"], { encoding: "utf8" }).trim();
const env = { PATH: process.env.PATH, MOCK_MODE: "true", PYTHONDONTWRITEBYTECODE: "1",
  PIP_VERIFY_ROOT: app, PIP_VERIFY_PYTHON: python, HOME: folder, TMPDIR: folder, TEMP: folder, TMP: folder };
for (const k of ["SystemRoot", "WINDIR", "ComSpec", "PATHEXT"]) if (process.env[k]) env[k] = process.env[k];
const run = (exe, args) => execFileSync(exe, args, { cwd: root, env, windowsHide: true, stdio: "inherit", timeout: 180000 });

try {
  const manifest = stage(app, source, values.base);
  const files = join(folder, "files.json");
  writeFileSync(files, JSON.stringify(manifest));
  console.log("Source", source, "·", Object.keys(manifest).length, "files · isolated offline tests");
  run(python, ["-I", "-B", join(here, "test_watch.py"), app]);
  run(process.execPath, ["--test", "--test-reporter=dot", "desktop-macos/test.mjs", "desktop/test_onboarding.mjs",
    "desktop/test_insights.mjs", "desktop/test_builder.mjs", "browser/test_notice.mjs"]);
  if (values.ui) {
    env.PIP_HEADLESS_SHELL = process.env.PIP_HEADLESS_SHELL || "";
    run(process.execPath, [join(here, "ui-test.mjs")]);
  }
  const archive = values.zip ? resolve(values.zip) : join(here, "dist", arch, "Pip-macOS.app.zip");
  if (values.zip || existsSync(archive)) run(python, ["-I", "-B", join(here, "bundle.py"), "--verify", archive, arch, files]);
  else console.log("No ZIP yet. Build with node desktop-macos/build.mjs and rerun to inspect it.");
  console.log("Offline checks passed. Native launch, Gatekeeper and real permissions require separate Mac QA.");
} finally {
  rmSync(folder, { recursive: true, force: true });
}
