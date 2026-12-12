const { join } = require("node:path");
const { execFile, spawn } = require("node:child_process");
const { createInterface } = require("node:readline");
const { promisify } = require("node:util");

const apps = Object.freeze(["Mail", "Numbers", "Safari", "TextEdit"]);
const signals = new Map([
  ["invoice", "Review an invoice follow-up"],
  ["order", "Review a new order"],
  ["purchase", "Review a purchase request"],
]);

function command(...args) {
  return [
    join(__dirname, "../../python/bin/python3.13"),
    ["-I", "-S", "-B", "-X", "utf8", join(__dirname, "worker.py"), ...args],
    { cwd: __dirname, windowsHide: true, env: {
      PATH: "/usr/bin:/bin:/usr/sbin:/sbin", MOCK_MODE: "true", PIP_DB_PATH: ":memory:",
    } },
  ];
}

async function permissions() {
  const [exe, args, opts] = command("--check");
  try {
    const { stdout } = await promisify(execFile)(exe, args, { ...opts, timeout: 6000, maxBuffer: 2048 });
    const data = JSON.parse(stdout);
    if (data.checked === true) return { checked: true, accessibility: data.accessibility === true, screen: data.screen === true };
  } catch { /* No permissions is an ordinary offline state. */ }
  return { checked: false, accessibility: false, screen: false };
}

function startChild(selected, onSignal, failed) {
  const [exe, args, options] = command("watch", ...selected);
  const child = spawn(exe, args, { ...options, stdio: ["pipe", "pipe", "ignore"] });
  let timer, closed = false, started = false;
  function stop() {
    if (closed) return;
    closed = true;
    clearTimeout(timer);
    child.stdin.destroy();
    child.kill();
  }
  function fail() {
    if (closed) return;
    stop();
    failed();
  }
  child.on("error", fail);
  child.on("exit", fail);
  child.stdin.on("error", fail);
  timer = setTimeout(fail, 8000);
  createInterface({ input: child.stdout }).on("line", line => {
    if (closed) return;
    clearTimeout(timer);
    try {
      const data = JSON.parse(line);
      if (!started && data.ready === true) started = true;
      else if (!started || (data.signal !== null && !signals.has(data.signal))) return fail();
      onSignal(signals.get(data.signal) || null);
      timer = setTimeout(() => {
        timer = setTimeout(fail, 6000);
        child.stdin.write("tick\n");
      }, 300);
    } catch { fail(); }
  });
  return stop;
}

function watchController({ confirm, changed, signal, check = permissions, start = startChild }) {
  let session = 0, terminate, phase = "off", chosen = [];
  const status = () => ({ phase, selected: [...chosen] });
  function stop(reason = "off") {
    ++session;
    terminate?.();
    terminate = undefined;
    phase = reason;
    signal(null);
    changed(status());
  }
  async function enable(selection) {
    if (phase === "starting" || phase === "on" || !Array.isArray(selection) || !selection.length ||
        selection.length > apps.length || selection.some(name => !apps.includes(name))) return false;
    const generation = ++session;
    const current = () => session === generation;
    chosen = [...new Set(selection)];
    phase = "starting";
    changed(status());
    try {
      const access = await check();
      if (!current()) return false;
      if (!access.checked || !access.accessibility) { stop("permission"); return false; }
      const accepted = await confirm([...chosen]);
      if (!current()) return false;
      if (!accepted) { stop(); return false; }
      terminate = start([...chosen], value => {
        if (!current()) return;
        if (phase !== "on") { phase = "on"; changed(status()); }
        signal(value);
      }, () => { if (current()) stop("unavailable"); });
      return true;
    } catch {
      if (current()) stop("unavailable");
      return false;
    }
  }
  return { stop, enable, status };
}

module.exports = { apps, command, permissions, watchController };
