const { spawn } = require("node:child_process");
const { join } = require("node:path");
const { createInterface } = require("node:readline");

function start(script, resources = process.resourcesPath) {
  const cwd = join(resources, "recall");
  const env = {
    MOCK_MODE: "true", PIP_DB_PATH: ":memory:", PIP_DIARY_PATH: ":memory:",
    PIP_LEARNED_PATH: ":memory:", PATH: join(process.env.SystemRoot, "System32"),
  };
  for (const key of ["SystemRoot", "WINDIR", "TEMP", "TMP"]) {
    if (process.env[key]) env[key] = process.env[key];
  }
  // Match the fixed Monday shown on the synthetic invoice desk. Native
  // Windows notices deliberately retain the actual local calendar.
  if (script === "desktop-shell/worker.py") env.PIP_TODAY = "2026-12-07";
  return spawn(join(cwd, "runtime", "python.exe"), ["-I", "-S", "-B", "-X", "utf8", join(cwd, script)],
    { cwd, env, windowsHide: true, stdio: ["pipe", "pipe", "ignore"] });
}

const sensitiveApps = new Set(["keepass", "keepassxc", "1password", "bitwarden", "credentialuibroker", "consent", "lockapp", "logonui", "mstsc"]);

function validApps(csv) {
  if (typeof csv !== "string" || csv.length > 1024) return false;
  const names = csv.split(",");
  return names.length <= 16 && names.every(part => {
    const name = part.trim().replace(/\.exe$/i, "");
    if (sensitiveApps.has(name.toLowerCase())) return false;
    return /^[a-z0-9][a-z0-9._ +()-]{0,63}$/i.test(name) && !/[. ]$|\.exe| -/i.test(name);
  });
}

// Allow only one outstanding poll. No timer or independent background loop
// survives hidden settings, shutdown, an unresponsive reader or a broken pipe.
function createWatch(report, launch = start, interval = 300) {
  let worker;
  function stop(state = "off") {
    const active = worker;
    worker = undefined;
    if (active) {
      clearTimeout(active.timer);
      active.child.stdin.destroy();
      active.child.kill();
    }
    report(state, 0, 0);
  }
  function enable(config) {
    if (worker || config?.consent !== true || !validApps(config.apps)) return false;
    const child = launch("watch_worker.py");
    const active = worker = { child, ready: false, waiting: true, pauses: 0, suggestions: 0 };
    const fail = () => { if (worker === active) stop("unavailable"); };
    child.on("error", fail);
    child.on("exit", fail);
    child.stdin.on("error", fail);
    child.stdout.on("error", fail);
    active.timer = setTimeout(fail, 8000);
    createInterface({ input: child.stdout }).on("line", message => {
      if (worker !== active) return;
      clearTimeout(active.timer);
      if (!active.waiting || (!active.ready ? message !== "ready" :
          !["idle", "suggestion", "quiet"].includes(message))) return fail();
      active.ready = true;
      active.waiting = false;
      if (message === "suggestion") active.suggestions++;
      if (message === "suggestion" || message === "quiet") active.pauses++;
      if (message !== "idle") report("on", active.pauses, active.suggestions);
      active.timer = setTimeout(() => {
        if (worker !== active) return;
        active.waiting = true;
        active.timer = setTimeout(fail, 5000);
        child.stdin.write("poll\n");
      }, interval);
    });
    report("starting", 0, 0);
    child.stdin.write(JSON.stringify({ apps: config.apps, consent: true }) + "\n");
    return true;
  }
  return { enable, stop };
}

module.exports = { start, createWatch, validApps };
