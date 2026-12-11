import { randomBytes } from "node:crypto";
import { createServer } from "node:http";
import { once } from "node:events";
import { assets, read } from "./assets.mjs";
import { ENDPOINT_DEFS, validateDef } from "../desktop/contract-validate.mjs";

const schemas = JSON.parse(read("contracts/schemas.json"));
const cases = new Set(["INV-118", "INV-204"]);
const csp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; " +
  "base-uri 'none'; frame-ancestors 'none'; form-action 'none'; object-src 'none'";
const type = path => path.endsWith(".html") ? "text/html" : path.endsWith(".css") ? "text/css" : "text/javascript";

export function allowed(path, body) {
  const shape = ENDPOINT_DEFS[path]?.request;
  if (!shape || validateDef(schemas, shape, body).length) return false;
  switch (path) {
    case "/api/v1/notice":
      return cases.has(body.case_id) && body.surface === "desktop" &&
        body.workflow_hint === "invoice-follow-up" && !("screenshot_b64" in body);
    case "/api/v1/execute":
      return cases.has(body.case_id) && body.workflow_id === "invoice-follow-up" &&
        ["schedule_followup", "draft_reminder"].includes(body.action_type) && body.executor_mode === "mock";
    case "/api/v1/confirm-send": return body.confirmed === false;
    case "/api/v1/undo": return true;
    default: return false;
  }
}

export async function serve(backend) {
  const files = assets(backend.label);
  const keys = { desk: randomBytes(32).toString("hex"), overlay: randomBytes(32).toString("hex") };
  const server = createServer(async (req, res) => {
    res.setHeader("Content-Security-Policy", csp);
    res.setHeader("Cache-Control", "no-store");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Referrer-Policy", "no-referrer");
    const fail = code => res.writeHead(code).end();
    const path = req.url;
    const key = req.headers["x-pip-session"];
    const desk = key === keys.desk;
    if (req.headers.host !== host || (!desk && key !== keys.overlay)) return fail(403);
    if (req.method === "GET" && files.has(path)) {
      if (path.endsWith(".html") && path !== (desk ? "/desk.html" : "/overlay.html")) return fail(403);
      res.setHeader("Content-Type", type(path) + "; charset=utf-8");
      return res.end(files.get(path));
    }
    if (!desk || req.method !== "POST" || req.headers.origin !== origin ||
        req.headers["content-type"] !== "application/json" || !Object.hasOwn(ENDPOINT_DEFS, path)) return fail(403);
    if (!(Number(req.headers["content-length"]) <= 32768)) return fail(413);
    try {
      let data = "";
      for await (const chunk of req.setEncoding("utf8")) data += chunk;
      const body = JSON.parse(data);
      if (!allowed(path, body)) return fail(400);
      const result = await backend.call(path, body);
      if (validateDef(schemas, ENDPOINT_DEFS[path].response, result).length ||
          (path !== "/api/v1/notice" && (result.mock_mode !== true || result.executor_mode !== "mock"))) {
        return fail(502);
      }
      res.setHeader("Content-Type", "application/json");
      res.end(JSON.stringify(result));
    } catch { fail(500); }
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const host = "127.0.0.1:" + server.address().port;
  const origin = "http://" + host;
  return { origin, keys, close() { server.close(); server.closeAllConnections(); backend.close(); } };
}
