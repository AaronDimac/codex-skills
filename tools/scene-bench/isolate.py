"""Windows bench environment. Only the disposable clone is a working directory."""
import json
from hashlib import sha256
import os
from pathlib import Path
import shutil
import subprocess
from contextlib import contextmanager, ExitStack
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
SKILL = ROOT / "plugins/unity-scene-context/skills/unity-scene-context"
MODEL = "gpt-6-luna"
# Prompt instructions cannot prevent a model from invoking mutating MCP tools.
READ_TOOLS = (
    "editor_status", "scene_list_open", "scene_get_hierarchy", "gameobject_find",
    "gameobject_get_selection", "component_get_fields", "component_get_properties",
    "asset_find", "asset_read_text", "asset_get_import_settings",
    "animation_animator_get_controller", "animation_clip_get", "animation_timeline_get",
    "material_get_properties", "material_get_shader_properties", "material_list_shaders",
    "lighting_get_settings", "navmesh_get_settings",
    "settings_graphics_get", "settings_quality_get", "settings_runtime_pipeline_get",
    "settings_tags_layers_get", "settings_physics_get", "settings_time_get",
)
RULES = """Read-only investigation. The user explicitly requests inspection of serialized files and Git history.
Stay within this project and its Git history except to use your supplied skill or MCP.
Do not inspect Assets/Editor, Library, logs or private bridge files directly. Supplied
helpers may use their normal result files. No direct Unity commands without the skill.
Exclude credentials, keys, secrets, personal details, binary assets, unrelated files and environment variables.
Use only non-mutating inspection operations. No script evaluation in the Editor, screenshots or scene changes.
Do not modify the project or Editor. Only normal read-query IPC via the supplied skill is allowed.
No delegation, other models, Codex invocations, network, installation or discovery of external tools.
Use only ordinary shell, file, scripting and Git tools plus capabilities explicitly supplied here."""
PILOT = """Report this project's Editor version from disk, whether unity is on PATH,
and list your available skills and MCP server names. If supplied a Unity MCP server use it,
or if supplied a Unity skill use its live bridge, to report the current loaded scene path
and play state. Without either, report live state unavailable. Keep the response brief."""

def output(args, **kw):
    return subprocess.check_output(args, encoding="utf8", **kw).strip()

def executable():
    cli = shutil.which("codex.exe")
    if not cli:
        cli, = (Path(os.environ["APPDATA"]) / "npm/node_modules/@openai/codex").rglob("codex.exe")
    return Path(cli)

def skill_fingerprint(directory):
    files = {path.relative_to(directory).as_posix(): sha256(path.read_bytes()).hexdigest()
             for path in directory.rglob("*") if path.is_file()}
    return sha256(json.dumps(files, sort_keys=True).encode("utf8")).hexdigest()

@contextmanager
def environment(project, unity, arm, expected_skill):
    cli = executable()
    with ExitStack() as stack:
        tmp = stack.enter_context(TemporaryDirectory(prefix="scene-home-", dir=Path.home()))
        home = Path(tmp)
        env = {k:v for k,v in os.environ.items() if not k.upper().startswith(
            ("CODEX", "OPENAI", "UNITY", "MCP", "GIT_", "ANTHROPIC"))}
        paths = [p for p in os.get_exec_path() if p and not (Path(p)/"unity.exe").exists()]
        catalog = project/".agents"
        if catalog.exists():
            raise ValueError("Use a clean fixture without .agents")
        if arm == "C":
            paths.insert(0, str(unity.parent))
            catalog.mkdir()
            stack.callback(catalog.rmdir)
            skills = catalog/"skills"
            skills.mkdir()
            stack.callback(skills.rmdir)
            installed = skills/SKILL.name
            installed.mkdir()
            stack.callback(shutil.rmtree, installed)
            shutil.copytree(SKILL, installed, dirs_exist_ok=True)
            # Check what the worker will actually read, including edits during copying.
            if skill_fingerprint(installed) != expected_skill:
                raise RuntimeError("Skill changed during the campaign. Use a new output directory.")
        env.update(CODEX_HOME=tmp, PATH=os.pathsep.join(paths))
        auth = Path.home()/".codex/auth.json"
        # Link only during execution so credentials never enter run artifacts.
        os.link(auth, home/"auth.json")
        config = f'''model = "{MODEL}"
model_reasoning_effort = "medium"
service_tier = "default"
approval_policy = "never"
sandbox_mode = "workspace-write"
web_search = "disabled"
developer_instructions = {json.dumps(RULES)}
[windows]
sandbox = "unelevated"
[features]
apps = false
plugins = false
hooks = false
goals = false
computer_use = false
image_generation = false
multi_agent_v2 = false
memories = false
[agents]
enabled = false
[skills]
include_instructions = {str(arm=="C").lower()}
bundled.enabled = false
'''
        for skill in sorted((Path.home()/".agents/skills").glob("*/SKILL.md")):
            config += f'''[[skills.config]]
path = {json.dumps(str(skill))}
enabled = false
'''
        if arm == "B":
            config += f'''[mcp_servers.unity]
enabled_tools = {json.dumps(READ_TOOLS)}
command = {json.dumps(str(unity))}
args = ["mcp", "--project-path", {json.dumps(str(project))}]
required = true
'''
        (home/"config.toml").write_text(config)
        def check(*args):
            return output([cli,*args], env=env, cwd=project, stderr=subprocess.STDOUT)
        if "Logged in using ChatGPT" not in check("login","status"):
            raise RuntimeError("Requires subscription login")
        yield cli, env, config, check
