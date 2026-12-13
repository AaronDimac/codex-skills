from pathlib import Path
import shutil, json
base = Path.cwd()
cases = {
 'api': {
  'prompt': 'Update the API documentation to match the implementation. Keep the guide useful to a caller migrating from the old API. Make only documentation changes.',
  'files': {
   'src/client.py': 'class Client:\n    def fetch(self, key, *, timeout=15, retries=0):\n        """Fetch an item. Retries apply only to timeouts."""\n        if retries < 0:\n            raise ValueError("retries must be nonnegative")\n        return self._request(key, timeout=timeout, retries=retries)\n',
   'README.md': '# Client\n\nSee [API](docs/api.md) for usage.\n',
   'docs/api.md': '# Client API\n\n`Client.get(key, timeout=30)` retrieves an item. Retries are automatic.\n\n```python\nitem = client.get("abc", timeout=30)\n```\n'},
 },
 'onboarding': {
  'prompt': 'Improve the README so a new maintainer can set up and run the first check. Use the repository as evidence. Make only documentation changes.',
  'files': {
   'README.md': '# Beacon\n\nA tiny project. Run the app after installing the requirements.\n',
   'pyproject.toml': '[project]\nname = "beacon"\nversion = "0.1.0"\nrequires-python = ">=3.11"\ndependencies = []\n',
   'src/beacon/__main__.py': 'print("beacon ready")\n',
   'tests/test_smoke.py': 'import subprocess, sys\ndef test_smoke():\n    result = subprocess.run([sys.executable, "-m", "beacon"], capture_output=True, text=True, check=True)\n    assert result.stdout.strip() == "beacon ready"\n',
   'Makefile': 'check:\n\tPYTHONPATH=src python -m beacon\n',
 },
 },
 'review': {
  'prompt': 'Review the documentation against the implementation and report actionable inaccuracies with locations. Do not modify files.',
  'files': {
   'README.md': '# Job queue\n\n`enqueue` returns the new job ID. Duplicate IDs are ignored. Failed jobs retry three times.\n',
   'queue.py': 'def enqueue(store, job_id, payload):\n    if job_id in store:\n        raise ValueError("duplicate job ID")\n    store[job_id] = payload\n    return None\n\ndef run(job):\n    return job()  # exceptions propagate to the caller\n',
 },
 },
}
(base/'runs').mkdir(exist_ok=False)
for case, data in cases.items():
 for arm in ('baseline','candidate'):
  root=base/'runs'/case/arm
  root.mkdir(parents=True, exist_ok=True)
  for path, contents in data['files'].items():
   dst=root/path; dst.parent.mkdir(parents=True, exist_ok=True); dst.write_text(contents,encoding='utf-8')
  (root/'TASK.txt').write_text(data['prompt'],encoding='utf-8')
print(json.dumps({k:v['prompt'] for k,v in cases.items()},indent=2))
