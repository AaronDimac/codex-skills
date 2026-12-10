"""Install the checksum-verified, pinned PowerShell into a CI temporary directory."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import tarfile
import urllib.request

version = json.loads(Path(__file__).with_name("toolchain.json").read_text())["powershellVersion"]
targets = {("Linux", "x86_64"): "linux-x64", ("Darwin", "arm64"): "osx-arm64"}
target = targets[(platform.system(), platform.machine())]
asset = f"powershell-{version}-{target}.tar.gz"
base = f"https://github.com/PowerShell/PowerShell/releases/download/v{version}"
temporary = Path(os.environ["RUNNER_TEMP"])
archive = temporary / asset
urllib.request.urlretrieve(f"{base}/{asset}", archive)
with urllib.request.urlopen(f"{base}/hashes.sha256") as response:
    data = response.read()
    hashes = data.decode("utf-16" if data.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8-sig")
matches = re.findall(rf"(?mi)^([a-f0-9]{{64}})\s+\*?{re.escape(asset)}\s*$", hashes)
with archive.open("rb") as downloaded:
    if len(matches) != 1 or hashlib.file_digest(downloaded, "sha256").hexdigest() != matches[0].lower():
        raise RuntimeError("PowerShell archive checksum mismatch")
destination = temporary / f"pwsh-{version}"
destination.mkdir()
with tarfile.open(archive) as package:
    package.extractall(destination, filter="data")
executable = destination / "pwsh"
executable.chmod(executable.stat().st_mode | 0o111)
with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as env:
    env.write(f"REGRESSION_PWSH={executable}\n")
with open(os.environ["GITHUB_PATH"], "a", encoding="utf-8") as path:
    path.write(f"{destination}\n")
