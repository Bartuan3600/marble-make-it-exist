"""Validate all public Workflow/rollout pairs; no dependencies."""
import json
import re
from pathlib import Path

DATA = Path(__file__).resolve().parents[1] / "data"
def require(ok, message):
    if not ok:
        raise ValueError(message)

def validate():
    graphs = sorted(DATA.glob("*/workflow.json"))
    require(graphs, "No workflow.json files")
    checked = set()
    for path in graphs:
        folder = path.parent
        g = json.loads(path.read_text())
        wid = folder.name
        require(g["version"] == 1 and g["workflow_id"] == wid and re.fullmatch(r"[a-z0-9-]+", wid), path)
        require(g["title"].strip() and g["open_question"].strip(), path)
        nodes = {n["id"] for n in g["nodes"] if n["label"].strip() and n["id"]}
        require(nodes and len(nodes) == len(g["nodes"]), path)
        require(g["edges"] and all(e["from"] in nodes and e["to"] in nodes for e in g["edges"]), path)
        checked.add(path)
        traces = sorted((folder / "rollouts").glob("*.json"))
        require(traces, f"{wid}: no demonstrations")
        for trace in traces:
            t = json.loads(trace.read_text())
            require(t["version"] == 1 and t["workflow_id"] == wid and t["rollout_id"] == trace.stem, trace)
            require(t["provenance"] in ("synthetic", "consented-human"), trace)
            w, h = (t["viewport"][k] for k in ("width", "height"))
            require(all(type(v) is int and v > 0 for v in (w,h)), trace)
            if t["recording"] is not None:
                media = (folder / t["recording"]).resolve()
                require(media.parent == (folder / "recordings").resolve() and media.suffix == ".mp4" and media.is_file(), trace)
            require(t["events"], f"{trace}: empty")
            last = 0
            for event in t["events"]:
                time = event["t_ms"]
                require(type(time) is int and time >= last and event["node_id"] in nodes, trace)
                require(event["target"].strip() and event["type"] in ("click","type","select","observe"), trace)
                if event["type"] == "click":
                    require(0 <= event["x"] < w and 0 <= event["y"] < h, trace)
                last = time
            checked.add(trace)
    require(checked == set(DATA.rglob("*.json")), "Unexpected JSON path in data/. See data/README.md.")
    print(f"OK: {len(graphs)} Workflow(s), {len(checked)-len(graphs)} rollout(s).")

if __name__ == "__main__":
    validate()
