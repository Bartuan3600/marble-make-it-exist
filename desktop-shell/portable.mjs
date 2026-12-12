import { createRequire } from "node:module";
import { copyFileSync, cpSync, mkdirSync, readFileSync, writeFileSync, readdirSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assets, deskPath, modules } from "./assets.mjs";
import { windowsSigner } from "./signing/authenticode.mjs";
import { buildSigned, sourceCommit } from "./signing/package.mjs";

const root = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const meta = JSON.parse(readFileSync(join(root, "package.json")));

export function assemble(exe, out) {
  const app = join(out, "resources/app");
  assets("Offline replay"); // Verify the exact synthetic source before bundling.
  cpSync(dirname(exe), out, {
    recursive: true,
    filter: path => ![basename(exe), "default_app.asar"].includes(basename(path)),
  });
  copyFileSync(exe, join(out, "Pip.exe"));

  // Explicit allowlist. Neither the repository root nor development dependencies,
  // test profiles, secrets, Python or private Git history belong in this bundle.
  const files = [
    ...modules, deskPath, "contracts/schemas.json", "desktop/contract-validate.mjs", "desktop/mock-backend.mjs",
    ...["main.cjs", "desk-preload.cjs", "overlay-preload.cjs", "assets.mjs",
      "service.mjs", "backend.mjs", "shell.html", "overlay.html"].map(name => "desktop-shell/" + name),
  ];
  for (const file of files) {
    const dst = join(app, file);
    mkdirSync(dirname(dst), { recursive: true });
    copyFileSync(resolve(root, "..", file), dst);
  }
  writeFileSync(join(app, "package.json"), JSON.stringify({
    name: meta.name, productName: meta.productName, version: meta.version, main: "desktop-shell/main.cjs",
  }));
  const expected = new Set(["package.json", ...files]);
  for (const item of readdirSync(app, {recursive:true, withFileTypes:true})) {
    const path = join(item.parentPath, item.name).slice(app.length + 1).replaceAll("\\", "/");
    if (!item.isDirectory() && (!expected.has(path) || !item.isFile())) {
      throw new Error("Unexpected file in old output. Build in a clean folder: " + path);
    }
  }
}

async function main(args) {
  if (process.platform !== "win32") throw new Error("Build the portable Windows folder on Windows.");
  const dist = resolve(root, "dist");
  const arch = process.arch;
  if (!args.length) {
    const out = join(dist, "Pip-win32-" + arch);
    assemble(require("electron"), out);
    console.log("Unsigned Pip build (offline replay):", join(out, "Pip.exe"));
    return;
  }
  if (args.length !== 1 || args[0] !== "--sign") throw new Error("Usage: node portable.mjs [--sign]");

  const signer = windowsSigner(process.env);
  const commit = sourceCommit(root);
  // Start from the exact pinned runtime, never a mutable development install.
  const filename = `electron-v${meta.devDependencies.electron}-win32-${arch}.zip`;
  const runtime = { zip: join(dist, filename), sha256: require("electron/checksums.json")[filename] };
  const { destination, record } = await buildSigned({ dist, arch, commit, runtime, assemble, signer });
  console.log("Extracted Pip.exe passed Authenticode verification. ZIP and external app resources are unsigned.");
  console.log(destination, record);
}

// Node versions before import.meta.main can report different casing for the drive.
const direct = process.argv[1] && (process.platform === "win32"
  ? resolve(process.argv[1]).toLowerCase() === fileURLToPath(import.meta.url).toLowerCase()
  : resolve(process.argv[1]) === fileURLToPath(import.meta.url));
if (import.meta.main ?? direct) {
  await main(process.argv.slice(2));
}
