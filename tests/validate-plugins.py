"""Validate repository plugin packaging without installing plugins."""
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
marketplace = json.loads((root / '.agents/plugins/marketplace.json').read_text(encoding='utf-8'))
published = {p['name']: p for p in marketplace['plugins']}
assert (root / 'scripts/agent-platform.psm1').read_bytes() == (root / 'plugins/unity-scene-context/skills/unity-scene-context/scripts/agent-platform.psm1').read_bytes(), 'Platform payload copies have diverged'
for directory in (root / 'plugins').iterdir():
    if not directory.is_dir():
        continue
    manifest = json.loads((directory / '.codex-plugin/plugin.json').read_text(encoding='utf-8'))
    assert manifest['name'] == directory.name
    assert re.fullmatch(r'[a-z0-9]+(?:-[a-z0-9]+)*', directory.name)
    assert re.fullmatch(r'\d+\.\d+\.\d+', manifest['version'])
    assert directory.name in published, f'{directory.name} absent from marketplace'
    assert published[directory.name]['source']['path'] == f'./plugins/{directory.name}'
    capabilities = manifest['interface']['capabilities']
    assert isinstance(capabilities, list) and capabilities
    assert len(capabilities) == len(set(capabilities))
    assert set(capabilities) <= {'Read', 'Write'}
    descriptor_path = directory / 'installation.json'
    if descriptor_path.exists():
        descriptor = json.loads(descriptor_path.read_text(encoding='utf-8'))
        assert descriptor['schemaVersion'] == 1
        platforms = descriptor['platforms']
        assert isinstance(platforms, list) and platforms
        assert len(platforms) == len(set(platforms))
        assert set(platforms) <= {'windows-x64', 'linux-x64', 'osx-arm64'}
        assert re.fullmatch(r'\d+\.\d+(?:\.\d+)?', descriptor['minimumPowerShellVersion'])
        setup = descriptor.get('projectSetup')
        if setup:
            assert setup['kind'] == 'unity'
            for key in ('script', 'exporterSource', 'dependencyContract'):
                target = (directory / setup[key]).resolve()
                assert target.is_relative_to(directory.resolve()), f'{key} escapes plugin'
                assert target.exists(), target
            contract = json.loads((directory / setup['dependencyContract']).read_text(encoding='utf-8'))
            pipeline = contract.get('pipelineInstallation', {})
            if 'recommendedVersion' in pipeline:
                assert pipeline['recommendedVersion'] in pipeline['testedVersions']
                assert pipeline['versionPolicy'] == 'reviewed-stable-target'
                assert re.fullmatch(r'\d+\.\d+\.\d+', pipeline['recommendedVersion'])
                assert re.fullmatch(r'\d+\.\d+\.\d+', contract['requiredVersion'])
            assert (directory / 'skills' / setup['skill'] / 'SKILL.md').is_file()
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
