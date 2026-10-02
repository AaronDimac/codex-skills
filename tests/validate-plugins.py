"""Validate repository plugin packaging without installing plugins."""
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
marketplace = json.loads((root / '.agents/plugins/marketplace.json').read_text(encoding='utf-8'))
published = {p['name']: p for p in marketplace['plugins']}
for directory in (root / 'plugins').iterdir():
    if not directory.is_dir():
        continue
    manifest = json.loads((directory / '.codex-plugin/plugin.json').read_text(encoding='utf-8'))
    assert manifest['name'] == directory.name
    assert re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*', directory.name)
    assert re.fullmatch(r'\d+\.\d+\.\d+', manifest['version'])
    assert directory.name in published, f'{directory.name} absent from marketplace'
    assert published[directory.name]['source']['path'] == f'./plugins/{directory.name}'
    assert manifest['interface']['capabilities'] == ['Read']
    skills = directory / manifest['skills']
    assert skills.is_dir()
    for skill in skills.iterdir():
        assert (skill / 'SKILL.md').is_file()
        text = (skill / 'SKILL.md').read_text(encoding='utf-8')
        assert text.startswith('---\n') and f'\nname: {skill.name}\n' in text
        for target in re.findall(r'\]\((references/[^)#]+)', text):
            assert (skill / target).is_file(), target
        assert 'allow_implicit_invocation: true' in (skill / 'agents/openai.yaml').read_text(encoding='utf-8')
print(f'Plugin packaging valid ({len(published)} published plugin).')
