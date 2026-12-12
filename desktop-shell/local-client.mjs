import { createPipClient, silentProposal } from "../browser/api-client.js";

// Only the app's same-origin service is reachable. Electron adds the desk
// credential outside this sandbox. Session and revision identify the offer.
export async function connectLocal({ baseUrl = location.origin, fetchImpl = fetch, unavailable,
  actionTimeoutMs = 95000 } = {}) {
  if (!/^http:\/\/127\.0\.0\.1:\d+$/.test(baseUrl)) throw new Error("Expected an owned loopback service");
  const response = await fetchImpl(baseUrl + "/api/v1/health", {
    redirect: "error", signal: AbortSignal.timeout(22000),
  });
  if (!response.ok) throw new Error("Local browser unavailable");
  const health = await response.json();
  if (!health.session_id || health.mock_mode !== false || health.executor_mode !== "browser" ||
      health.browser_ready !== true) throw new Error("Local browser unavailable");

  let revision = 0, active, result;
  const headers = rev => ({ "X-Pip-Local": health.session_id, "X-Pip-Revision": String(rev) });
  const api = createPipClient({
    baseUrl, mockMode: false, timeoutMs: 12000, actionTimeoutMs,
    fetchImpl: (url, opts) => fetchImpl(url, {
      ...opts, redirect: "error", headers: { ...opts.headers, ...headers(active) },
    }),
  });
  function cancel(close = false) {
    if (!active && !close) return;
    const rev = active;
    active = undefined;
    void fetchImpl(baseUrl + "/api/v1/cancel", {
      method: "POST", redirect: "error", keepalive: true, signal: AbortSignal.timeout(10000),
      headers: { "Content-Type": "application/json", ...headers(rev ?? revision) },
      body: JSON.stringify(close ? { close: true } : {}),
    }).catch(() => {});
  }
  async function action(method, body) {
    const rev = active;
    const reply = await api[method](body, { caseId: "INV-204" });
    if (rev && active === rev) {
      result = reply.receipt;
      if (result.status === "undone") active = undefined;
      if (result.status === "failed") cancel();
    }
    return reply;
  }
  return {
    sessionId: health.session_id,
    cancel: () => cancel(),
    close: () => cancel(true),
    get result() { return result; },
    async postNotice(event) {
      if (event.case_id !== "INV-204") return { proposal: silentProposal(event, "unsupported_case") };
      cancel();
      const rev = active = ++revision;
      const reply = await api.postNotice({ ...event, surface: "desktop" });
      if (active !== rev) return { proposal: silentProposal(event, "case_changed") };
      if (reply.proposal.decision !== "offer") {
        cancel();
        if (reply.source === "error") unavailable?.();
      }
      return reply;
    },
    postExecute: body => action("postExecute", body),
    postUndo: body => action("postUndo", body),
  };
}
