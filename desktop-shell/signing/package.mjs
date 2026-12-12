import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  copyFileSync, createReadStream, existsSync, mkdirSync, mkdtempSync, readdirSync, renameSync, rmSync, writeFileSync,
} from "node:fs";
import { join, relative } from "node:path";

export function sourceCommit(root) {
  function git(...args) {
    try {
      return execFileSync("git", args, {
        cwd: root, encoding: "utf8", windowsHide: true, stdio: ["ignore", "pipe", "pipe"],
      }).trim();
    } catch {
      throw new Error("Cannot identify the source commit. Signing requires Git and a checkout with a committed HEAD.");
    }
  }
  if (git("status", "--porcelain", "--untracked-files=normal")) {
    throw new Error("Signing requires a clean source checkout so the recorded commit identifies the build.");
  }
  return git("rev-parse", "--verify", "HEAD");
}

async function sha256(file) {
  const hash = createHash("sha256");
  for await (const chunk of createReadStream(file)) hash.update(chunk);
  return hash.digest("hex");
}

async function inventory(dir) {
  const files = new Map();
  for (const entry of readdirSync(dir, { recursive: true, withFileTypes: true })) {
    if (entry.isDirectory()) continue;
    if (!entry.isFile()) throw new Error("Unexpected link or special file in portable package.");
    const file = join(entry.parentPath, entry.name);
    files.set(relative(dir, file), await sha256(file));
  }
  return files;
}

function tar(...args) {
  execFileSync(join(process.env.SystemRoot, "System32", "tar.exe"), args, {
    windowsHide: true, stdio: "pipe",
  });
}

// The signed lane never reuses or overwrites the unsigned folder or judge ZIP.
export async function buildSigned({ dist, arch, commit, runtime, assemble, signer }) {
  const folder = "Pip-win32-" + arch;
  const name = "Pip-Practice-Windows-" + arch;
  const destination = join(dist, name + "-" + commit.slice(0, 12));
  if (existsSync(destination)) throw new Error("Build output already exists. Use a fresh build directory.");
  if (!existsSync(runtime.zip) || !runtime.sha256) {
    throw new Error("Missing pinned Electron ZIP or checksum. See SIGNING.md for " + runtime.zip);
  }
  const work = mkdtempSync(join(dist, ".pip-"));
  const mkdir = name => {
    const dir = join(work, name);
    mkdirSync(dir);
    return dir;
  };
  try {
    // Hash and unpack the same private snapshot, even if the input is replaced.
    const snapshot = join(work, "electron.zip");
    copyFileSync(runtime.zip, snapshot);
    if (await sha256(snapshot) !== runtime.sha256) throw new Error("Electron ZIP SHA-256 mismatch before signing.");
    const electron = mkdir("runtime");
    tar("-xf", snapshot, "-C", electron);
    const original = join(electron, "electron.exe");
    const originalSha256 = await sha256(original);
    const out = join(work, folder);
    assemble(original, out);
    const exe = join(out, "Pip.exe");
    const expected = await inventory(out);
    if (expected.get("Pip.exe") !== originalSha256) {
      throw new Error("Modified Pip.exe input before signing.");
    }
    await signer.sign(exe);
    const exeSha256 = await sha256(exe);
    if (exeSha256 === expected.get("Pip.exe")) throw new Error("Signing left Pip.exe unchanged.");
    expected.set("Pip.exe", exeSha256);

    const result = mkdir("result");
    const archive = name + ".zip";
    const zip = join(result, archive);
    tar("-a", "-cf", zip, "-C", work, folder);
    const archiveSha256 = await sha256(zip);
    const extracted = mkdir("extracted");
    tar("-xf", zip, "-C", extracted);
    await signer.verify(join(extracted, folder, "Pip.exe"));
    const actual = await inventory(extracted);
    if (actual.size !== expected.size) throw new Error("Unexpected files or missing files in extracted ZIP.");
    for (const [file, digest] of expected) {
      if (actual.get(join(folder, file)) !== digest) throw new Error("Modified file in extracted ZIP: " + file);
    }
    if (await sha256(zip) !== archiveSha256) throw new Error("Final archive SHA-256 changed during verification.");
    const record = { archive, archiveSha256, sourceCommit: commit, architecture: arch, exeSha256 };
    writeFileSync(join(result, archive + ".json"), JSON.stringify(record, null, 2) + "\n");
    renameSync(result, destination);
    return { destination, record };
  } finally {
    rmSync(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
  }
}
