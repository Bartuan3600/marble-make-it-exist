import { randomBytes } from "node:crypto";
import { createServer } from "node:http";
import { once } from "node:events";
import { assets, read } from "./assets.mjs";
import { ENDPOINT_DEFS, validateDef } from "../desktop/contract-validate.mjs";

const schemas = JSON.parse(read("contracts/schemas.json"));
const cases = new Set(["INV-118", "INV-204"]);
// The shared notice schema also evolves for other surfaces. Only these
// fields from the pinned invoice detector belong to a local browser run.
const invoiceFields = new Set(["session_id", "surface", "workflow_hint", "case_id", "case_title",
  "visible_text", "reply_visible", "idle_ms", "user_typing", "waved_off_cases"]);
const csp = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; " +
  "base-uri 'none'; frame-ancestors 'none'; form-action 'none'; object-src 'none'";
const type = path => path.endsWith(".html") ? "text/html" : path.endsWith(".css") ? "text/css" : "text/javascript";

const validResponse = (path, body) => !validateDef(schemas, ENDPOINT_DEFS[path].response, body).length;

export function allowed(path, body, local = false) {
  if (local && path === "/api/v1/cancel") {
    return !!body && typeof body === "object" && !Array.isArray(body) &&
      Object.keys(body).every(key => key === "close" && body.close === true);
  }
  const shape = ENDPOINT_DEFS[path]?.request;
  if (!shape || validateDef(schemas, shape, body).length) return false;
  if (local && Object.keys(body).some(k => !Object.hasOwn(schemas.$defs[shape].properties, k))) return false;
  switch (path) {
    case "/api/v1/notice":
      if (local && Object.keys(body).some(k => !invoiceFields.has(k))) return false;
      return cases.has(body.case_id) && body.surface === "desktop" &&
        body.workflow_hint === "invoice-follow-up" && !("screenshot_b64" in body);
    case "/api/v1/execute":
      if (local) return body.executor_mode === "browser" && body.case_id === "INV-204" &&
        body.workflow_id === "invoice-follow-up" && body.action_type === "schedule_followup";
      return cases.has(body.case_id) && body.workflow_id === "invoice-follow-up" &&
        ["schedule_followup", "draft_reminder"].includes(body.action_type) && body.executor_mode === "mock";
    case "/api/v1/confirm-send": return !local && body.confirmed === false;
    case "/api/v1/undo": return true;
    default: return false;
  }
}

export async function serve(backend) {
  const files = assets(backend.label, !!backend.openBrowser);
  let local, starting = false, closed = false;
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
    const json = result => {
      res.setHeader("Content-Type", "application/json");
      res.end(JSON.stringify(result));
    };
    if (desk && req.method === "GET" && path === "/api/v1/health" && backend.openBrowser) {
      if (starting || (req.headers.origin && req.headers.origin !== origin)) return fail(403);
      starting = true;
      try {
        const { localRun } = await import("./local-run.mjs");
        const worker = await backend.openBrowser();
        if (closed || res.destroyed) return worker.close();
        local?.close();
        local = localRun(worker, validResponse);
        const { mock_mode, capabilities } = worker.health;
        return json({ session_id: local.session, mock_mode, executor_mode: capabilities.executor_mode,
          browser_ready: capabilities.browser.browser_ready });
      } catch { return fail(503); }
      finally { starting = false; }
    }
    if (req.method === "GET" && files.has(path)) {
      if (path.endsWith(".html") && path !== (desk ? "/desk.html" : "/overlay.html")) return fail(403);
      res.setHeader("Content-Type", type(path) + "; charset=utf-8");
      return res.end(files.get(path));
    }
    const session = req.headers["x-pip-local"];
    const run = session === undefined ? null : local;
    if (!desk || req.method !== "POST" || req.headers.origin !== origin ||
        req.headers["content-type"] !== "application/json" || session !== run?.session ||
        !(Object.hasOwn(ENDPOINT_DEFS, path) || (run && path === "/api/v1/cancel"))) return fail(403);
    if (!(Number(req.headers["content-length"]) <= 32768)) return fail(413);
    try {
      let data = "";
      for await (const chunk of req.setEncoding("utf8")) data += chunk;
      const body = JSON.parse(data);
      if (!allowed(path, body, !!run)) return fail(400);
      if (run) {
        if (run !== local || closed) return fail(409);
        if (path === "/api/v1/cancel" && body.close) {
          local = undefined;
          run.close();
          return json({ cancelled: true });
        }
        const revision = Number(req.headers["x-pip-revision"]);
        res.on("close", () => { if (!res.writableEnded) run.discard(revision); });
        const result = await run.handle(path, body, revision);
        return result ? json(result) : fail(409);
      }
      const result = await backend.call(path, body);
      if (!validResponse(path, result) ||
          (path !== "/api/v1/notice" && (result.mock_mode !== true || result.executor_mode !== "mock"))) {
        return fail(502);
      }
      json(result);
    } catch { fail(500); }
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const host = "127.0.0.1:" + server.address().port;
  const origin = "http://" + host;
  return { origin, keys, close() {
    if (closed) return;
    closed = true;
    server.close();
    server.closeAllConnections();
    local?.close();
    backend.close();
  } };
}
