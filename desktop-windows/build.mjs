import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { application, config, electronVersion, recall, report, root, sha256, stage } from "./bundle.mjs";

if (process.platform !== "win32" || process.arch !== "x64") throw new Error("Build on Windows x64");
const require = createRequire(import.meta.url);
const pythonZip = "python-3.14.11-embed-amd64.zip";
// https://www.python.org/downloads/release/python-31411/ (Windows embeddable package, 64-bit)
const checksum = "52b9775fe08eb7344068fb2ea161482cd78fdccbbe921603271cd60aaaec5964";
const archive = join(root, "build", pythonZip);
const dest = join(root, "build/recall");
const runtime = join(dest, "runtime");
const framework = join(process.env.SystemRoot, "Microsoft.NET/Framework64/v4.0.30319");
const options = { cwd: root, windowsHide: true, timeout: 60000, stdio: "inherit" };
if (require("electron/package.json").version !== electronVersion) throw new Error("Match the desktop-shell Electron pin");
if (config.win.signExecutable !== false || config.publish !== null) throw new Error("Unsigned local builds only");
stage(join(root, "build/app"), application());
stage(dest, recall());
mkdirSync(runtime);
if (!existsSync(archive)) {
  const url = "https://www.python.org/ftp/python/3.14.11/" + pythonZip;
  const response = await fetch(url, { redirect: "error", signal: AbortSignal.timeout(90000) });
  if (!response.ok) throw new Error("Python download failed: " + response.status);
  const bytes = Buffer.from(await response.arrayBuffer());
  if (sha256(bytes) !== checksum) throw new Error("Python download hash mismatch");
  writeFileSync(archive, bytes);
}
if (sha256(readFileSync(archive)) !== checksum) throw new Error("Invalid Python archive");
const zip = join(root, "node_modules/7zip-bin/win/x64/7za.exe");
execFileSync(zip, ["x", "-y", "-o" + runtime, archive], options);
writeFileSync(join(runtime, "python314._pth"), "python314.zip\n.\n..\n");
execFileSync(join(framework, "csc.exe"), [
  "/nologo", "/target:exe", "/platform:x64", "/optimize+", "/out:" + join(dest, "Pip.UIA.exe"),
  ...["UIAutomationClient", "UIAutomationTypes", "WindowsBase"].map(name => "/reference:" + join(framework, "WPF", name + ".dll")),
  join(root, "native/Reader.cs"),
], options);
if (!process.argv.includes("--stage")) {
  // Eliminate ambient release/CI environment. Build only from our staged files.
  const electronDist = dirname(require("electron"));
  const env = { CSC_IDENTITY_AUTO_DISCOVERY: "false", ELECTRON_BUILDER_7ZIP_PATH: zip,
    ELECTRON_BUILDER_COMPRESSION_LEVEL: "3" };
  for (const key of ["SystemRoot", "WINDIR", "ComSpec", "TEMP", "TMP", "USERPROFILE", "APPDATA",
    "LOCALAPPDATA", "PATH", "PATHEXT", "ProgramFiles"]) if (process.env[key]) env[key] = process.env[key];
  execFileSync(process.execPath, [require.resolve("electron-builder/cli.js"),
    "--config", "../desktop-shell/electron-builder.win.json", "--win", "--x64", "--publish", "never",
    "--config.electronVersion=" + electronVersion, "--config.electronDist=" + electronDist,
  ], { ...options, env, timeout: 600000 });
  report();
}
