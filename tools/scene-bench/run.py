"""Sequential, checkpointed local Codex CLI campaign."""
import argparse
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from time import monotonic

from isolate import environment, executable, output, skill_fingerprint, MODEL, PILOT, READ_TOOLS, SKILL
from metrics import collect

HERE = Path(__file__).parent
FORMAT = " Give only the requested values in order separated by |, with no units, labels or markdown."

def save(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data,indent=2),encoding="utf8")
    temp.replace(path)

def now():
    return datetime.now(timezone.utc).isoformat()

def harness_fingerprints(directory=HERE):
    return {name:sha256((directory/name).read_bytes()).hexdigest()
            for name in ("run.py","isolate.py","metrics.py","report.py")}

def validate_task_ids(tasks):
    # Run directories share a case-insensitive namespace on Windows.
    seen = set()
    for task in tasks:
        name = task.get("id")
        if not isinstance(name, str) or not name.replace("-", "").isalnum():
            raise ValueError("Use alphanumeric or hyphenated task IDs")
        key = name.casefold()
        if key == "pilot":
            raise ValueError("The task ID 'pilot' is reserved for preflight runs")
        if key in seen:
            raise ValueError(f"Duplicate task ID: {name}")
        seen.add(key)

def load_suite(path):
    tasks = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(tasks, list) or not tasks or not all(isinstance(t, dict) for t in tasks):
        raise ValueError("Provide a nonempty array of benchmark tasks")
    validate_task_ids(tasks)
    for task in tasks:
        if not isinstance(task.get("category"), str) or not task["category"].strip():
            raise ValueError(f"Missing category for {task['id']}")
        if any(type(task.get(key, False)) is not bool for key in ("holdout", "capability")):
            raise ValueError("Use JSON booleans for holdout and capability")
        turns = task.get("turns")
        if not isinstance(turns, list) or not turns:
            raise ValueError(f"Missing turns for {task['id']}")
        for turn in turns:
            if (not isinstance(turn, list) or len(turn) != 2 or
                    not isinstance(turn[0], str) or not turn[0].strip() or
                    (turn[1] is not None and (not isinstance(turn[1], str) or not turn[1].strip()))):
                raise ValueError(f"Expected a question and answer string or null for {task['id']}")
    return tasks

def index_fingerprint(project):
    # Include the entire repository even when Unity is in a subdirectory.
    # Hash staged entries, excluding volatile filesystem metadata in .git/index.
    entries = subprocess.check_output(
        ["git","ls-files","--stage","--full-name","-z","--",":/"],cwd=project)
    return sha256(entries).hexdigest()

def snapshot(project):
    ready = json.loads((project/"Library/AgentContext/exporter-ready.json").read_text())
    if (Path(ready["projectPath"]) != project or any(ready[k] for k in
            ("isCompiling","isUpdating","isPlaying","isProcessingRequest")) or
            abs((datetime.now(timezone.utc)-datetime.fromisoformat(ready["heartbeatAtUtc"])).total_seconds())>25):
        raise RuntimeError("Editor unavailable, busy or stale")
    digest = sha256()
    for sub in ("Assets","Packages","ProjectSettings"):
        for path in sorted((project/sub).rglob("*")):
            if path.is_file():
                digest.update(str(path.relative_to(project)).encode())
                digest.update(path.read_bytes())
    return dict(head=output(["git","rev-parse","HEAD"],cwd=project),files=digest.hexdigest(),
                index=index_fingerprint(project),
                editor=ready["unityVersion"],pid=ready["editorProcessId"],session=ready["editorSessionId"])

