// Build an offline Pip.app and a ZIP for macOS. Mirrors desktop-shell/portable.mjs:
// Electron runtime + the same explicit allowlist in Contents/Resources/app.
// Usage (on a Mac): node desktop-macos/build.mjs
import { execFileSync } from "node:child_process";
import { existsSync, lutimesSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join, resolve } from "node:path";
import { assets } from "../desktop-shell/assets.mjs";
import {
  appRel, bundleId, checkApp, checkRuntime, copyRuntime, exeName, here, machoArchs, names, placeApp,
  repo, scanForbidden, sha256File, shell, walk,
} from "./bundle.mjs";

if (process.platform !== "darwin") throw new Error("Build the macOS app on a Mac. On other systems run node desktop-macos/verify.mjs.");
if (!existsSync(join(shell, "node_modules", "electron"))) {
  console.error("Missing desktop-shell dev dependencies. Run once:\n  cd desktop-shell && npm ci --prefer-offline");
  process.exit(1);
}
const run = (cmd, args) => execFileSync(cmd, args, { encoding: "utf8" }).trim();
// Resolves the pinned Electron (package-lock). Downloads it on first use if not cached.
const exe = createRequire(join(shell, "package.json"))("electron");
const electronApp = resolve(dirname(exe), "../..");
if (!electronApp.endsWith("Electron.app")) throw new Error("Unexpected Electron path: " + exe);
const meta = JSON.parse(readFileSync(join(shell, "package.json"), "utf8"));
assets("Offline replay"); // Verify the exact synthetic practice source before bundling.

const arch = process.arch;
const { folder, zip: zipName } = names(arch);
const dist = join(here, "dist");
const out = join(dist, folder);
const bundle = join(out, "Pip.app");
const zip = join(dist, zipName);
rmSync(out, { recursive: true, force: true });
rmSync(zip, { force: true });
rmSync(zip + ".sha256", { force: true });
mkdirSync(out, { recursive: true });

copyRuntime(electronApp, bundle);
// Explicit allowlist. No repo root, dev dependencies, tests, profiles, secrets, Python or Git history.
placeApp(bundle, meta);

const plist = join(bundle, "Contents/Info.plist");
const set = (key, value) => run("plutil", ["-replace", key, "-string", value, plist]);
set("CFBundleName", "Pip");
set("CFBundleDisplayName", "Pip");
set("CFBundleExecutable", exeName);
set("CFBundleIdentifier", bundleId);
set("CFBundleShortVersionString", meta.version);
set("CFBundleVersion", meta.version);
set("LSApplicationCategoryType", "public.app-category.productivity");
// The integrity entry describes Electron's default_app.asar, which is removed.
run("plutil", ["-remove", "ElectronAsarIntegrity", plist]);
run("plutil", ["-convert", "xml1", plist]);
run("plutil", ["-lint", plist]);
// The icon stays Electron's electron.icns: the repo has no app icon asset.

const archs = machoArchs(join(bundle, "Contents/MacOS", exeName));
if (!archs.includes(arch)) throw new Error("Executable is " + archs + ", expected " + arch);
checkRuntime(electronApp, bundle);

// An edited arm64 bundle must be re-signed to launch. Ad-hoc only: not notarized.
run("xattr", ["-cr", bundle]);
run("codesign", ["--force", "--deep", "--sign", "-", bundle]);
execFileSync("codesign", ["--verify", "--deep", "--strict", bundle], { stdio: "inherit" });
checkRuntime(electronApp, bundle);
checkApp(join(bundle, appRel));
const problems = scanForbidden(bundle);
if (problems.length) throw new Error("Forbidden content in bundle:\n" + problems.join("\n"));

// Fixed timestamps so the ZIP does not record the build time (content hashes are unaffected).
const epoch = Number(process.env.SOURCE_DATE_EPOCH) || Date.UTC(2026, 11, 12) / 1000;
for (const item of walk(bundle).reverse()) lutimesSync(join(bundle, item.rel), epoch, epoch);
lutimesSync(bundle, epoch, epoch);

// ditto keeps symlinks, permissions and the code signature (embedded + _CodeSignature) intact.
// No resource forks or extended attributes: the only ones present are the build Mac's
// com.apple.provenance tags, which --sequesterRsrc would add as ~900 __MACOSX entries.
execFileSync("ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", "--noacl", "--keepParent", bundle, zip]);
const sha = await sha256File(zip);
writeFileSync(zip + ".sha256", sha + "  " + zipName + "\n");

let commit = "unknown";
try { commit = run("git", ["-C", repo, "rev-parse", "HEAD"]); } catch { /* not a git checkout */ }
console.log("Source commit", commit);
console.log("App   ", bundle, "(" + archs.join(",") + ", ad-hoc signed, not notarized)");
console.log("ZIP   ", zip);
console.log("SHA256", sha);
