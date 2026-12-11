// Headless test driver for the optional desktop receiver. Never shipped.
import { createInterface } from "node:readline";
import { startBridge } from "../bridge/desktop.cjs";

const emit = message => console.log(JSON.stringify(message));
const bridge = await startBridge({
  transport: "loopback", sessionFile: process.argv[2],
  onView: view => emit({ view }), onActivity: item => emit({ item })
});
emit({ ready: true });
try {
  for await (const line of createInterface({ input: process.stdin })) {
    const { action, revision, binding } = JSON.parse(line);
    if (action === "pause") bridge.pause();
    else emit({ forwarded: bridge.act(action, revision, binding), replay: bridge.act(action, revision, binding) });
  }
} finally {
  bridge.close();
}
