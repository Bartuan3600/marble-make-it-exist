// Hash router: #/ · #/tutorial · #/docs · #/docs/<guide-id> · #/downloads. Unknown -> home.
export const ROUTES = Object.freeze(["home", "tutorial", "docs", "downloads"]);

export function resolveRoute(hash) {
  const parts = String(hash || "").replace(/^#\/?/, "").split("/").filter(Boolean);
  const view = parts[0] && ROUTES.includes(parts[0]) ? parts[0] : "home";
  return { view, sub: view === "docs" && parts[1] ? parts[1] : null };
}

export const hrefFor = (view, sub) => (view === "home" ? "#/" : "#/" + view + (sub ? "/" + sub : ""));
