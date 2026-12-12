import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";

export const deskPath = "docs/marble-reference/upstream/app/index.html";
export const modules = [
  "desktop/keys.mjs",
  "desktop/pill-state.mjs", "desktop/pip-ui.mjs", "desktop/pip-live.mjs", "desktop/pip.css",
  "browser/notice.js", "browser/ghost-overlay.js", "browser/pip-browser.js", "browser/api-client.js",
  "desktop-shell/desk.mjs", "desktop-shell/overlay.mjs", "desktop-shell/overlay.css",
  "desktop-shell/shell.mjs", "desktop-shell/shell.css",
];
export const read = path => readFileSync(new URL("../" + path, import.meta.url), "utf8").replaceAll("\r\n", "\n");

export function assets(label, local = false) {
  const html = read(deskPath);
  // Review any new scripts or case sources before letting them use the bridge.
  if (createHash("sha256").update(html).digest("hex") !==
      "90b709067590f9dfc16f47bb7cb83c701a07e9644cd202024d701217082b03a9") {
    throw new Error("Practice desk changed. Review the synthetic source and run npm run compat.");
  }
  const files = new Map(modules.map(path => ["/" + path, read(path)]));
  if (local) files.set("/desktop-shell/local-client.mjs", read("desktop-shell/local-client.mjs"));
  // Keep the team's script intact. Serve it as an external script under a no-inline-script CSP.
  const source = html.match(/<script>([\s\S]+?)<\/script>/)[1];
  files.set("/practice.js", source);
  const practice = html.slice(html.indexOf("<header>"), html.indexOf("<script>"))
    .replace('<input type="file"', '<input disabled type="file"')
    .replace("<details><summary>Load a case pack", "<details hidden inert><summary>Load a case pack")
    .replace("Changes stay in this tab. Reload to start over.",
      "MOCK_MODE=true · " + label + ". Run simulates the result. Only Save changes this practice session.");
  files.set("/desk.html", read("desktop-shell/shell.html")
    .replace("<!-- practice -->", () => practice)
    .replace("{{local}}", local ? "" : "hidden")
    .replaceAll("{{source}}", label));
  files.set("/overlay.html", read("desktop-shell/overlay.html"));
  return files;
}
