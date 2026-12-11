export const DESK_PATH = "/docs/marble-reference/upstream/app/index.html";

// Data allowlist, not a workflow rule. Never send imported case packs or typed values.
export const FIXTURES = [
  { id: "INV-118", name: "Alder Studio", reply: "We are looking into this and expect to pay soon." },
  { id: "INV-204", name: "Fern Workshop", reply: "Thanks for checking. We will pay this Friday, 11 December." }
];

export function supported(url, desk = PIP_DESK_URL) {
  return typeof url === "string" && url === desk;
}