def execute(cli, env, args, prompt, folder, previous, arm):
    folder.mkdir()
    cmd = [cli,"exec"]
    if previous:
        cmd += ["resume"]
    cmd += ["--strict-config","--ignore-rules","--json","-o",folder/"answer.txt"]
    if previous:
        cmd.append(previous["thread"])
    cmd.append(prompt)
    row = dict(start=now(),prompt=prompt,exit=None,timeout=False,valid=False)
    start = monotonic()
    save(folder/"turn.json",row)
    try:
        with (folder/"events.jsonl").open("wb") as out,(folder/"stderr.txt").open("wb") as err:
            with subprocess.Popen(cmd,cwd=args.project,env=env,stdin=subprocess.DEVNULL,stdout=out,stderr=err) as proc:
                try:
                    row["exit"] = proc.wait(timeout=args.timeout)
                except (subprocess.TimeoutExpired,KeyboardInterrupt) as exc:
                    row["timeout"] = isinstance(exc,subprocess.TimeoutExpired)
                    subprocess.run(["taskkill","/PID",str(proc.pid),"/T","/F"],check=False)
                    row["exit"] = proc.wait()
                    raise
        row.update(collect(folder,env["CODEX_HOME"],arm,previous,MODEL))
        row["valid"] = row["exit"]==0 and not row["violations"]
    except Exception as exc:
        row["error"] = str(exc)
    finally:
        row.update(end=now(),seconds=round(monotonic()-start,2))
        save(folder/"turn.json",row)
    return row

def run(args, task, arm, index, manifest):
    name = f"{task['id']}-{index}-{arm}"
    folder = args.out/name
    if (folder/"result.json").exists():
        old = json.loads((folder/"result.json").read_text())
        if not old["valid"]:
            raise RuntimeError(f"Inspect invalid {name} before retry")
        return 0
    start = monotonic()
    rows = []
    with environment(args.project,args.unity,arm,manifest["skill"]) as (cli,env,config,check):
        folder.mkdir()
        (folder/"config.toml").write_text(config)
        version = check("--version")
        if version != args.version:
            raise RuntimeError("Codex version drift")
        catalog = check("debug","prompt-input","preflight")
        servers = check("mcp","list")
        if arm=="B":
            server = json.loads(check("mcp","get","unity","--json"))
            if (server["enabled_tools"] != list(READ_TOOLS) or
                    server["transport"]["args"] != ["mcp","--project-path",str(args.project)]):
                raise RuntimeError("Unexpected MCP tools or project")
        (folder/"servers.txt").write_text(servers)
        if (("unity-scene-context" in catalog)!=(arm=="C") or
            ("No MCP servers configured" in servers)!=(arm!="B") or
            (arm=="B" and (str(args.unity) not in servers or len(servers.splitlines())!=2)) or
            any(s in catalog for s in ("PONYTAIL","documentation/SKILL.md"))):
            raise RuntimeError("Unexpected injected context")
        setup = round(monotonic()-start,2)
        for n,(question,expected) in enumerate(task["turns"]):
            prompt = question+FORMAT if expected else question
            row = execute(cli,env,args,prompt,folder/str(n),rows[-1] if rows else {},arm)
            rows.append(row)
            if not row["valid"]:
                break
            if expected:
                fields = expected.split("|")
                got = [v.strip() for v in row["answer"].split("|")]
                row["accuracy"] = sum(a==b for a,b in zip(got,fields))/max(len(got),len(fields))
                row["correct"] = fields==got
            else:
                row["correct"] = None
    result = dict(id=name,arm=arm,task=task["id"],category=task["category"],repeat=index,
                  version=version,setup=setup,turns=rows,valid=False,
                  tokens=sum(r.get("tokens",0) for r in rows))
    try:
        result["fixture_verified"] = snapshot(args.project)==manifest["fixture"]
        result["valid"] = result["fixture_verified"] and all(r["valid"] for r in rows)
    except (RuntimeError, OSError, ValueError) as exc:
        result["fixture_error"] = str(exc)
    save(folder/"result.json",result)
    print(name,result["valid"],result["tokens"],flush=True)
    if not result["valid"]:
        raise RuntimeError(f"Invalid attempt {name}. Inspect logs before continuing.")
    return result["tokens"]

