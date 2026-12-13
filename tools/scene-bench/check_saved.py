"""Private, offline saved-asset checks. No model, server, Editor or project writes."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
from time import monotonic

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT/"plugins/unity-scene-context/skills/unity-scene-context/scripts/invoke-unity-asset-context.ps1"
HEADER = re.compile(r"^--- !u!(\d+) &(-?\d+)( stripped)?\n(\w+):", re.M)
FIELD = re.compile(r"^  (m_GameObject|m_Father|m_Script|m_SourcePrefab|m_IsActive|m_Enabled): (.+)$", re.M)

def expected(raw):
    """Read only Unity document headers, scalar flags and inline object references."""
    data = raw.decode("utf-8-sig").replace("\r\n","\n")
    headers = list(HEADER.finditer(data))
    if not headers or len(headers)!=len(re.findall(r"^--- !u!",data,re.M)):
        raise ValueError("Unsupported document headers")
    classes = Counter()
    samples = {}
    seen = set()
    for i,match in enumerate(headers):
        class_id, ident, stripped, name = match.groups()
        if ident in seen:
            raise ValueError("Ambiguous fileID")
        seen.add(ident)
        classes[name] += 1
        body = data[match.end():headers[i+1].start() if i+1<len(headers) else len(data)]
        fields = {}
        for key,value in FIELD.findall(body):
            if value in ("0","1"):
                fields[key] = {"value":int(value)}
            elif value.startswith("{fileID:"):
                fields[key] = dict(re.findall(r"(fileID|guid): ([-\da-fA-F]+)",value))
                if fields[key].get("guid")=="0"*32:
                    del fields[key]["guid"]
        # Keep one record for each distinct case, including inactive and disabled.
        case = (name,bool(stripped),fields.get("m_Enabled",{}).get("value"),
                fields.get("m_IsActive",{}).get("value"))
        if case not in samples and len(samples)<20:
            samples[case] = (ident,class_id,fields)
    return classes,list(samples.values())

def inspect(project,asset,revision):
    start = monotonic()
    cmd = ["pwsh","-NoProfile","-File",str(HELPER),"-UnityProjectRoot",str(project),
           "-AssetPath",asset,"-MaxOutputBytes","65536"]
    if revision:
        raw = git(project,"show",f"{revision}:./{asset}")
        cmd.extend(["-Source","Revision","-Revision",revision])
    else:
        raw = (project/asset).read_bytes()
    counts,samples = expected(raw)
    query = dict(identities=[ident for ident,_,_ in samples],
                 fieldPaths=sorted({key for _,_,fields in samples for key in fields}))
    output = subprocess.check_output(cmd+["-QueryJson",json.dumps(query)],stderr=subprocess.PIPE,timeout=90)
    result = json.loads(output.decode("utf-8-sig"))
    groups = {g["object"]["fileID"]:g for g in result["groups"]}
    checks = dict(complete=result["success"] and result["coverage"]=="complete",
                  sha256=result.get("source",{}).get("sha256")==sha256(raw).hexdigest(),
                  classes={c["class"]:c["count"] for c in result.get("counts",[])}==counts,
                  selection=set(groups)==set(query["identities"]))
    for ident,class_id,fields in samples:
        group = groups.get(ident,{})
        checks[f"{ident}.class"] = str(group.get("object",{}).get("classId"))==class_id
        props = {p["property"]:p["data"] for p in group.get("properties",[])}
        for field,want in fields.items():
            checks[f"{ident}.{field}"] = all(props.get(field,{}).get(k)==v for k,v in want.items())
    return dict(asset=asset,revision=revision,source_bytes=len(raw),output_bytes=len(output),
                seconds=round(monotonic()-start,3),checks=checks,errors=result.get("errors",[]))

def git(project,*args):
    return subprocess.check_output(["git","--no-optional-locks","-C",project,*args],stderr=subprocess.PIPE)

def state(project):
    return [sha256(git(project,*args)).hexdigest() for args in (
        ["rev-parse","HEAD"],["status","--porcelain=v1","-uall"],
        ["diff","--no-ext-diff","--binary"],["diff","--cached","--no-ext-diff","--binary"])]

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("project",type=Path)
    parser.add_argument("out",type=Path)
    parser.add_argument("assets",nargs="+")
    parser.add_argument("--sample",action="store_true")
    args = parser.parse_args()
    project = args.project.resolve()
    repo = Path(git(project,"rev-parse","--show-toplevel").decode().strip()).resolve()
    if args.out.resolve().is_relative_to(repo) or args.out.exists():
        parser.error("Use a new private output file outside the tested repository")
    jobs = []
    for asset in args.assets:
        path = (project/asset).resolve()
        if not path.is_relative_to(project/"Assets") or not path.is_file():
            parser.error("Expected project-relative asset paths")
        jobs.append((path.relative_to(project).as_posix(),None))
    before = state(project)
    if args.sample:
        for suffix in (".prefab",".asset"):
            paths = []
            for path in (project/"Assets").rglob("*"+suffix):
                if not path.resolve().is_relative_to(project/"Assets") or path.stat().st_size>4_194_304:
                    continue
                with path.open("rb") as stream:
                    if b"%YAML" in stream.read(12):
                        paths.append(path)
            paths.sort(key=lambda p:(p.stat().st_size,p.as_posix()))
            if paths:
                jobs.extend((p.relative_to(project).as_posix(),None) for p in
                            dict.fromkeys([paths[0],paths[len(paths)//2],paths[-1]]))
        for asset,_ in jobs[:len(args.assets)]:
            revisions = git(project,"log","-2","--format=%H","--",asset).decode().splitlines()
            jobs.extend((asset,rev) for rev in revisions)
    results = []
    for asset,revision in jobs:
        try:
            results.append(inspect(project,asset,revision))
        except (ValueError,KeyError,subprocess.SubprocessError,OSError) as exc:
            results.append(dict(asset=asset,revision=revision,error=str(exc),checks={"execution":False}))
    unchanged = before==state(project)
    with args.out.open("x",encoding="utf8") as file:
        json.dump(dict(before=before,unchanged=unchanged,results=results),file,indent=2)
    passed = all(all(r["checks"].values()) for r in results)
    print("Repository unchanged:",unchanged,"All saved checks passed:",passed)
    return 0 if unchanged and passed else 1

if __name__=="__main__":
    raise SystemExit(main())
