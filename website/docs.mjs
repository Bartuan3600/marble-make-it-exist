// Searchable guides. Plain data + a pure search function; app.mjs renders with textContent only.

export const GUIDES = Object.freeze([
  {
    id: "setup-windows", category: "Setup", title: "Set up Pip Practice on Windows x64",
    keywords: "install windows exe zip unsigned preview offline replay electron portable",
    body: [
      "Pip Practice for Windows is an unsigned preview. Extract all of Pip-Practice-Windows-x64.zip to a local folder and open Pip-win32-x64\\Pip.exe. Keep the whole folder together.",
      "No login, API key, browser extension, screen recording, Docker or internet connection is needed. The app always runs in mock mode and shows an Offline replay badge.",
      "Because the build is unsigned, Windows may warn you. Follow your device's normal security rules. There is no approved published ZIP yet: see Downloads for the current status.",
    ],
  },
  {
    id: "setup-chrome", category: "Setup", title: "Set up the standalone Chrome extension and practice kit",
    keywords: "chrome extension load unpacked developer mode practice kit pip.zip toolbar",
    body: [
      "Build the extension from the repository with npm --prefix chrome-extension ci, then npm --prefix chrome-extension run build. Start the local practice desk with python -B chrome-extension/demo.py.",
      "In a disposable Chromium profile, open chrome://extensions, turn on Developer mode, choose Load unpacked and select chrome-extension/dist/unpacked. The same files are in chrome-extension/dist/pip.zip.",
      "Open the practice desk on 127.0.0.1 and click the Pip toolbar icon. Watch starts off. There is no Chrome Web Store listing yet.",
    ],
  },
  {
    id: "setup-macos", category: "Setup", title: "macOS status",
    keywords: "mac macos apple app tracked 38",
    body: [
      "A packaged macOS app is tracked in issue #38 and is not available yet. Until then, try the interactive tutorial on this site or the judge demo in your browser.",
    ],
  },
  {
    id: "practice-walkthrough", category: "Practice", title: "Practice with INV-204 and INV-118",
    keywords: "tutorial walkthrough invoice follow-up date draft reminder undo fern workshop alder studio",
    body: [
      "Turn Watch on. Open INV-204 from Fern Workshop, read the latest reply and pause for a moment. Pip offers a follow-up for Mon 14 December. Choose Review, change the date, Save, then try Undo.",
      "INV-118 from Alder Studio has no firm payment date, so Pip prepares an editable reminder draft. It stays draft-only: Keep draft stores it in the tab, and Confirm & Send never sends anything in practice.",
      "Pip stays quiet while you type, when you wave an offer off with Esc or Not now, and when Watch is off.",
    ],
  },
  {
    id: "practice-offline-vs-chrome", category: "Practice", title: "What the Windows offline replay simulates vs. what Chrome saves",
    keywords: "offline replay simulated receipt chrome saves local practice desk native save button difference windows",
    body: [
      "Windows offline replay: the desktop app replays the team's recorded mock decisions. Run results are simulated receipts with a Simulated badge. Undo restores the field as it was before the run. Only the practice desk's own Save buttons change its in-memory status, and everything resets when you quit.",
      "Chrome on the local practice desk: when you approve, the extension clicks the desk's native Save button in the current tab and checks the local receipt, for example Follow-up on 2026-12-17 and Saved locally. That value lives in the page until you reload or press the desk's Reset. The desk has no undo endpoint and no mail transport.",
      "Neither path sends email, touches real accounts or runs remote actions. INV-118 only ever becomes a draft.",
    ],
  },
  {
    id: "shortcuts", category: "Shortcuts", title: "Keyboard shortcuts",
    keywords: "keyboard keys shortcut ctrl shift space alt arrow up escape esc option mac tab enter",
    body: [
      "Ctrl Shift Space turns Watch on or off. Alt ↑ opens or closes Pip's details. Esc closes details, waves off an offer or keeps a draft.",
      "Alt → runs an offer in the Windows app. On macOS use Option instead of Alt.",
      "Tab and Enter never approve anything. Every Save, Keep draft or Confirm & Send needs an explicit choice.",
    ],
  },
  {
    id: "privacy", category: "Privacy", title: "Privacy and what Pip can see",
    keywords: "privacy data telemetry screen capture login api key network local loopback",
    body: [
      "This website and its tutorial run entirely in your browser tab. No login, API key, cookies, analytics or network calls after the page loads. Reload to clear everything.",
      "The Windows preview forces mock mode and uses a per-launch loopback service. The Chrome extension only uses activeTab and scripting, works only on the local practice desk URL and talks only to 127.0.0.1.",
      "All invoices are synthetic. Do not paste real customer data into practice fields.",
    ],
  },
  {
    id: "troubleshooting", category: "Troubleshooting", title: "Troubleshooting",
    keywords: "problem help not working pip quiet no offer blocked unsigned warning extension missing port",
    body: [
      "Pip does not appear: make sure Watch is on, read the latest reply and pause for at least 600 ms without typing.",
      "Pip stays quiet on one invoice: you waved it off. Use Reset to restore both invoices.",
      "Windows warns about the app: the preview is unsigned. Check with your device owner before running it.",
      "Chrome shows no Pip: reload the extension after rebuilding and open the exact practice desk URL. For other ports set PIP_DESK_PORT and PIP_API_PORT before both build and launch.",
    ],
  },
]);

export const CATEGORIES = Object.freeze(["Setup", "Practice", "Shortcuts", "Privacy", "Troubleshooting"]);

const norm = (t) => String(t).toLowerCase().normalize("NFKD").replace(/[\u0300-\u036f]/g, "");

/** Every whitespace-separated term must appear in the title, category, keywords or body. */
export function searchGuides(query, guides = GUIDES) {
  const terms = norm(query).split(/\s+/).filter(Boolean);
  if (!terms.length) return guides.slice();
  return guides.filter((g) => {
    const hay = norm([g.title, g.category, g.keywords, ...g.body].join(" "));
    return terms.every((t) => hay.includes(t));
  });
}
