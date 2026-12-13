import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from metrics import usage
from report import aggregate, comparison_identity, paired_controls
from run import harness_fingerprints, index_fingerprint, load_suite, run, validate_task_ids
from inventory import validate_inventory
from isolate import READ_TOOLS, skill_fingerprint
from check_saved import expected

def counters(n):
    return dict(input_tokens=n*100,cached_input_tokens=n*40,output_tokens=n*12,
                reasoning_output_tokens=n*7,total_tokens=n*112)

class Checks(unittest.TestCase):
    def test_suite_rejected_before_spending_on_invalid_turns(self):
        with TemporaryDirectory() as folder:
            path = Path(folder)/"tasks.json"
            task = dict(id="sample",category="scene",turns=[["What changed?",None]])
            for changes in ({"turns":[]},{"turns":[["question"]]},{"holdout":"false"},{"turns":[["q",""]]}):
                path.write_text(json.dumps([dict(task,**changes)]))
                with self.assertRaises(ValueError):
                    load_suite(path)
            path.write_text(json.dumps([task]),encoding="utf-8-sig")
            self.assertEqual(load_suite(path),[task])

    def test_nested_project_cannot_expose_answers_or_results(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            repo = root/"repo"
            project = repo/"Game"
            project.mkdir(parents=True)
            (repo/".git").mkdir()
            for suite,out in ((repo/"suite.json",root/"out"),(root/"suite.json",repo/"out")):
                result = subprocess.run([sys.executable,"-B",Path(__file__).with_name("run.py"),
                                         "--suite",suite,"--project",project,"--out",out,
                                         "--unity",root/"unity.exe","--budget","0"],
                                        capture_output=True,text=True)
                self.assertEqual(result.returncode,2)
                self.assertIn("outside the fixture repository",result.stderr)
                self.assertFalse(out.exists())

    def test_special_trials_stay_out_of_common_and_workflow_totals(self):
        rows = []
        for task, flags in (("basic",{}), ("editor",{"capability":True}),
                            ("unseen",{"holdout":True}), ("session",{})):
            for arm in "ABC":
                turns = [dict(correct=True,accuracy=1,seconds=1)] * (2 if task=="session" else 1)
                rows.append(dict(arm=arm,task=task,category="hierarchy",repeat=1,
                                 valid=True,tokens=100,setup=0,turns=turns,**flags))
        report = aggregate(rows)
        self.assertEqual(set(report),{"common","hierarchy","live","transfer","retained"})
        for group in report.values():
            self.assertEqual(group["C"]["n"],1)

    def test_skill_drift_stops_before_worker_and_cleans_up(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            skill = root/"skill"
            skill.mkdir()
            (skill/"SKILL.md").write_text("original")
            manifest = {"skill":skill_fingerprint(skill)}
            (skill/"SKILL.md").write_text("changed between attempts")
            args = SimpleNamespace(project=root/"Game", unity=root/"unity.exe", out=root)
            args.project.mkdir()
            with patch("isolate.SKILL",skill), patch("isolate.executable"), patch.object(Path,"home",return_value=root), \
                    patch("isolate.os.link") as login, patch("run.execute") as execute:
                with self.assertRaisesRegex(RuntimeError,"Skill changed"):
                    run(args,{"id":"scene"},"C",2,manifest)
                login.assert_not_called()
                execute.assert_not_called()
            self.assertFalse((args.project/".agents").exists())
            self.assertFalse((root/"scene-2-C").exists())
            self.assertFalse(list(root.glob("scene-home-*")))

    def test_skill_fingerprint_tracks_relative_paths_and_contents(self):
        with TemporaryDirectory() as folder:
            first, second = Path(folder)/"first", Path(folder)/"second"
            for root in (first, second):
                (root/"scripts").mkdir(parents=True)
                (root/"scripts/helper.ps1").write_bytes(b"original")
            original = skill_fingerprint(first)
            self.assertEqual(original, skill_fingerprint(second))
            helper = second/"scripts/helper.ps1"
            moved = helper.rename(second/"helper.ps1")
            self.assertNotEqual(original, skill_fingerprint(second))
            moved.rename(helper)
            helper.write_bytes(b"updated")
            self.assertNotEqual(original, skill_fingerprint(second))

    def test_task_ids_cannot_collide_with_run_directories(self):
        for name in ("pilot", "Pilot", "PILOT"):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "reserved"):
                validate_task_ids([{"id": name}])
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            validate_task_ids([{"id": "scene"}, {"id": "Scene"}])
        validate_task_ids([{"id": "pilot-study"}, {"id": "scene"}])

    def test_staging_without_changing_worktree(self):
        with TemporaryDirectory() as folder:
            repo = Path(folder)
            project = repo/"Game"
            project.mkdir()
            subprocess.run(["git","init","-q"],cwd=repo,check=True)
            for path in (project/"Scene.unity",repo/"root.txt"):
                path.write_bytes(b"fixture")
                before = index_fingerprint(project)
                subprocess.run(["git","add","--",path.name],cwd=path.parent,check=True)
                self.assertNotEqual(index_fingerprint(project),before)
                self.assertEqual(index_fingerprint(project),index_fingerprint(repo))

    def test_harness_changes_break_pairing(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            for name in ("run.py","isolate.py","metrics.py","report.py"):
                (root/name).write_bytes(b"original")
            manifest = dict(suite=[],fixture={"index":"same"},model="test",effort="medium",
                            tier="default",binary="cli",codex_sha256="codex",instructions=None,
                            harness=harness_fingerprints(root))
            original = comparison_identity(manifest)
            for path in root.iterdir():
                with self.subTest(module=path.name):
                    path.write_bytes(b"changed")
                    updated = dict(manifest,harness=harness_fingerprints(root))
                    self.assertNotEqual(original,comparison_identity(updated))
                    path.write_bytes(b"original")
            with self.assertRaises(ValueError):
                comparison_identity(dict(manifest,fixture={}))
            with self.assertRaises(ValueError):
                comparison_identity(dict(manifest,harness=None))

    def test_control_reuse(self):
        rows = [dict(arm=a,task="scene",repeat=2) for a in "ABC"]
        base = {"scene-2-"+r["arm"]:r for r in rows}
        self.assertEqual(paired_controls(base, rows[2:]),rows[:2])
        self.assertEqual(paired_controls(base, rows),[])
        with self.assertRaises(ValueError):
            paired_controls({}, rows[2:])
        with self.assertRaises(ValueError):
            paired_controls(base, rows[1:])

    def test_mcp_tools(self):
        validate_inventory({"tools":list(READ_TOOLS)})
        with self.assertRaisesRegex(ValueError,"scene_list_open"):
            validate_inventory({"tools":[t for t in READ_TOOLS if t!="scene_list_open"]})
        self.assertIn("scene_list_open",READ_TOOLS)
        self.assertTrue(set(READ_TOOLS).isdisjoint({"editor_save_all","editor_playmode_start",
                        "scene_save","gameobject_create","script_eval","capture_editor_window"}))

    def test_independent_reference_check(self):
        raw = b"--- !u!114 &-2\r\nMonoBehaviour:\r\n  m_Enabled: 0\r\n  m_Script: {fileID: 11500000, guid: 0000000000000000e000000000000000, type: 3}\r\n"
        counts, samples = expected(raw)
        self.assertEqual(counts,{"MonoBehaviour":1})
        self.assertEqual(samples,[("-2","114",{"m_Enabled":{"value":0},
            "m_Script":{"fileID":"11500000","guid":"0000000000000000e000000000000000"}})])
        with self.assertRaises(ValueError):
            expected(raw+raw)

    def test_usage(self):
        for turn in (counters(2),counters(3)):
            delta = usage(turn,counters(3),counters(1))
            self.assertEqual((delta["tokens"],delta["uncached"]),(224,120))
        for bad in (counters(0),dict(counters(2),cached_input_tokens=800)):
            with self.assertRaises(ValueError):
                usage(bad,bad,counters(1))

    def test_cost_of_failure(self):
        rows = [dict(arm=a,task="example",category="scene",repeat=n,valid=True,
                     tokens=100 if a!="C" else 80,setup=1,
                     turns=[dict(correct=n==1,accuracy=1/n,seconds=2)])
                for n in (1,2) for a in "ABC"]
        self.assertFalse(aggregate(rows[:-1]))
        group = aggregate(rows)["common"]
        self.assertEqual(group["C"]["per_success"],160)
        self.assertEqual(group["A"]["saving_percent_C"],20)

    def test_suite(self):
        suite = load_suite(Path(__file__).with_name("tasks.json"))
        self.assertTrue(any(t.get("holdout") for t in suite))
        for task in suite:
            for prompt,answer in task["turns"]:
                self.assertNotIn(answer,prompt)

if __name__=="__main__":
    unittest.main()
