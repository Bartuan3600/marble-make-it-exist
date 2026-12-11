// Loopback-only static server for the website. Usage: node serve.mjs [port]  (default 4190)
import { createServer } from "node:http";
import { existsSync, realpathSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { extname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL(".", import.meta.url));
const TYPES = { ".html": "text/html; charset=utf-8", ".mjs": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8", ".svg": "image/svg+xml" };
export const PUBLIC = new Set(["/index.html", "/app.mjs", "/styles.css", "/mascot.css", "/mascot.mjs", "/motion.mjs", "/data.mjs", "/tutorial.mjs", "/docs.mjs", "/downloads.mjs", "/router.mjs"]);

export function startServer(port = 4190) {
  const server = createServer(async (req, res) => {
    if (req.method !== "GET" && req.method !== "HEAD") { res.writeHead(405).end(); return; }
    // PUBLIC contains URL paths. Apply native filesystem separators only after the allowlist check.
    let path;
    try { path = decodeURIComponent(new URL(req.url, "http://127.0.0.1").pathname); }
    catch { res.writeHead(400).end(); return; }
    if (path === "/") path = "/index.html";
    if (!PUBLIC.has(path)) { res.writeHead(404, { "content-type": "text/plain" }).end("Not found"); return; }
    try {
      const body = await readFile(join(root, path));
      res.writeHead(200, { "content-type": TYPES[extname(path)] || "application/octet-stream", "cache-control": "no-store", "x-content-type-options": "nosniff" });
      res.end(req.method === "HEAD" ? undefined : body);
    } catch { res.writeHead(500).end(); }
  });
  return new Promise((resolve) => server.listen(port, "127.0.0.1", () => resolve(server)));
}

// Node resolves directory junctions in import.meta.url but can leave them in argv.
if (process.argv[1] && existsSync(process.argv[1]) && fileURLToPath(import.meta.url) === realpathSync(process.argv[1])) {
  const port = Number(process.argv[2]) || 4190;
  await startServer(port);
  console.log("Pip website on http://127.0.0.1:" + port + "/  (Ctrl+C to stop)");
}