def main():
    parser = argparse.ArgumentParser()
    for key in ("project","unity","out"):
        parser.add_argument("--"+key,required=True,type=Path)
    parser.add_argument("--suite",type=Path,default=HERE/"tasks.json")
    parser.add_argument("--instructions-sha256",help="Reviewed digest of the common repository AGENTS.md")
    parser.add_argument("--arms",default="ABC")
    parser.add_argument("--tasks",nargs="+")
    parser.add_argument("--category")
    parser.add_argument("--phase",choices=["pilot","main","holdout"],default="pilot")
    parser.add_argument("--repeat",type=int,default=1)
    parser.add_argument("--timeout",type=int,default=200)
    parser.add_argument("--budget",type=int,required=True)
    parser.add_argument("--max-runs",type=int,default=40)
    args = parser.parse_args()
    args.project,args.unity,args.out = (p.resolve() for p in (args.project,args.unity,args.out))
    if not args.arms or any(c not in "ABC" for c in args.arms):
        parser.error("Use arms A, B or C")
    instructions = None
    for base in (args.project,*args.project.parents):
        if (base/".codex").exists() or (base/".agents").exists() or (base/"AGENTS.override.md").exists():
            parser.error("Use a clean isolated project without inherited configuration")
        if (base/"AGENTS.md").exists():
            if instructions or not (base/".git").exists():
                parser.error("Only a reviewed root AGENTS.md is supported")
            instructions = sha256((base/"AGENTS.md").read_bytes()).hexdigest()
        if (base/".git").exists():
            if args.out.is_relative_to(base) or args.suite.resolve().is_relative_to(base):
                parser.error("Keep the suite and results outside the fixture repository")
            break
    else:
        parser.error("Expected a disposable Git checkout")
    if instructions != args.instructions_sha256:
        parser.error("Review repository instructions and supply the matching SHA-256")
    try:
        tasks = load_suite(args.suite)
    except ValueError as exc:
        parser.error(str(exc))
    cli = executable()
    args.version = output([cli,"--version"])
    models = json.loads(output([cli,"debug","models"]))["models"]
    if not any(m["slug"]==MODEL and any(level["effort"]=="medium" for level in m["supported_reasoning_levels"]) for m in models):
        parser.error("Required model or effort unavailable")
    fixture = snapshot(args.project)
    contract = json.loads((SKILL/"references/unity-cli-dependency.json").read_text())
    pipeline = json.loads((args.project/"Packages/packages-lock.json").read_text())["dependencies"]["com.unity.pipeline"]
    if (output([args.unity,"--version"])!=contract["requiredVersion"] or pipeline["source"]!="registry"
            or pipeline["version"]!=contract["pipelineInstallation"]["recommendedVersion"]):
        parser.error("Dependency mismatch")
    manifest = dict(fixture=fixture,suite=tasks,skill=skill_fingerprint(SKILL),contract=contract,instructions=instructions,
                    codex=args.version,codex_sha256=sha256(cli.read_bytes()).hexdigest(),
                    binary=sha256(args.unity.read_bytes()).hexdigest(),model=MODEL,effort="medium",
                    tier="default",harness=harness_fingerprints())
    args.out.mkdir(parents=True,exist_ok=True)
    path = args.out/"manifest.json"
    if path.exists() and json.loads(path.read_text())!=manifest:
        parser.error("Fixture or version drift. Choose a new output directory.")
    save(path,manifest)
    if args.phase=="pilot":
        tasks = [dict(id="pilot",category="pilot",turns=[[PILOT,None]])]
    else:
        if not (args.out/"pilots-reviewed").exists() or not all(
                json.loads((args.out/f"pilot-1-{arm}/result.json").read_text())["valid"] for arm in "ABC"):
            parser.error("Review all pilot answers, commands and usage first")
        tasks = [t for t in tasks if t.get("holdout",False)==(args.phase=="holdout")]
    spent = sum(json.loads(p.read_text())["tokens"] for p in args.out.glob("*/result.json"))
    count = 0
    for index in range(1,args.repeat+1):
        for n,task in enumerate(tasks):
            if args.tasks and task["id"] not in args.tasks or args.category and args.category!=task["category"]:
                continue
            offset = (n+index-1)%len(args.arms)
            for arm in args.arms[offset:]+args.arms[:offset]:
                if spent>=args.budget or count>=args.max_runs:
                    return
                cost = run(args,task,arm,index,manifest)
                spent += cost
                count += int(cost>0)

if __name__=="__main__":
    main()
