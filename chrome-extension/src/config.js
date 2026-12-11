export const DESK_PATH = "/docs/marble-reference/upstream/app/index.html";

export const MAX_REPLY = 500;

// Original desk identity. Only the separate synthetic editor can supply a replacement.
export const FIXTURES = [
  { id: "INV-118", name: "Alder Studio", reply: "We are looking into this and expect to pay soon." },
  { id: "INV-204", name: "Fern Workshop", reply: "Thanks for checking. We will pay this Friday, 11 December." }
];

export function supported(url, desk = PIP_DESK_URL) {
  return typeof url === "string" && url === desk;
}
