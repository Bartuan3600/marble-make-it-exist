import { supported } from "./config.js";
import { PORT, validView, validAction } from "../bridge/protocol.mjs";
import { openChannel } from "../bridge/channel.mjs";

// A port belongs to one isolated top-frame script in one explicitly enabled tab.
export function installRelay() {
  let active;
  chrome.tabs.onActivated.addListener(({ tabId, windowId }) => {
    if (active && active.windowId === windowId && active.id !== tabId) active.close();
  });
  chrome.tabs.onDetached.addListener(id => { if (active?.id === id) active.close(); });
  chrome.runtime.onConnect.addListener(tab => {
    const sender = tab.sender;
    if (active || tab.name !== PORT || sender?.id !== chrome.runtime.id || sender.frameId !== 0 ||
        !sender.tab?.active || !sender.documentId || !supported(sender.url)) return tab.disconnect();
    let session, channel, revision = 0;
    const timeout = setTimeout(close, 4000);
    function close() {
      if (active?.close !== close) return;
      active = null;
      clearTimeout(timeout);
      channel?.close();
      tab.disconnect();
    }
    active = { close, id: sender.tab.id, windowId: sender.tab.windowId };
    function receive(msg) {
      if (active?.close !== close) return;
      if (!session && validView({ session: msg?.ready, revision: 1, mode: "idle" })) {
        session = msg.ready;
        clearTimeout(timeout);
        tab.postMessage({ ready: session });
      } else if (session && validAction(msg) && msg.session === session && msg.revision === revision) {
        // Check just the originating tab, even if a switch notification and a click race.
        chrome.tabs.get(sender.tab.id).then(current => {
          if (active?.close !== close || msg.revision !== revision) return;
          if (!current.active || current.windowId !== sender.tab.windowId ||
              current.status !== "complete" || !supported(current.url)) return close();
          tab.postMessage(msg);
        }).catch(close);
      }
    }
    tab.onDisconnect.addListener(close);
    tab.onMessage.addListener(v => {
      if (active?.close !== close || !session || !validView(v) || v.session !== session ||
          v.revision !== revision + 1) return close();
      revision = v.revision;
      channel.send(v);
    });
    try {
      if (PIP_TRANSPORT === "loopback") {
        channel = openChannel(PIP_TEST_SESSION, "loopback", receive, close);
      } else {
        const host = chrome.runtime.connectNative(PIP_HOST);
        host.onMessage.addListener(receive);
        host.onDisconnect.addListener(() => { void chrome.runtime.lastError; close(); });
        channel = { send: v => host.postMessage(v), close: () => host.disconnect() };
      }
    } catch { close(); }
  });
}
