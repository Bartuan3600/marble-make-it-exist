import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export async function serve(port = 0) {
  const page = readFileSync(new URL("./dist/index.html", import.meta.url));
  const server = createServer((req, res) => {
    if (!["/", "/index.html"].includes(req.url) || req.method !== "GET") {
      res.writeHead(404).end();
      return;
    }
    res.writeHead(200, {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"}).end(page);
  });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", resolve);
  });
  const url = "http://127.0.0.1:" + server.address().port + "/";
  const stop = () => { server.close(); server.closeAllConnections(); };
  try {
    const response = await fetch(url, {signal: AbortSignal.timeout(3000)});
    if (!response.ok || (await response.arrayBuffer()).byteLength !== page.length) throw Error("Build unavailable");
  } catch (e) { stop(); throw e; }
  return {url, stop};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {url, stop} = await serve(Number(process.argv[2] || 4178));
  console.log("Private local demo at " + url + "  (Ctrl+C to stop)");
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
}
