// Optional Electron main-process adapter. No Electron dependency or work at import.
const { createServer } = require("node:http");
const { randomBytes, randomUUID } = require("node:crypto");
const { mkdirSync, readFileSync, unlinkSync, writeFileSync } = require("node:fs");
const { dirname, isAbsolute } = require("node:path");
const identity = require("./identity.cjs");

async function startBridge({ onView, onActivity = () => {}, transport = "native",
                             sessionFile = identity.sessionFile }) {
  if (!["native", "loopback"].includes(transport) || !isAbsolute(sessionFile) ||
      typeof onView !== "function" || typeof onActivity !== "function") throw Error("Invalid bridge options");
  const { actions, validView, present } = await import("./protocol.mjs");
  const token = randomBytes(32).toString("hex");
  let link, port, closed = false;

  function pause() {
    if (!link) return;
    const previous = link;
    link = null;
    previous.stream.end();
    onView(null);
  }

  function act(action, revision, binding) {
    const v = link?.current;
    if (!v || link.sent || !actions.includes(action) || revision !== v.revision ||
        binding !== v.session + "/" + v.caseId || !["offer", "review"].includes(v.mode)) return false;
    if (v.mode === "review" && action !== "waveOff" && (action !== "accept" || !v.valid)) return false;
    if (link.stream.destroyed || link.stream.writableEnded) return false;
    link.sent = action; // consume before forwarding, including Review
    link.stream.write(JSON.stringify({ session: v.session, revision, caseId: v.caseId, action }) + "\n");
    return true;
  }

  function receive(v) {
    if (!link || !validView(v) || v.session !== link.session || v.revision !== link.revision + 1) return false;
    const old = link.current;
    const same = old && old.caseId === v.caseId && old.field === v.field;
    if (v.mode === "review" && (!same || !(old.mode === "review" ||
        (old.mode === "offer" && ["accept", "openDetails", "toggleDetails"].includes(link.sent))))) return false;
    if (v.mode === "done" || v.mode === "error") {
      if (!same || old.mode !== "review" || link.sent !== "accept" || !old.valid) return false;
      if (v.mode === "done" && old.date !== v.date) return false;
    }
    if (v.mode === "waved_off" && (!same || !["offer", "review"].includes(old.mode))) return false;
    link.revision = v.revision;
    link.current = v.mode === "idle" ? null : v;
    link.sent = null;
    const view = link.current ? present(v) : null;
    onView(view);
    if (v.mode === "done" || v.mode === "waved_off") {
      onActivity({ caseId: v.caseId, title: v.mode === "done" ? "Saved in Chrome" : "Waved off",
        detail: "Simulated · " + (view.state.receipt?.receipt_text || view.state.note) });
    }
    return true;
  }

  const server = createServer(async (req, res) => {
    const end = code => { res.writeHead(code); res.end(); };
    const origin = transport === "loopback" ? identity.origin : undefined;
    if (closed || req.headers.host !== "127.0.0.1:" + port || req.headers.origin !== origin) return end(403);
    res.setHeader("Cache-Control", "no-store");
    if (origin) {
      res.setHeader("Access-Control-Allow-Origin", origin);
      res.setHeader("Access-Control-Allow-Headers", "authorization, content-type");
      res.setHeader("Access-Control-Allow-Methods", "GET, POST");
      if (req.method === "OPTIONS") return end(204);
    }
    if (req.headers.authorization !== "Bearer " + token) return end(403);
    if (req.method === "GET" && req.url === "/link") {
      if (link) return end(409);
      const session = randomUUID();
      link = { session, stream: res, revision: 0 };
      res.on("close", () => { if (link?.session === session) pause(); });
      res.writeHead(200, { "Content-Type": "application/x-ndjson" });
      res.write(JSON.stringify({ ready: session }) + "\n");
      return;
    }
    if (req.method !== "POST" || req.url !== "/view") return end(404);
    let body = "";
    try {
      req.setEncoding("utf8");
      for await (const chunk of req) {
        body += chunk;
        if (body.length > 1024) return end(413);
      }
      end(receive(JSON.parse(body)) ? 204 : 409);
    } catch { end(400); }
  });
  server.requestTimeout = 5000;
  await new Promise((resolve, reject) => server.once("error", reject).listen(0, "127.0.0.1", resolve));
  port = server.address().port;
  const config = JSON.stringify({ port, token, transport });
  try {
    mkdirSync(dirname(sessionFile), { recursive: true });
    writeFileSync(sessionFile, config, { flag: "wx", mode: 0o600 });
  } catch (e) {
    server.close();
    throw e;
  }
  return {
    act, pause,
    close() {
      if (closed) return;
      closed = true;
      pause();
      server.close();
      server.closeAllConnections();
      try {
        if (readFileSync(sessionFile, "utf8") === config) unlinkSync(sessionFile);
      } catch (e) {
        if (e.code !== "ENOENT") throw e;
      }
    }
  };
}

module.exports = { startBridge };
