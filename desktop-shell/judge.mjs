// Local packaging only. Tests and their automation dependencies stay outside the archive.
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { createReadStream, mkdirSync, mkdtempSync, rmSync, readdirSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

if (process.platform !== "win32") throw new Error("Use a Windows host");
const cwd = dirname(fileURLToPath(import.meta.url));
const dir = "Pip-win32-" + process.arch;
const dist = resolve(cwd, "dist");
const folder = join(dist, dir);
const zip = join(dist, "Pip-Practice-Windows-" + process.arch + ".zip");
const tar = join(process.env.SystemRoot, "System32", "tar.exe");
const runtime = dirname(createRequire(import.meta.url)("electron"));
const allowed = new Set(readdirSync(runtime, {recursive:true}));
for (const file of readdirSync(folder, {recursive:true, withFileTypes:true})) {
  if (file.isDirectory()) continue;
  const rel = join(file.parentPath, file.name).slice(folder.length + 1);
  if (!file.isFile() || !(rel === "Pip.exe" || rel.startsWith("resources\\app\\") || allowed.has(rel))) {
    throw new Error("Unexpected file in runtime: " + rel);
  }
}
execFileSync(tar, ["-a", "-cf", zip, "-C", dist, dir], {windowsHide:true});
const hash = createHash("sha256");
for await (const chunk of createReadStream(zip)) hash.update(chunk);
console.log("ZIP", zip, "\nSHA256", hash.digest("hex"));
const artifacts = join(cwd, "artifacts");
mkdirSync(artifacts, {recursive:true});
const extracted = mkdtempSync(join(artifacts, "Judge extraction "));
try {
  execFileSync(tar, ["-xf", zip, "-C", extracted], {windowsHide:true});
  execFileSync(process.execPath, ["--test", "--test-name-pattern=one mock receipt", "test/app.test.mjs"], {
    cwd, stdio:"inherit", windowsHide:true, env:{ ...process.env, PIP_TEST_EXTRACTED:join(extracted, dir) },
  });
} finally {
  rmSync(extracted, {recursive:true, force:true, maxRetries:5, retryDelay:200});
}
