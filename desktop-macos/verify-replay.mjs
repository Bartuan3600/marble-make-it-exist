// Verify for issue #38: node desktop-macos/verify-replay.mjs
// Everywhere (also Linux CI, no Electron download, no network): checks the builder's
// allowlist logic against a temporary fake Electron.app. On a Mac with a built bundle
// in desktop-macos/dist it also checks the real Pip.app and ZIP.
import { execFileSync } from "node:child_process";
import {
  existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, readlinkSync, rmSync, symlinkSync, writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import {
  appFiles, appPackage, appRel, bundleId, checkApp, checkRuntime, copyRuntime, exeName, extraFiles, here,
  machoArchs, names, placeApp, portableFiles, scanForbidden, sha256File, shell,
} from "./bundle.mjs";

const failures = [];
let passed = 0;
async function check(name, fn) {
  try {
    await fn();
    passed++;
    console.log("ok   " + name);
  } catch (error) {
    failures.push(name);
    console.log("FAIL " + name + "\n     " + String(error.message).split("\n").join("\n     "));
  }
}
function assert(ok, message) { if (!ok) throw new Error(message); }
function throws(fn, pattern, message) {
  try { fn(); } catch (error) {
    assert(pattern.test(error.message), message + " (wrong error: " + error.message + ")");
    return;
  }
  throw new Error(message + " (no error)");
}
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const meta = JSON.parse(readFileSync(join(shell, "package.json"), "utf8"));

// ---- 1. Logic checks (all platforms) -----------------------------------------------
await check("macOS and Windows builders ship the same allowlist", () => {
  const mac = appFiles();
  const win = portableFiles();
  const onlyMac = mac.filter(f => !win.includes(f));
  const onlyWin = win.filter(f => !mac.includes(f));
  assert(!onlyMac.length && !onlyWin.length,
    "Lists differ. Only macOS: " + (onlyMac.join(", ") || "-") + ". Only Windows: " + (onlyWin.join(", ") || "-"));
  assert(extraFiles.every(f => f.startsWith("desktop") || f.startsWith("contracts/")), "Unexpected extra file root");
  assert(!mac.some(f => /\.py$|worker|chrome-receiver|launch\.cjs|test\//.test(f)), "Dev-only file in allowlist");
});

await check("Mach-O header reader (thin arm64, thin x64, fat)", () => {
  const dir = mkdtempSync(join(tmpdir(), "pip-macho-"));
  try {
    const thin = cpu => { const b = Buffer.alloc(64); b.writeUInt32LE(0xfeedfacf, 0); b.writeUInt32LE(cpu, 4); return b; };
    const fat = Buffer.alloc(64);
    fat.writeUInt32BE(0xcafebabe, 0); fat.writeUInt32BE(2, 4);
    fat.writeUInt32BE(0x01000007, 8); fat.writeUInt32BE(0x0100000c, 28);
    writeFileSync(join(dir, "a"), thin(0x0100000c));
    writeFileSync(join(dir, "x"), thin(0x01000007));
    writeFileSync(join(dir, "f"), fat);
    writeFileSync(join(dir, "t"), "#!/bin/sh\n");
    assert(same(machoArchs(join(dir, "a")), ["arm64"]), "thin arm64");
    assert(same(machoArchs(join(dir, "x")), ["x64"]), "thin x64");
    assert(same(machoArchs(join(dir, "f")), ["arm64", "x64"]), "fat");
    throws(() => machoArchs(join(dir, "t")), /Not a 64-bit Mach-O/, "script must be rejected");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

await check("builder on a fake Electron.app: layout, allowlist, guards", () => {
  const dir = mkdtempSync(join(tmpdir(), "pip-fake-"));
  try {
    // Minimal stand-in for node_modules/electron/dist/Electron.app (no download).
    const electronApp = join(dir, "Electron.app");
    const put = (rel, data) => { mkdirSync(dirname(join(electronApp, rel)), { recursive: true }); writeFileSync(join(electronApp, rel), data); };
    const header = Buffer.alloc(64); header.writeUInt32LE(0xfeedfacf, 0); header.writeUInt32LE(0x0100000c, 4);
    put("Contents/MacOS/Electron", header);
    put("Contents/Info.plist", "<plist/>");
    put("Contents/Resources/default_app.asar", "default");
    put("Contents/Resources/electron.icns", "icon");
    const fw = "Contents/Frameworks/Electron Framework.framework";
    put(fw + "/Versions/A/Electron Framework", header);
    // Standard Windows accounts can create junctions but cannot always make
    // relative framework symlinks. Check the real link layout on POSIX.
    const windows = process.platform === "win32";
    if (windows) {
      put(fw + "/Electron Framework", header);
    } else {
      symlinkSync("A", join(electronApp, fw, "Versions/Current"));
      symlinkSync("Versions/Current/Electron Framework", join(electronApp, fw, "Electron Framework"));
    }

    const bundle = join(dir, "out/Pip.app");
    mkdirSync(dirname(bundle));
    copyRuntime(electronApp, bundle);
    const placed = placeApp(bundle, meta);
    assert(same(placed, ["package.json", ...appFiles()].sort()), "Resources/app holds exactly package.json + allowlist");
    assert(readFileSync(join(bundle, appRel, "package.json"), "utf8") === appPackage(meta), "package.json content");
    assert(JSON.parse(appPackage(meta)).main === "desktop-shell/main.cjs", "package.json main");
    assert(!existsSync(join(bundle, "Contents/Resources/default_app.asar")), "default_app.asar removed");
    assert(!existsSync(join(bundle, "Contents/MacOS/Electron")), "Electron executable renamed");
    assert(same(machoArchs(join(bundle, "Contents/MacOS", exeName)), ["arm64"]), "executable kept");
    if (windows) {
      assert(readFileSync(join(bundle, fw, "Electron Framework")).equals(header), "framework bytes kept");
    } else {
      assert(readlinkSync(join(bundle, fw, "Versions/Current")) === "A", "framework symlink kept verbatim");
    }
    checkRuntime(electronApp, bundle);
    const clean = scanForbidden(bundle);
    assert(!clean.length, "Real allowlisted sources flagged:\n" + clean.join("\n"));

    // Guards must fire.
    const app = join(bundle, appRel);
    writeFileSync(join(app, "desktop-shell/worker.py"), "print(1)\n");
    throws(() => checkApp(app), /Unexpected file .*worker\.py/, "extra file in app must fail");
    assert(scanForbidden(bundle).some(p => /Forbidden name: .*worker\.py/.test(p)), "python file must be flagged");
    rmSync(join(app, "desktop-shell/worker.py"));
    if (windows) symlinkSync(electronApp, join(app, "repo"), "junction");
    else symlinkSync("../../../../..", join(app, "repo"));
    throws(() => checkApp(app), /Unexpected link/, "symlink in app must fail");
    rmSync(join(app, "repo"));
    rmSync(join(app, "desktop-shell/main.cjs"));
    throws(() => checkApp(app), /Missing .*main\.cjs/, "missing file must fail");
    writeFileSync(join(app, "desktop-shell/main.cjs"), "");
    writeFileSync(join(app, ".env"), "FAKE_ONLY=1\n");
    mkdirSync(join(app, "node_modules"));
    writeFileSync(join(app, "desktop-shell/shell.html"), "<p>" + "sk-" + "x".repeat(32) + "</p>");
    const found = scanForbidden(bundle);
    for (const re of [/Forbidden name: .*\.env$/, /Forbidden name: .*node_modules$/, /secret-style key .*shell\.html/]) {
      assert(found.some(p => re.test(p)), "scan missed " + re + "\n" + found.join("\n"));
    }
    writeFileSync(join(bundle, "Contents/Resources/notes.txt"), "x");
    throws(() => checkRuntime(electronApp, bundle), /Unexpected file .*notes\.txt/, "extra runtime file must fail");
    rmSync(join(bundle, "Contents/Resources/notes.txt"));
    writeFileSync(join(bundle, "Contents/Resources/default_app.asar"), "x");
    throws(() => checkRuntime(electronApp, bundle), /Left over .*default_app\.asar/, "default app must fail");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

// ---- 2. Real bundle checks (macOS with a build in desktop-macos/dist) ---------------
const dist = join(here, "dist");
const builds = process.platform === "darwin" && existsSync(dist)
  ? readdirSync(dist).filter(name => /^Pip-darwin-(arm64|x64)$/.test(name)) : [];
if (!builds.length) {
  console.log("skip bundle checks: " + (process.platform === "darwin"
    ? "no build in desktop-macos/dist (run node desktop-macos/build-replay.mjs)" : "not macOS"));
}
for (const folder of builds) {
  const arch = folder.split("-").pop();
  const bundle = join(dist, folder, "Pip.app");
  const plist = join(bundle, "Contents/Info.plist");
  const run = (cmd, args) => execFileSync(cmd, args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();

  await check(folder + ": bundle layout", () => {
    for (const rel of ["Contents/Info.plist", "Contents/MacOS/" + exeName, "Contents/Resources/app/package.json",
      "Contents/Frameworks/Electron Framework.framework", "Contents/_CodeSignature/CodeResources"]) {
      assert(existsSync(join(bundle, rel)), "Missing " + rel);
    }
    assert(same(readdirSync(join(bundle, "Contents/MacOS")), [exeName]), "Contents/MacOS must hold only " + exeName);
    assert(!existsSync(join(bundle, "Contents/Resources/default_app.asar")), "default_app.asar still present");
  });

  await check(folder + ": Info.plist values", () => {
    const get = key => run("plutil", ["-extract", key, "raw", "-o", "-", plist]);
    const want = {
      CFBundleName: "Pip", CFBundleDisplayName: "Pip", CFBundleExecutable: exeName, CFBundleIdentifier: bundleId,
      CFBundleShortVersionString: meta.version, CFBundleVersion: meta.version, CFBundlePackageType: "APPL",
    };
    for (const [key, value] of Object.entries(want)) {
      const got = get(key);
      assert(got === value, key + " is " + JSON.stringify(got) + ", expected " + JSON.stringify(value));
    }
    let integrity = true;
    try { get("ElectronAsarIntegrity"); } catch { integrity = false; }
    assert(!integrity, "ElectronAsarIntegrity still refers to the removed default_app.asar");
  });

  await check(folder + ": executable architecture is " + arch, () => {
    const archs = machoArchs(join(bundle, "Contents/MacOS", exeName));
    assert(archs.includes(arch), "Executable is " + archs.join(",") + ", folder says " + arch);
  });

  await check(folder + ": only allowlisted files in Resources/app", () => {
    checkApp(join(bundle, appRel));
    assert(readFileSync(join(bundle, appRel, "package.json"), "utf8") === appPackage(meta), "package.json differs");
  });

  await check(folder + ": runtime files all come from Electron.app", () => {
    let electronApp;
    try { electronApp = resolve(dirname(createRequire(join(shell, "package.json"))("electron")), "../.."); } catch { /* none */ }
    if (!electronApp || !existsSync(electronApp)) {
      console.log("     (no desktop-shell/node_modules Electron to compare with; checked name scan only)");
      return;
    }
    checkRuntime(electronApp, bundle);
  });

  await check(folder + ": no secrets, keys, Git, dev dependencies, profiles or Python", () => {
    const problems = scanForbidden(bundle);
    assert(!problems.length, problems.join("\n"));
  });

  await check(folder + ": code signature verifies (ad-hoc)", () => {
    try { run("codesign", ["--verify", "--deep", "--strict", bundle]); } catch (error) {
      throw new Error("codesign --verify failed: " + String(error.stderr || error.message).trim());
    }
  });

  await check(folder + ": ZIP exists, checksum matches, only Pip.app inside", async () => {
    const { zip: zipName } = names(arch);
    const zip = join(dist, zipName);
    assert(existsSync(zip), "Missing " + zip);
    assert(existsSync(zip + ".sha256"), "Missing " + zip + ".sha256");
    const recorded = readFileSync(zip + ".sha256", "utf8").trim();
    const sha = await sha256File(zip);
    assert(recorded === sha + "  " + zipName, "Checksum file says " + JSON.stringify(recorded) + ", ZIP is " + sha);
    const entries = run("zipinfo", ["-1", zip]).split("\n");
    const outside = entries.filter(e => !e.startsWith("Pip.app/"));
    assert(!outside.length, "Entries outside Pip.app/: " + outside.slice(0, 5).join(", "));
    const app = entries.filter(e => e.startsWith("Pip.app/" + appRel + "/") && !e.endsWith("/"))
      .map(e => e.slice(("Pip.app/" + appRel + "/").length)).sort();
    assert(same(app, ["package.json", ...appFiles()].sort()), "ZIP app folder differs from the allowlist");
    console.log("     " + zipName + " SHA256 " + sha);
  });
}

console.log("\n" + passed + " passed, " + failures.length + " failed");
if (failures.length) {
  console.log("Failed: " + failures.join("; "));
  process.exit(1);
}
