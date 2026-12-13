"""Turn-level usage from CLI JSONL, reconciled against the last session counter."""
import json
from pathlib import Path
import re
from uuid import UUID
from isolate import READ_TOOLS

KEYS = ("input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")

def read_lines(path):
    with path.open(encoding="utf-8") as source:
        for line in source:
            yield json.loads(line)

def usage(turn, current, previous):
    # Resumes may expose cumulative usage. Session totals disambiguate the two.
    delta = {k: current[k] - previous.get(k, 0) for k in KEYS if k in current}
    if any(v < 0 for v in delta.values()) or delta["cached_input_tokens"] > delta["input_tokens"]:
        raise ValueError("Invalid counters")
    if not any(all(turn.get(k) == data[k] for k in KEYS[:3]) for data in (delta,current)):
        raise ValueError("Turn and session totals disagree")
    delta["tokens"] = delta["input_tokens"] + delta["output_tokens"]
    if not delta["tokens"] or delta["tokens"] != current["total_tokens"] - previous.get("total_tokens",0):
        raise ValueError("Unreconciled usage")
    delta["uncached"] = delta["input_tokens"] - delta["cached_input_tokens"]
    return delta

def collect(folder, home, arm, previous, model):
    events = list(read_lines(folder/"events.jsonl"))
    thread, = [e["thread_id"] for e in events if e["type"]=="thread.started"]
    UUID(thread)
    if previous and thread != previous["thread"]:
        raise ValueError("Session changed")
    turn, = [e["usage"] for e in events if e["type"]=="turn.completed"]
    session, = (Path(home)/"sessions").rglob(f"*{thread}.jsonl")
    contexts, totals = [], []
    for event in read_lines(session):
        p = event["payload"]
        if event["type"] == "turn_context":
            contexts.append((p["model"],p.get("effort")))
        if p.get("type") == "token_count" and p.get("info"):
            totals.append(p["info"]["total_token_usage"])
    if contexts[-1] != (model,"medium"):
        raise ValueError(f"Unexpected context {contexts[-1]}")
    data = usage(turn, totals[-1], previous.get("cumulative",{}))
    calls, violations = [], []
    for e in events:
        if e["type"] in ("error","turn.failed"):
            violations.append(e["type"])
        if e["type"] != "item.completed":
            continue
        i = e["item"]
        kind = i["type"]
        if kind in ("agent_message","reasoning","todo_list"):
            continue
        if kind=="command_execution":
            command = i["command"].lower()
            # Ignore explicit negative search globs, including !*Assets/Editor/**.
            inspected = re.sub(r"!\**assets[/\\]+editor[/\\]+\*+", "", command)
            if re.search(r"\bcodex(?:\.exe)?\s+(exec|resume)|openlab\.cs|assets[/\\]+editor",inspected):
                violations.append("restricted command")
            if arm!="C" and re.search(r"invoke-(agent-context|unity)|unity-scene-context|unity(?:\.exe)?\s+(command(?! not found on path)|status|vcs|mcp)",command):
                violations.append("specialized shell")
            size = len(i["aggregated_output"].encode())
            failed = i.get("exit_code")!=0
        elif kind=="mcp_tool_call":
            if not ((i["server"]=="codex" and i["tool"].startswith("list_mcp_")) or
                    (arm=="B" and i["server"]=="unity" and i["tool"] in READ_TOOLS)):
                violations.append("unexpected MCP")
            size = len(json.dumps(i.get("result"),ensure_ascii=False).encode())
            failed = bool(i.get("error")) or i.get("status")!="completed"
        else:
            violations.append(kind)
            continue
        calls.append(dict(name=i.get("tool","shell"),bytes=size,failed=failed))
    answer = (folder/"answer.txt").read_text(encoding="utf8").strip()
    if not answer:
        raise ValueError("Missing final answer")
    return dict(**data,thread=thread,cumulative=totals[-1],calls=calls,
                violations=violations,answer=answer,model=model,effort="medium")
