import { supported } from "./config.js";
import { installRelay } from "./relay.js";

if (PIP_TRANSPORT !== "off") installRelay();

const messages = {
  added: ["✓", "Pip added. Turn on Watch in this tab when ready."],
  active: ["✓", "Pip is already here. Use the Watch switch in the tab."],
  occupied: ["1", "This page already has Pip. Use the existing pill."],
  unsupported: ["–", "Pip only supports the local Marble Invoice Desk at " + PIP_DESK_URL],
  failed: ["!", "Couldn’t add Pip. Reload the local practice desk and retry."]
};

async function activate(tab) {
  let state = "unsupported";
  if (supported(tab.url)) {
    try {
      const [injection] = await chrome.scripting.executeScript({
        target: { tabId: tab.id }, files: ["inject.js"], world: "ISOLATED"
      });
      state = injection?.result || "failed";
    } catch { state = "failed"; }
  }
  const [text, title] = messages[state] || messages.failed;
  await Promise.all([
    chrome.action.setBadgeText({ tabId: tab.id, text }),
    chrome.action.setTitle({ tabId: tab.id, title }),
    chrome.action.setBadgeBackgroundColor({ tabId: tab.id, color: "#136451" })
  ]);
}

chrome.action.onClicked.addListener(tab => activate(tab).catch(() => {}));
