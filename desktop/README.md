# Desktop Companion — Pip Mascot & Bottom Pill (`desktop/`)

Owned by **Sparsh (`@Bartuan3600`)** (Issue `2. Mascot`).

## Design Spec
Follow [`docs/kai-ui/README.md`](../docs/kai-ui/README.md) and [`contracts/openapi.yaml`](../contracts/openapi.yaml):
- Watch switch starts **OFF** (explicit user opt-in).
- When watching is ON and silent: invisible / docked cleanly at the bottom edge.
- **Offer:** half-circle mascot peeks up + slim dark pill (`Follow up INV-204? ⌥↑`).
- **Details panel** (`⌥↑` or 0.3 s hover): compact 3-part card (**What** · **Why** quoting reply · **Source**).
- **Confirm & Send** bottom bar when `status === "awaiting_send_confirmation"`.
- **Mid-run ask** in the same pill when `status === "needs_user_input"` (`P-104`).
- **Done + Undo** bar after completion.

## Quick Local Preview
Run `python app/start_local.py` and open `http://127.0.0.1:3000/desktop/pill-preview.html`.
