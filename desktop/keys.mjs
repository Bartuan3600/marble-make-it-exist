// Keyboard map (docs/kai-ui/README.md). Keys only act while the mascot is visible and always
// need ⌥/Alt (except Esc), so normal typing is never affected.
export const HIDDEN_MODES = Object.freeze(["off", "watching"]);

export function keyToAction(e, state) {
  if (!e || !state || HIDDEN_MODES.includes(state.mode)) return null;
  if (e.metaKey || e.ctrlKey) return null;
  if (e.key === "Escape" && !e.altKey) return "wave_off";
  if (!e.altKey) return null;
  switch (e.key) {
    case "ArrowRight": return "accept";
    case "ArrowLeft": return "wave_off";
    case "ArrowUp": return "details";
    case "ArrowDown": return "other";
    case " ":
    case "Spacebar": return "note";
    default: return e.code === "Space" ? "note" : null;
  }
}
