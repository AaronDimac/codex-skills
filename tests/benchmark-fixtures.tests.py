import subprocess
import sys
import tempfile
from pathlib import Path

evidence = Path(__file__).resolve().parent.parent / "docs/benchmarks/evidence"
scripts = ["documentation-prompt-fixtures.py", "documentation-audit-fixtures.py", "windows-wizard-prompt-fixtures.py"]
for script in scripts:
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary)
        result = subprocess.run([sys.executable, str(evidence / script)], cwd=root, capture_output=True)
        assert result.returncode == 0, script
        files = {path: path.read_bytes() for path in (root / "runs").rglob("*") if path.is_file()}
        assert files, script
        result = subprocess.run([sys.executable, str(evidence / script)], cwd=root, capture_output=True)
        assert result.returncode != 0, script
        assert {path: path.read_bytes() for path in (root / "runs").rglob("*") if path.is_file()} == files, script
print("Benchmark fixture overwrite checks passed.")
