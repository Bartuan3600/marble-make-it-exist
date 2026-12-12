import { spawn } from "node:child_process";
import { statSync } from "node:fs";
import { delimiter, isAbsolute, join } from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { createMockBackend } from "../desktop/mock-backend.mjs";

// A packaged copy contains the team's JS replay and needs no external programs.
export async function connectBackend(replay) {
  if (replay) {
    const mock = createMockBackend();
    return { label: "Offline replay", call: mock.handle, close() {} };
  }
  const interpreters = pythonPaths();
  const mock = await startWorker(interpreters, false);
  return { ...mock, openBrowser: () => startWorker(interpreters, true) };
}

// A virtual environment can run the tutorial but lack Playwright. Only try
// installed interpreters already on PATH, before a session or offer exists.
export function pythonPaths(search = process.env.PATH || "") {
  const windows = process.platform === "win32";
  const found = new Map();
  for (const entry of search.split(delimiter)) {
    const dir = entry.replace(/^"(.+)"$/, "$1");
    if (!isAbsolute(dir) || (windows && (!/^[a-z]:[\\/]/i.test(dir) || /[\\/]WindowsApps[\\/]?$/i.test(dir)))) continue;
    const file = join(dir, windows ? "python.exe" : "python3");
    const key = windows ? file.toLowerCase() : file;
    if (found.has(key)) continue;
    try {
      if (statSync(file, { throwIfNoEntry: false })?.isFile()) found.set(key, file);
    } catch { /* Skip inaccessible PATH entries. */ }
  }
  return [...found.values()];
}

async function startWorker(interpreters, browser) {
  const deadline = Date.now() + 20000;
  for (const python of interpreters) {
    const remaining = deadline - Date.now();
    if (remaining <= 0) break;
    const worker = await launchWorker(python, browser, remaining);
    if (worker) return worker;
  }
  throw new Error(browser ? "No Python with Playwright available on PATH" : "Python unavailable on PATH");
}

async function launchWorker(python, browser, timeout) {
  // Never inherit provider credentials, external API addresses or an executor choice.
  const env = { MOCK_MODE: String(!browser), PIP_EXECUTOR: browser ? "browser" : "mock", PIP_DB_PATH: ":memory:" };
  for (const key of ["PATH", "SystemRoot", "TEMP", "TMP", "ProgramFiles", "ProgramFiles(x86)"]) {
    if (process.env[key]) env[key] = process.env[key];
  }
  const child = spawn(python,
    ["-I", ...(browser ? [] : ["-S"]), "-B", "-X", "utf8", fileURLToPath(new URL("local-worker.py", import.meta.url))],
    { env, windowsHide: true, stdio: ["pipe", "pipe", "inherit"] });
  let id = 0;
  let closed = false;
  const pending = new Map();
  function close() {
    if (closed) return;
    closed = true;
    // EOF gives the worker time to cancel and close its disposable browser.
    child.stdin.end();
    if (child.exitCode === null && child.signalCode === null) {
      const reap = setTimeout(() => child.kill(), 10000);
      reap.unref();
      child.once("exit", () => clearTimeout(reap));
    }
    for (const wait of pending.values()) wait.reject(new Error("Pip backend stopped"));
    pending.clear();
  }
  child.on("error", close);
  child.on("exit", close);
  child.stdin.on("error", close);
  const lines = createInterface({ input: child.stdout });
  lines.on("line", line => {
    try {
      const result = JSON.parse(line);
      const key = result.ready ? 0 : result.id;
      const wait = pending.get(key);
      if (!wait) return;
      pending.delete(key);
      if (result.status === 200) wait.resolve(result.body);
      else wait.reject(new Error("Pip backend failed"));
    } catch { close(); }
  });
  function waitFor(key, timeout = 10000) {
    if (closed) return Promise.reject(new Error("Pip backend unavailable"));
    const timer = setTimeout(() => {
      const wait = pending.get(key);
      pending.delete(key);
      wait?.reject(new Error("Pip request timed out"));
    }, timeout);
    return new Promise((resolve, reject) => pending.set(key, { resolve, reject }))
      .finally(() => clearTimeout(timer));
  }
  let health;
  try {
    health = await waitFor(0, timeout);
    if (health.status !== "ok" || health.langfuse_enabled !== false || health.mock_mode !== !browser ||
        health.capabilities?.executor_mode !== env.PIP_EXECUTOR || health.capabilities.mock_mode !== !browser) {
      throw new Error("Requested practice mode unavailable");
    }
    if (browser && health.capabilities.browser?.browser_ready !== true) {
      close();
      return null;
    }
  } catch (error) {
    close();
    throw error;
  }
  return {
    label: browser ? "Local browser" : "Local API",
    health,
    async call(path, body) {
      if (closed) throw new Error("Pip backend unavailable");
      const result = waitFor(++id, path === "/api/v1/execute" ? 90000 : 10000);
      child.stdin.write(JSON.stringify({ id, path, body }) + "\n");
      return result;
    },
    close,
  };
}
