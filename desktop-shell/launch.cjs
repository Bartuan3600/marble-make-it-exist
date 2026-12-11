const { spawn } = require("node:child_process");
const env = { ...process.env, MOCK_MODE: "true" };
delete env.ELECTRON_RUN_AS_NODE;
const child = spawn(require("electron"), [__dirname], { env, stdio: "inherit" });
child.once("exit", code => { process.exitCode = code ?? 1; });
