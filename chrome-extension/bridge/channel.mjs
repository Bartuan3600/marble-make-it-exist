// Used by the stdio host, or by the disposable loopback test build. No retries.
export function openChannel(config, transport, onMessage, onClose) {
  const { port, token } = config;
  if (config.transport !== transport || !Number.isInteger(port) || port < 1024 || port > 65535 ||
      typeof token !== "string" || !/^[0-9a-f]{64}$/.test(token)) throw Error("No matching desktop session");
  const base = "http://127.0.0.1:" + port;
  const controller = new AbortController();
  const options = { signal: controller.signal, credentials: "omit", redirect: "error", cache: "no-store",
    referrerPolicy: "no-referrer", headers: { Authorization: "Bearer " + token } };
  function close() {
    if (controller.signal.aborted) return;
    controller.abort();
    onClose();
  }
  async function listen() {
    const stream = await fetch(base + "/link", options);
    if (!stream.ok) throw Error("No desktop");
    let line = "";
    for await (const chunk of stream.body.pipeThrough(new TextDecoderStream())) {
      line += chunk;
      let i;
      while ((i = line.indexOf("\n")) !== -1) {
        onMessage(JSON.parse(line.slice(0, i)));
        line = line.slice(i + 1);
      }
      if (line.length > 1024) break;
    }
  }
  listen().then(close, close);
  let queued = Promise.resolve();
  return {
    close,
    send(v) {
      queued = queued.then(async () => {
        const response = await fetch(base + "/view", { ...options, method: "POST",
          body: JSON.stringify(v), signal: AbortSignal.any([controller.signal, AbortSignal.timeout(3000)]) });
        if (!response.ok) close();
      }).catch(close);
    }
  };
}
