"""Exercise the CI bootstrap without network access or an installed Unix shell."""
import hashlib
import io
import json
import os
from pathlib import Path
import runpy
import tarfile
import tempfile
import unittest
from unittest.mock import patch


BOOTSTRAP = Path(__file__).with_name("bootstrap-powershell.py")
VERSION = json.loads(BOOTSTRAP.with_name("toolchain.json").read_text())["powershellVersion"]
TARGETS = (("Linux", "x86_64", "linux-x64"), ("Darwin", "arm64", "osx-arm64"))


class BootstrapTests(unittest.TestCase):
    def run_bootstrap(self, system, machine, target, encode, error=None):
        with tempfile.TemporaryDirectory(prefix="bootstrap fixture ") as directory:
            root = Path(directory)
            asset = f"powershell-{VERSION}-{target}.tar.gz"
            base = f"https://github.com/PowerShell/PowerShell/releases/download/v{VERSION}"
            payload = b"fixture executable"
            buffer = io.BytesIO()
            with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
                entry = tarfile.TarInfo("pwsh")
                entry.size = len(payload)
                archive.addfile(entry, io.BytesIO(payload))
            archive_bytes = buffer.getvalue()
            checksum = hashlib.sha256(archive_bytes).hexdigest()
            line = f"{checksum} *{asset}\r\n"
            env_file, path_file = root / "github-env", root / "github-path"
            env_file.write_bytes(b"existing-env\n")
            path_file.write_bytes(b"existing-path\n")

            def download(url, filename):
                self.assertEqual(url, f"{base}/{asset}")
                Path(filename).write_bytes(archive_bytes)

            with (
                patch.dict(os.environ, {"RUNNER_TEMP": directory, "GITHUB_ENV": str(env_file),
                                        "GITHUB_PATH": str(path_file)}),
                patch("platform.system", return_value=system),
                patch("platform.machine", return_value=machine),
                patch("urllib.request.urlretrieve", side_effect=download),
                patch("urllib.request.urlopen", return_value=io.BytesIO(encode(line))) as response,
            ):
                if error:
                    with self.assertRaises(error):
                        runpy.run_path(str(BOOTSTRAP))
                else:
                    runpy.run_path(str(BOOTSTRAP))
                response.assert_called_once_with(f"{base}/hashes.sha256")

            destination = root / f"pwsh-{VERSION}"
            if error:
                self.assertFalse(destination.exists())
                self.assertEqual(env_file.read_bytes(), b"existing-env\n")
                self.assertEqual(path_file.read_bytes(), b"existing-path\n")
            else:
                executable = destination / "pwsh"
                self.assertEqual(executable.read_bytes(), payload)
                if os.name != "nt":
                    self.assertTrue(executable.stat().st_mode & 0o111)
                self.assertEqual(env_file.read_text(), f"existing-env\nREGRESSION_PWSH={executable}\n")
                self.assertEqual(path_file.read_text(), f"existing-path\n{destination}\n")

    def test_checksum_encodings(self):
        encodings = {
            "utf-8": lambda text: text.encode("utf-8"),
            "utf-8 BOM": lambda text: text.encode("utf-8-sig"),
            "utf-16 LE": lambda text: b"\xff\xfe" + text.encode("utf-16-le"),
            "utf-16 BE": lambda text: b"\xfe\xff" + text.encode("utf-16-be"),
        }
        for target in TARGETS:
            for name, encode in encodings.items():
                with self.subTest(target=target[2], encoding=name):
                    self.run_bootstrap(*target, encode)

    def test_invalid_checksums_leave_installation_untouched(self):
        cases = {
            "malformed UTF-8": (lambda text: b"\x80", UnicodeDecodeError),
            "malformed UTF-16": (lambda text: b"\xff\xfex", UnicodeDecodeError),
            "missing asset": (lambda text: text.replace(".tar.gz", ".other").encode(), RuntimeError),
            "duplicate asset": (lambda text: (text * 2).encode("utf-16"), RuntimeError),
            "wrong checksum": (lambda text: ("0" * 64 + text[64:]).encode("utf-16"), RuntimeError),
        }
        for target in TARGETS:
            for name, (encode, error) in cases.items():
                with self.subTest(target=target[2], failure=name):
                    self.run_bootstrap(*target, encode, error)


if __name__ == "__main__":
    unittest.main()
