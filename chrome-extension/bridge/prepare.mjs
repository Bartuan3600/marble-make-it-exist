// Generate a local host manifest, never register it in a user's browser.
import { writeFileSync } from "node:fs";
import { resolve } from "node:path";
import identity from "./identity.cjs";

const windows = process.platform === "win32";
const launcher = resolve("dist", windows ? "pip-host.cmd" : "pip-host");
const host = resolve("bridge/host.cjs");
const quote = s => "'" + s.replaceAll("'", "'\\''") + "'";
if (windows && /[%!]/.test(process.execPath + host)) throw Error("Use a path without % or !");
const script = windows
  ? '@echo off\r\n"' + process.execPath + '" "' + host + '" "%~1"\r\n'
  : "#!/bin/sh\nexec " + quote(process.execPath) + " " + quote(host) + ' "$1"\n';
writeFileSync(launcher, script, { mode: 0o700 });
writeFileSync(resolve("dist", identity.host + ".json"), JSON.stringify({
  name: identity.host, description: "Pip practice desk adapter", type: "stdio",
  path: launcher, allowed_origins: [identity.origin + "/"]
}, null, 2) + "\n");
