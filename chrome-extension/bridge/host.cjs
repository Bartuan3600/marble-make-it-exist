// Chrome starts one of these per native port. stdout is reserved for framed JSON.
const { readFileSync } = require("node:fs");
const identity = require("./identity.cjs");

async function main() {
  if (process.argv[2] !== identity.origin + "/") throw Error("Unknown caller");
  const config = JSON.parse(readFileSync(process.env.PIP_BRIDGE_SESSION || identity.sessionFile, "utf8"));
  const { validView } = await import("./protocol.mjs");
  const { openChannel } = await import("./channel.mjs");
  const channel = openChannel(config, "native", msg => {
    const data = Buffer.from(JSON.stringify(msg));
    const header = Buffer.alloc(4);
    header.writeUInt32LE(data.length);
    process.stdout.write(Buffer.concat([header, data]));
  }, () => process.exit(0));

  let buffer = Buffer.alloc(0);
  for await (const chunk of process.stdin) {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 4) {
      const length = buffer.readUInt32LE();
      if (!length || length > 1024) throw Error("Invalid frame");
      if (buffer.length < length + 4) break;
      const view = JSON.parse(buffer.toString("utf8", 4, length + 4));
      if (!validView(view)) throw Error("Invalid view");
      channel.send(view);
      buffer = buffer.subarray(4 + length);
    }
  }
  channel.close();
}

main().catch(() => process.exit(1));
