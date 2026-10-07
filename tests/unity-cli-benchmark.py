"""Manual Unity CLI transport benchmark. Never installs Pipeline or starts an Editor."""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import queue
import statistics
import subprocess
import threading
import time

DEADLINE = 10  # Same default process deadline as the shipped CLI adapter.
MAX_BYTES = 1048576  # Per stream, per launched process.
ENV = {**os.environ, "UNITY_NO_CLI_INVOKED_TELEMETRY": "1",
       "UNITY_NO_UPDATE_CHECK": "1", "UNITY_NO_CRASH_REPORT": "1"}


class Process:
    def __init__(self, cli, argv, cwd, deadline):
        self.deadline = deadline
        self.events = queue.Queue()
        self.frames = queue.Queue()
        self.proc = subprocess.Popen([cli, *argv], cwd=cwd, env=ENV,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE,
                                     creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        self.threads = []
        for stream, output in ((self.proc.stdout, self.frames), (self.proc.stderr, None)):
            thread = threading.Thread(target=self.read, args=(stream, output), daemon=True)
            thread.start()
            self.threads.append(thread)

    def read(self, stream, output):
        used = 0
        try:
            while True:
                line = stream.readline(MAX_BYTES + 1)
                if not line:
                    if output is not None:
                        output.put(None)
                    return
                used += len(line)
                if used > MAX_BYTES:
                    raise ValueError("CLI output byte budget exhausted")
                if output is not None:
                    output.put(line)
        except Exception as exc:
            self.events.put(exc)

    def check(self):
        if not self.events.empty():
            raise self.events.get()
        if time.perf_counter() >= self.deadline:
            raise TimeoutError("CLI sequence deadline exhausted")

    def line(self):
        while True:
            self.check()
            try:
                return self.frames.get(timeout=min(.05, max(.001, self.deadline - time.perf_counter())))
            except queue.Empty:
                pass

    def send(self, frame):
        self.check()
        self.proc.stdin.write(json.dumps(frame, separators=(",", ":")).encode() + b"\n")
        self.proc.stdin.flush()

    def wait(self):
        while self.proc.poll() is None or any(t.is_alive() for t in self.threads):
            self.check()
            time.sleep(.01)
        self.check()
        return self.proc.returncode

    def close(self):
        # Also runs on malformed JSON, correlation failure, timeout and Ctrl+C.
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.wait(timeout=2)
        for thread in self.threads:
            thread.join(timeout=2)
        for stream in (self.proc.stdin, self.proc.stdout, self.proc.stderr):
            stream.close()


def validate(envelope, code):
    if not isinstance(envelope, dict) or envelope.get("success") is not True or code != 0 or envelope.get("errors"):
        raise ValueError("CLI operation failed or incompatible envelope")
    if "data" not in envelope:
        raise ValueError("Missing CLI data")
    return envelope


def sequence(cli, cwd, commands, transport):
    start = time.perf_counter()
    deadline = start + DEADLINE
    responses = []
    if transport == "launches":
        for argv in commands:
            proc = Process(cli, argv, cwd, deadline)
            try:
                lines = []
                while (line := proc.line()) is not None:
                    lines.append(line)
                responses.append(validate(json.loads(b"".join(lines)), proc.wait()))
            finally:
                proc.close()
    else:
        proc = Process(cli, ["shell", "--protocol", "ndjson"], cwd, deadline)
        try:
            for index, argv in enumerate(commands):
                request_id = str(index)
                proc.send({"id": request_id, "argv": argv})
                frame = json.loads(proc.line())
                if frame.get("id") != request_id:
                    raise ValueError("Unexpected shell response ID")
                responses.append(validate(frame.get("envelope"), frame.get("exitCode")))
            proc.send({"type": "shutdown"})
            proc.proc.stdin.close()
            if proc.line() is not None:
                raise ValueError("Unexpected extra shell response")
            if proc.wait() != 0:
                raise ValueError("Shell shutdown failed")
        finally:
            proc.close()
    return (time.perf_counter() - start) * 1000, responses


def normalize(value):
    # Console sample age varies between observations; all other fields are compared.
    if isinstance(value, dict):
        return {k: normalize(v) for k, v in value.items() if k != "ageMs"}
    if isinstance(value, list):
        return [normalize(v) for v in value]
    return value


def benchmark(cli, cwd, commands):
    report = {}
    reference = None
    equivalent = True
    observed = {}
    for transport in ("launches", "shell"):
        durations, failures = [], []
        observed[transport] = 0
        for run in range(25):
            try:
                elapsed, responses = sequence(cli, cwd, commands, transport)
                normalized = normalize(responses)
                observed[transport] += 1
                if reference is None:
                    reference = normalized
                elif normalized != reference:
                    equivalent = False
                if run >= 5:
                    durations.append(elapsed)
            except (Exception,) as exc:
                failures.append({"phase": "warmup" if run < 5 else "measured", "run": run, "error": str(exc)})
        ordered = sorted(durations)
        report[transport] = {"warmups": 5, "measuredRuns": 20, "successfulMeasurements": len(durations),
                             "medianMs": statistics.median(durations) if durations else None,
                             "p95Ms": ordered[math.ceil(.95 * len(ordered)) - 1] if ordered else None,
                             "failures": failures}
    report["normalizedResponseEquivalence"] = equivalent and all(observed.values())
    report["normalization"] = "Ignore console sample ageMs only; compare every other response field."
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--project", type=Path)
    parser.add_argument("--editor", action="store_true")
    args = parser.parse_args()
    if not args.cli.is_absolute() or not args.cli.is_file():
        parser.error("--cli must be an existing absolute executable path")
    if args.editor and not args.project:
        parser.error("--editor requires an explicit --project")
    if args.project and (not args.project.is_absolute() or not all((args.project / p).is_dir() for p in ("Assets", "Packages", "ProjectSettings"))):
        parser.error("--project must be an absolute Unity project root")
    cwd = str(args.project or args.cli.parent)
    common = ["--format", "json", "--non-interactive"]
    discovery = [["commands", "--grep", pattern, *common] for pattern in ("^vcs(?: |$)", "^status$", "^command$")]
    result = {"discovery": benchmark(str(args.cli), cwd, discovery)}
    if args.editor:
        status = ["status", "--project-path", str(args.project), *common]
        _, responses = sequence(str(args.cli), cwd, [status], "launches")
        instances = [i for i in responses[0]["data"]["instances"] if Path(i.get("project", "")).resolve() == args.project.resolve()
                     and not i.get("vpId") and not any(s in i.get("role", "").lower() for s in ("virtual", "player"))]
        if len(instances) != 1 or instances[0].get("state") != "ready":
            raise ValueError("No unique ready main Editor for the explicit project; no Editor was launched")
        console = ["command", "console_status", "--project-path", str(args.project), "--caller", "plugin",
                   "--skill", "unity-cli-release-review", "--timeout", "10", *common]
        result["editor"] = benchmark(str(args.cli), cwd, [status, console])
    valid = all(r["normalizedResponseEquivalence"] and not r["launches"]["failures"] and not r["shell"]["failures"] for r in result.values())
    faster = valid and result["discovery"]["shell"]["medianMs"] < result["discovery"]["launches"]["medianMs"]
    result["recommendation"] = ("Shell merits a separate transport design review; keep shipped transport unchanged." if faster else
                                "Keep separate launches; equivalence, reliability or performance does not justify integration.")
    with args.cli.open("rb") as binary:
        result["binarySha256"] = hashlib.file_digest(binary, "sha256").hexdigest()
    result["sequenceDeadlineSeconds"] = DEADLINE
    result["streamLimitBytes"] = MAX_BYTES
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
