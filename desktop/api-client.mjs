// Pip desktop API client for contracts/openapi.yaml.
// mode: "mock" (default, fully offline) | "live" (only the HTTP backend) | "auto" (live, falls back to mock
// once the backend is unreachable; the fallback is sticky and labelled via lastSource/onFallback).
import { createMockBackend } from "./mock-backend.mjs";

export const DEFAULT_BASE_URL = "http://127.0.0.1:8000";
export const API_MODES = Object.freeze(["mock", "live", "auto"]);

export function createApiClient(opts = {}) {
  const baseUrl = String(opts.baseUrl || DEFAULT_BASE_URL).replace(/\/+$/, "");
  let mode = API_MODES.includes(opts.mode) ? opts.mode : "mock";
  const fetchImpl = opts.fetchImpl || (typeof fetch === "function" ? fetch.bind(globalThis) : null);
  const mock = opts.mock || createMockBackend();
  const timeoutMs = opts.timeoutMs ?? 8000;
  const stepDelayMs = opts.mockStepDelayMs ?? 0;
  const validate = opts.validate || null; // (direction, path, payload) => void ; used by tests / dev checks
  const onFallback = opts.onFallback || (() => {});
  const sleep = opts.sleep || ((ms) => new Promise((res) => setTimeout(res, ms)));
  let fellBack = false;
  const client = { lastSource: mode === "live" ? "live" : "mock" };

  async function live(path, body) {
    if (!fetchImpl) throw new Error("fetch unavailable");
    const ctrl = typeof AbortController === "function" ? new AbortController() : null;
    const t = ctrl ? setTimeout(() => ctrl.abort(), timeoutMs) : null;
    try {
      const res = await fetchImpl(baseUrl + path, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: ctrl ? ctrl.signal : undefined,
      });
      if (!res.ok) throw new Error("HTTP " + res.status + " on " + path);
      return await res.json();
    } finally {
      if (t) clearTimeout(t);
    }
  }

  async function post(path, body) {
    if (validate) validate("request", path, body);
    let out;
    if (mode === "mock" || fellBack) {
      out = mock.handle(path, body);
      client.lastSource = "mock";
    } else {
      try {
        out = await live(path, body);
        client.lastSource = "live";
      } catch (err) {
        if (mode !== "auto") throw err;
        fellBack = true;
        onFallback(err);
        out = mock.handle(path, body);
        client.lastSource = "mock";
      }
    }
    if (validate) validate("response", path, out);
    return out;
  }

  client.notice = (event) => post("/api/v1/notice", event);
  client.execute = async (request, hooks = {}) => {
    const receipt = await post("/api/v1/execute", request);
    // In mock mode, replay the steps so the "Step x of N" pill can be demoed. Live runs report once.
    if (client.lastSource === "mock" && hooks.onProgress && receipt.steps && receipt.steps.length) {
      const total = receipt.steps.length;
      for (const step of receipt.steps) {
        hooks.onProgress({ step: step.index, total, label: step.label });
        if (stepDelayMs > 0) await sleep(stepDelayMs);
      }
    }
    return receipt;
  };
  client.confirmSend = (request) => post("/api/v1/confirm-send", request);
  client.undo = (request) => post("/api/v1/undo", request);
  Object.defineProperty(client, "mode", { get: () => (fellBack ? "auto→mock" : mode), enumerable: true });
  return client;
}
