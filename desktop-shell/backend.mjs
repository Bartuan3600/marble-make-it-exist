import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { createMockBackend } from "../desktop/mock-backend.mjs";

// A packaged copy contains the team's JS replay and needs no external programs.
export async function connectBackend(replay) {
  if (replay) {
    const mock = createMockBackend();
    return { label: "Offline replay", call: mock.handle, close() {} };
  }
  const env = { MOCK_MODE: "true", PIP_DB_PATH: ":memory:" };
  for (const key of ["PATH", "SystemRoot", "TEMP", "TMP"]) {
    if (process.env[key]) env[key] = process.env[key];
  }
  const child = spawn(process.platform === "win32" ? "python.exe" : "python3",
    ["-I", "-S", "-B", "-X", "utf8", fileURLToPath(new URL("worker.py", import.meta.url))],
    { env, windowsHide: true, stdio: ["pipe", "pipe", "inherit"] });
  let id = 0;
  let closed = false;
  const pending = new Map();
  function close() {
    if (closed) return;
    closed = true;
    child.stdin.destroy();
    child.kill();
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
      if (key === 0 || result.status === 200) wait.resolve(result.body);
      else wait.reject(new Error("Pip backend failed"));
    } catch { close(); }
  });
  function waitFor(key) {
    if (closed) return Promise.reject(new Error("Pip backend unavailable"));
    // Allow a cold interpreter to start without extending any action timeout.
    const timer = setTimeout(close, key === 0 ? 30000 : 6000);
    return new Promise((resolve, reject) => pending.set(key, { resolve, reject }))
      .finally(() => clearTimeout(timer));
  }
  await waitFor(0);
  return {
    label: "Local API",
    call(path, body) {
      if (closed) throw new Error("Pip backend unavailable");
      const result = waitFor(++id);
      child.stdin.write(JSON.stringify({ id, path, body }) + "\n");
      return result;
    },
    close,
  };
}
