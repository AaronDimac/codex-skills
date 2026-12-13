from pathlib import Path
base=Path('runs/audit')
files={
'README.md':'# Log export\n\nUse [the export guide](docs/export.md) or [configuration reference](docs/settings.md).\n',
'docs/export.md':'# Export logs\n\nRun `python export.py --source input.log --out report.txt`. Export overwrites existing files automatically and includes timestamps by default. You can always retry safely after a partial failure.\n',
'docs/configuration.md':'# Configuration\n\nTimestamps are enabled by default. Files are replaced without asking. See [export](export.md).\n',
'export.py':'''import argparse\nfrom pathlib import Path\n\ndef export(source, out, timestamps=False, force=False):\n    output = Path(out)\n    if output.exists() and not force:\n        raise FileExistsError(out)\n    lines = Path(source).read_text().splitlines()\n    output.write_text("\\n".join(("[time] " if timestamps else "") + line for line in lines))\n\nif __name__ == "__main__":\n    p = argparse.ArgumentParser()\n    p.add_argument("--source", required=True)\n    p.add_argument("--output", required=True)\n    p.add_argument("--timestamps", action="store_true")\n    p.add_argument("--force", action="store_true")\n    a = p.parse_args()\n    export(a.source, a.output, a.timestamps, a.force)\n''',
}
base.parent.mkdir(exist_ok=False)
for arm in ('baseline','candidate'):
 root=base/arm
 for name,content in files.items():
  path=root/name; path.parent.mkdir(parents=True,exist_ok=True); path.write_text(content,encoding='utf8')
