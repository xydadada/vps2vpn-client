"""Exercise the actual CMake install block without launching PowerShell."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO_ROOT = Path(__file__).resolve().parents[1]
CMAKE = os.environ.get("CMAKE_BIN") or shutil.which("cmake")


@unittest.skipUnless(CMAKE and os.name != "nt", "needs CMake and a POSIX process shim")
class DebugHelperInstallTest(unittest.TestCase):
    def run_install(self, dirname, *, config="Debug", changed=True, installed=True):
        with tempfile.TemporaryDirectory(prefix="helper-install-") as tmp:
            root = Path(tmp)
            source = root / "project"
            source.mkdir()
            artifacts = root / "artifacts"
            artifacts.mkdir()
            target = root / dirname
            target.mkdir()
            helper = target / "vps2vpnHelperService.exe"
            (artifacts / helper.name).write_bytes(b"new helper")
            if installed:
                helper.write_bytes(b"old helper" if changed else b"new helper")
            trace = root / "invocation.json"
            shimdir = root / "bin"
            shimdir.mkdir()
            shim = shimdir / "powershell"
            shim.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, pathlib, sys\n"
                "pathlib.Path(os.environ['HELPER_TEST_TRACE']).write_text(json.dumps({"
                "'argv':sys.argv[1:],'path':os.environ.get('VPS2VPN_DEBUG_HELPER_PATH')}))\n"
            )
            shim.chmod(0o755)
            cmake_source = (REPO_ROOT / "windows/CMakeLists.txt").read_text()
            start = cmake_source.index('install(CODE "', cmake_source.index('set(CORE_ARTIFACTS_DIR '))
            end = cmake_source.index('" COMPONENT Runtime)', start) + len('" COMPONENT Runtime)')
            block = cmake_source[start:end]
            (source / "CMakeLists.txt").write_text(
                "cmake_minimum_required(VERSION 3.14)\nproject(HelperInstall NONE)\n"
                f"set(CORE_ARTIFACTS_DIR [==[{artifacts.as_posix()}]==])\n"
                f"set(INSTALL_BUNDLE_LIB_DIR [==[{target.as_posix()}]==])\n"
                + block + "\n"
            )
            env = os.environ | {
                "PATH": str(shimdir) + os.pathsep + os.environ.get("PATH", ""),
                "HELPER_TEST_TRACE": str(trace),
                "VPS2VPN_DEBUG_HELPER_PATH": "REDACTED_PARENT_VALUE",
            }
            build = root / "build"
            subprocess.run([CMAKE, "-S", str(source), "-B", str(build)], check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
            subprocess.run([CMAKE, "--install", str(build), "--config", config], check=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
            self.assertEqual(env["VPS2VPN_DEBUG_HELPER_PATH"], "REDACTED_PARENT_VALUE")
            if not trace.exists():
                return None
            result = json.loads(trace.read_text())
            self.assertEqual(result["path"], helper.as_posix())
            self.assertEqual(result["argv"][:3], ["-NoProfile", "-NonInteractive", "-Command"])
            self.assertEqual(len(result["argv"]), 4)
            self.assertNotIn(str(target), result["argv"][3])
            self.assertIn("$env:VPS2VPN_DEBUG_HELPER_PATH", result["argv"][3])
            self.assertIn("[System.IO.Path]::GetFullPath", result["argv"][3])
            return result["argv"][3]

    def test_changed_debug_helper_passes_paths_as_data(self):
        commands = []
        for dirname in ["ordinary", "with spaces", "owner's folder", "owner’s folder",
                        "中文目录", "semi;colon", "$(Write-Output REDACTED)"]:
            with self.subTest(dirname=dirname):
                commands.append(self.run_install(dirname))
        self.assertIsNotNone(commands[0])
        self.assertEqual(len(set(commands)), 1)

    def test_release_install_does_not_run_helper_command(self):
        self.assertIsNone(self.run_install("release folder", config="Release"))

    def test_unchanged_debug_helper_does_not_run_helper_command(self):
        self.assertIsNone(self.run_install("same helper", changed=False))

    def test_first_install_does_not_run_helper_command(self):
        self.assertIsNone(self.run_install("first install", installed=False))


if __name__ == "__main__":
    unittest.main()
