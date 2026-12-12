import { parseArgs } from "node:util";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { here, root, sourceSHA, stage } from "./stage.mjs";

const { values } = parseArgs({ options: {
  arch: { type: "string", default: process.arch },
  "source-sha": { type: "string" }, base: { type: "string" },
  offline: { type: "boolean" }, dmg: { type: "boolean" },
} });
const { arch } = values;
if (!["x64", "arm64"].includes(arch)) throw Error("Choose --arch x64 or arm64.");
if (values.dmg && (process.platform !== "darwin" || process.arch !== arch))
  throw Error("DMG creation and validation require native macOS of the selected architecture.");
const source = sourceSHA(values["source-sha"]);
if (existsSync(join(root, ".git")) &&
    execFileSync("git", ["status", "--porcelain", "--untracked-files=normal"],
      { cwd: root, encoding: "utf8", windowsHide: true }).trim()) {
  throw Error("Build from a clean checkout so the source SHA identifies this package.");
}
const py = process.platform === "win32" ? "python" : "python3";
const run = (name, args) => execFileSync(py, ["-I", "-B", join(here, name), ...args],
  { stdio: "inherit", windowsHide: true });
mkdirSync(join(here, "build"), { recursive: true });
const folder = mkdtempSync(join(here, "build", "stage-"));
try {
  const files = stage(join(folder, "app"), source, values.base);
  writeFileSync(join(folder, "files.json"), JSON.stringify(files));
  run("bundle.py", [folder, arch, process.execPath, ...(values.offline ? ["--offline"] : [])]);
  if (values.dmg) run("native.py", ["--arch", arch, "--source-sha", source, "--dmg"]);
} finally {
  rmSync(folder, { recursive: true, force: true });
}
