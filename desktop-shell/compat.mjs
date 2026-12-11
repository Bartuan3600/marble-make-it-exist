import { execFileSync, spawnSync } from "node:child_process";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assets, deskPath } from "./assets.mjs";

const cwd = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const git = (...args) => execFileSync("git", args, { cwd, encoding: "utf8", windowsHide: true }).trim();
const repo = git("remote", "get-url", "origin");
if (!/^(?:https:\/\/github\.com\/|git@github\.com:)Bartuan3600\/marble-make-it-exist(?:\.git)?$/i.test(repo)) {
  throw new Error("Unexpected origin. No fetch attempted.");
}
git("fetch", "--no-tags", "origin", "refs/heads/main:refs/remotes/origin/main");
const revision = git("rev-parse", "origin/main");
console.log("Comparing the working files to origin/main", revision);
const changed = git("diff", "--name-status", revision, "--",
  "app", "browser", "desktop", "backend", "contracts", deskPath, "docs/marble-reference/upstream/data");
if (changed) {
  console.error("Review these integration changes before marking this version compatible:\n" + changed);
  console.error("No checkout or local file was changed.");
  process.exit(1);
}
assets("Local API");
const env = { ...process.env, MOCK_MODE:"true", PYTHONDONTWRITEBYTECODE:"1" };
for (const name of Object.keys(env)) if (/^(LANGFUSE_|OPENAI_|PIP_DB_PATH)/i.test(name)) delete env[name];
const result = spawnSync(process.execPath, ["--test", "--test-concurrency=1",
  "browser/test_notice.mjs", "desktop/test_pill.mjs", "desktop-shell/test/service.test.mjs", "desktop-shell/test/app.test.mjs"],
  { cwd, env, windowsHide: true, stdio: "inherit" });
process.exitCode = result.status ?? 1;
