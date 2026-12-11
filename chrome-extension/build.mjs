import { build } from "esbuild";
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join, relative, resolve } from "node:path";
import { DESK_PATH, FIXTURES } from "./src/config.js";
import identity from "./bridge/identity.cjs";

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
  "src/worker.js", "src/inject.js", "src/config.js", "src/desk.js", "src/notice.js", "src/surface.css",
  "src/relay.js", "src/paired.js", "src/reply.js", "bridge/protocol.mjs", "bridge/channel.mjs"
].map(p => resolve(p)));
const mode = process.argv[2] || "standalone";
const transport = { standalone: "off", "--paired": "native", "--loopback-test": "loopback" }[mode];
if (!transport) throw Error("Unknown build mode");
const test = transport === "loopback";
const out = test ? resolve(process.argv[3]) : transport === "native" ? "dist/paired" : "dist/unpacked";
if (test && !/^artifacts[\\/]bridge-[\w-]+[\\/]extension$/.test(relative(dir, out))) throw Error("Use a private test directory");
const config = test ? JSON.parse(read(join(out, "../session.json"))) : null;
if (test && (config.transport !== "loopback" || !Number.isInteger(config.port))) throw Error("Invalid test session");
const manifest = JSON.parse(read("manifest.json"));
// One Chrome identity. Replace the build in a test profile instead of installing two Pips.
manifest.key = identity.key;
if (transport !== "off") {
  manifest.name += test ? " · Test harness" : " · Desktop companion";
  if (!test) manifest.permissions.push("nativeMessaging");
}
manifest.content_security_policy = {
  extension_pages: "script-src 'self'; object-src 'none'; connect-src " + (test ? "http://127.0.0.1:" + config.port : "'none'")
};
const files = { "manifest.json": JSON.stringify(manifest, null, 2) + "\n" };
for (const entry of ["worker", "inject"]) {
  const result = await build({
    entryPoints: ["src/" + entry + ".js"], format: "iife", bundle: true, write: false,
    target: "chrome120", legalComments: "none", charset: "utf8",
    define: { PIP_DESK_URL: JSON.stringify(desk), PIP_API_ORIGIN: JSON.stringify(origin),
      PIP_TRANSPORT: JSON.stringify(transport), PIP_HOST: JSON.stringify(identity.host),
      PIP_TEST_SESSION: JSON.stringify(config) },
    minifySyntax: true,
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
const zip = test ? "-" : transport === "native" ? "dist/pip-paired.zip" : "dist/pip.zip";
execFileSync(process.env.PIP_PYTHON || "python", ["-B", "package.py", out, zip, ...names], { stdio: "inherit" });
if (transport === "native") await import("./bridge/prepare.mjs");
console.log(test ? "Disposable loopback harness only" : "Load chrome-extension/" + out + " · archive " + zip + "\n" + desk + "\nMock API " + origin);
