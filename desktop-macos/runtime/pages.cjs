const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const pages = ["onboarding", "insights", "builder"];
const pageURL = page => "pip://local/desktop/" + page + ".html?api=mock";
const modules = ["keys.mjs", "pill-state.mjs", "pip-ui.mjs", "pip-live.mjs", "pip.css",
  ...pages.flatMap(page => [page + ".mjs", page + ".css"])];
const mime = { css: "text/css", html: "text/html", mjs: "text/javascript" };
const policy = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src data:; " +
  "connect-src 'none'; frame-ancestors 'none'; form-action 'none'; base-uri 'none'";
function resource(url, method = "GET") {
  const page = pages.find(name => pageURL(name) === url);
  const module = modules.find(name => url === "pip://local/desktop/" + name);
  const local = ["access.css", "access.mjs"].find(name => url === "pip://local/" + name);
  if (method !== "GET" || !(page || module || local)) return new Response(null, { status: 403 });
  const name = local || module || page + ".html";
  const path = join(__dirname, local ? "." : "../desktop", name);
  return new Response(readFileSync(path), { headers: {
    "Content-Type": mime[name.split(".").at(-1)] + "; charset=utf-8",
    "Content-Security-Policy": policy, "X-Content-Type-Options": "nosniff", "Cache-Control": "no-store",
  } });
}
module.exports = { pages, modules, pageURL, resource };
