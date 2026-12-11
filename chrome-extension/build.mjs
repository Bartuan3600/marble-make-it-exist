import { build } from "esbuild";
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join, relative, resolve } from "node:path";
import { DESK_PATH, FIXTURES } from "./src/config.js";

const dir = fileURLToPath(new URL(".", import.meta.url));
process.chdir(dir);
function port(name, fallback) {
  const n = Number(process.env[name] ?? fallback);
  if (!Number.isInteger(n) || n < 1024 || n > 65535) throw new Error("Invalid " + name);
  return n;
}
const web = port("PIP_DESK_PORT", 43170);
const api = port("PIP_API_PORT", 43171);
if (web === api) throw new Error("Use separate desk and API ports");
const desk = "http://127.0.0.1:" + web + DESK_PATH;
const origin = "http://127.0.0.1:" + api;
const read = path => readFileSync(path, "utf8").replaceAll("\r\n", "\n");
const html = read(".." + DESK_PATH);
for (const { id, name, reply } of FIXTURES) {
  if (![id, name, reply].every(s => html.includes(s))) throw new Error("Recheck desk fixture " + id);
}

const shared = [
  "browser/notice.js", "browser/ghost-overlay.js", "browser/api-client.js",
  "desktop/pip-ui.mjs", "desktop/pill-state.mjs", "desktop/keys.mjs", "desktop/pip.css",
  "desktop/contract-validate.mjs", "contracts/schemas.json"
];
const allowed = new Set([...shared.map(p => "../" + p),
  "src/worker.js", "src/inject.js", "src/config.js", "src/desk.js", "src/notice.js", "src/surface.css"
].map(p => resolve(p)));
const out = "dist/unpacked";
const manifest = JSON.parse(read("manifest.json"));
manifest.content_security_policy = {
  extension_pages: "script-src 'self'; object-src 'none'; connect-src " + origin
};
const files = { "manifest.json": JSON.stringify(manifest, null, 2) + "\n" };
for (const entry of ["worker", "inject"]) {
  const result = await build({
    entryPoints: ["src/" + entry + ".js"], format: "iife", bundle: true, write: false,
    target: "chrome120", legalComments: "none", charset: "utf8",
    define: { PIP_DESK_URL: JSON.stringify(desk), PIP_API_ORIGIN: JSON.stringify(origin) },
    ...(entry === "inject" && { globalName: "pipMount", footer: { js: "pipMount.result;" } }),
    plugins: [{
      name: "local-allowlist",
      setup(ctx) {
        ctx.onLoad({ filter: /.*/ }, ({ path }) => {
          if (!allowed.has(path)) throw new Error("Review new import: " + relative(dir, path));
          const loader = path.endsWith(".css") ? "text" : path.endsWith(".json") ? "json" : "js";
          return { contents: read(path), loader };
        });
      }
    }]
  });
  files[entry + ".js"] = result.outputFiles[0].contents;
}
mkdirSync(out, { recursive: true });
const names = [...Object.keys(files), ...Object.values(manifest.icons)];
for (const name of readdirSync(out)) {
  if (!names.includes(name)) throw new Error("Unexpected unpacked file: " + name);
}
for (const [name, bytes] of Object.entries(files)) writeFileSync(join(out, name), bytes);
execFileSync(process.env.PIP_PYTHON || "python", ["-B", "package.py", ...names], { stdio: "inherit" });
console.log("Load chrome-extension/dist/unpacked · archive dist/pip.zip\n" + desk + "\nMock API " + origin);
