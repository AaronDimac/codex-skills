"""Aggregate only matched attempts. Keep live-only and retained tasks separate."""
from collections import defaultdict
import csv
import json
from pathlib import Path
from statistics import mean, median, pstdev
import argparse

def comparison_identity(manifest):
    # Older results remain readable on their own, but lack evidence for pairing.
    if not manifest.get("harness") or not manifest.get("fixture",{}).get("index"):
        raise ValueError("Cannot compare legacy runs without harness and Git index fingerprints")
    return [manifest[k] for k in ("suite","fixture","model","effort","tier","binary",
                                  "codex_sha256","harness","instructions")]

def summarize(rows):
    totals = [r["tokens"] for r in rows]
    success = sum(all(t.get("correct") for t in r["turns"]) and r["valid"] for r in rows)
    turns = [t for r in rows for t in r["turns"]]
    calls = [c for t in turns for c in t.get("calls",[])]
    return dict(n=len(rows),success=success,failed=len(rows)-success,
                accuracy=round(mean(t.get("accuracy",0) for t in turns),3),
                gross=sum(totals),per_success=round(sum(totals)/success) if success else None,
                median=median(totals),worst=max(totals),sd=round(pstdev(totals)),
                seconds=round(sum(t["seconds"] for t in turns),2),
                setup=round(sum(r["setup"] for r in rows),2),
                calls=len(calls),failures=sum(c["failed"] for c in calls),
                output_bytes=sum(c["bytes"] for c in calls),
                **{k:sum(t[k] for t in turns) if all(k in t for t in turns) else None
                   for k in ("input_tokens","cached_input_tokens","output_tokens","reasoning_output_tokens","uncached")})

def group(rows):
    arms = {a:summarize([r for r in rows if r["arm"]==a]) for a in "ABC"}
    for a in "AB":
        base = arms[a]["gross"]
        arms[a]["saving_percent_C"] = round(100*(base-arms["C"]["gross"])/base,2) if base else None
    return arms

def export(rows,path):
    """Exclude project text from the per-turn CSV. Review identifiers before sharing."""
    with path.open("w",newline="",encoding="utf8") as file:
        writer = csv.writer(file)
        keys = ("input_tokens","cached_input_tokens","uncached","output_tokens",
                "reasoning_output_tokens","tokens","seconds","accuracy","correct")
        writer.writerow(["run","turn","category","setup_s","start","end",*keys,
                         "calls","failed_calls","tool_bytes"])
        for r in rows:
            for n,t in enumerate(r["turns"]):
                calls = t["calls"]
                writer.writerow([r["id"],n+1,r["category"],r["setup"] if not n else 0,
                                 t["start"],t["end"],*[t.get(k) for k in keys],len(calls),
                                 sum(c["failed"] for c in calls),sum(c["bytes"] for c in calls)])

def comparison_group(row):
    """Preserve workflow labels in the CSV while separating unlike trials."""
    if row.get("holdout"):
        return "transfer"
    if len(row["turns"]) > 1:
        return "retained"
    if row.get("capability"):
        return "live"
    return row["category"]

def aggregate(rows):
    groups = defaultdict(list)
    for r in rows:
        category = comparison_group(r)
        groups[category].append(r)
        if category not in ("live","retained","transfer","common"):
            groups["common"].append(r)
    report = {}
    for category, items in groups.items():
        pairs = defaultdict(set)
        for r in items:
            pairs[r["task"],r["repeat"]].add(r["arm"])
        if items and all(arms==set("ABC") for arms in pairs.values()):
            report[category] = group(items)
    return report

def paired_controls(baseline, scored):
    """Reuse both concurrent controls only for candidate-only task repetitions."""
    pairs = defaultdict(set)
    for row in scored:
        pairs[row["task"],row["repeat"]].add(row["arm"])
    controls = []
    for (task,index),arms in pairs.items():
        if arms == set("ABC"):
            continue
        if arms != {"C"}:
            raise ValueError(f"Expected a C retest or a full triplet for {task}-{index}")
        for arm in "AB":
            key = f"{task}-{index}-{arm}"
            if key not in baseline:
                raise ValueError(f"Missing baseline control {key}")
            controls.append(baseline[key])
    return controls

if __name__=="__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("folders",nargs="+")
    parser.add_argument("--reuse-controls",action="store_true")
    args = parser.parse_args()
    if args.reuse_controls and len(args.folders)<2:
        parser.error("Supply baseline and retest folders")
    baseline = None
    for arg in args.folders:
        folder = Path(arg)
        rows = [json.loads(p.read_text()) for p in sorted(folder.glob("*/result.json"))]
        incomplete = [p.name for p in folder.iterdir() if p.is_dir() and not (p/"result.json").exists()]
        invalid = [r["id"] for r in rows if not r["valid"]]
        if incomplete or invalid:
            raise SystemExit(f"Review incomplete or invalid runs first {incomplete+invalid}")
        manifest = json.loads((folder/"manifest.json").read_text())
        tasks = {task["id"]:task for task in manifest["suite"]}
        for row in rows:
            if row["task"] != "pilot":
                task = tasks[row["task"]]
                row.update(holdout=task.get("holdout",False),capability=task.get("capability",False))
        scored = [r for r in rows if r["task"]!="pilot" and
                  all(t.get("correct") is not None for t in r["turns"])]
        identity = comparison_identity(manifest) if len(args.folders)>1 else None
        reuse = args.reuse_controls and baseline is not None
        if reuse and identity!=original:
            parser.error("Cannot reuse controls across different fixtures or settings")
        controls = paired_controls(baseline, scored) if reuse else []
        results = aggregate(scored+controls)
        export(rows,folder/"turns.csv")
        if reuse:
            (folder/"reused-controls.json").write_text(json.dumps([r["id"] for r in controls],indent=2))
        (folder/("paired.json" if reuse else "summary.json")).write_text(json.dumps(results,indent=2))
        for category,arms in results.items():
            print(arg,category,*(f"{k} {v['success']}/{v['n']} {v['gross']}" for k,v in arms.items()))
        if baseline is None:
            baseline = {r["id"]:r for r in scored}
            original = identity
        elif identity==original:
            for r in scored:
                prior = baseline.get(r["id"])
                if prior and prior["tokens"]:
                    saving = 100*(1-r["tokens"]/prior["tokens"])
                    print(arg,r["id"],f"{saving:.1f}% change in cost (positive saves tokens)",
                          "success",summarize([prior])["success"],"->",summarize([r])["success"])
        else:
            print("Different fixture or settings. Skipping paired comparison.")
