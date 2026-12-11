// Download status. Only real repo artifacts and honest status: no checksum is listed until an
// approved, published artifact exists. Publishing downloads is a separate release decision (#57).

export const REPO = "https://github.com/Bartuan3600/marble-make-it-exist";
export const DEMO_URL = "https://pip-desk.pages.dev/";

export const DOWNLOADS = Object.freeze([
  {
    id: "windows", platform: "Windows x64", issue: 35, title: "Pip Practice for Windows",
    label: "Unsigned Windows preview", status: "Not published yet",
    artifact: "Pip-Practice-Windows-x64.zip",
    checksum: null,
    checksumNote: "No approved SHA-256 yet. npm run judge in desktop-shell builds the ZIP locally and prints its SHA256.",
    build: ["cd desktop-shell", "npm ci --prefer-offline", "npm run judge"],
    links: [
      { label: "Build guide (desktop-shell)", href: REPO + "/tree/main/desktop-shell" },
      { label: "Issue #35", href: REPO + "/issues/35" },
    ],
  },
  {
    id: "chrome", platform: "Chrome", issue: 37, title: "Standalone Chrome extension + practice kit",
    label: "Load unpacked · no store listing", status: "Build from source",
    artifact: "chrome-extension/dist/pip.zip",
    checksum: null,
    checksumNote: "No approved checksum yet. npm --prefix chrome-extension run build creates dist/unpacked and dist/pip.zip locally.",
    build: ["npm --prefix chrome-extension ci --prefer-offline", "npm --prefix chrome-extension run build", "python -B chrome-extension/demo.py"],
    links: [
      { label: "Setup guide (chrome-extension)", href: REPO + "/tree/main/chrome-extension" },
      { label: "Issue #37", href: REPO + "/issues/37" },
    ],
  },
  {
    id: "macos", platform: "macOS", issue: 38, title: "Pip for macOS",
    label: "Tracked in #38", status: "Not available yet",
    artifact: null,
    checksum: null,
    checksumNote: "No macOS build yet.",
    build: [],
    links: [{ label: "Follow issue #38", href: REPO + "/issues/38" }],
  },
]);

/** Allowed link destinations on the site (tests and headless verification check every href). */
export function isAllowedHref(href) {
  return href.startsWith("#/") || href === "#main" || href.startsWith(REPO + "/") || href === DEMO_URL;
}
