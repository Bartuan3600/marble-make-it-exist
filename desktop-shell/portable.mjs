import { createRequire } from "node:module";
import { copyFileSync, cpSync, mkdirSync, readFileSync, writeFileSync, readdirSync } from "node:fs";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assets, deskPath, modules } from "./assets.mjs";

if (process.platform !== "win32") throw new Error("Build the portable Windows folder on Windows.");
const root = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const exe = require("electron");
const out = resolve(root, "dist", "Pip-win32-" + process.arch);
const app = join(out, "resources/app");
const meta = JSON.parse(readFileSync(join(root, "package.json")));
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
console.log(join(out, "Pip.exe"));
