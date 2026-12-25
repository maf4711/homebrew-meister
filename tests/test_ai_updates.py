import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "lib/core/ai_updates.sh"

DRIVER = r"""
set -u
export HOME="$TEST_HOME"
export PATH="$TEST_BIN:$PATH"
export DRY_RUN=false
unset MEISTER_BREW_UPDATE_PID MEISTER_BREW_UPDATE_AT MEISTER_BREW_UPDATE_FRESH
log() { printf 'LOG %s\n' "$*"; }
report_add() { printf '%s %s\n' "$1" "$2"; }
# shellcheck source=/dev/null
. "$LIB"
ai_update_brew() { return 0; }
ai_update_npm() { return 0; }
ai_update_unmanaged_apps() { return 0; }
module_ai_updates
"""


def _write_exec(path: Path, body: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body)
    path.chmod(path.stat().st_mode | stat.S_IEXEC)


def _cli_stub(log_path: Path, update_rc: int) -> str:
    return f"""#!/bin/bash
printf '%s\\n' "$*" >> "{log_path}"
if [ "${{1:-}}" = "--version" ]; then
  echo "stub-1.0"
  exit 0
fi
exit {update_rc}
"""


class NativeGrokArgvTests(unittest.TestCase):
    def run_module(
        self,
        *,
        grok: bool = True,
        others: bool = False,
        grok_rc: int = 0,
    ):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            home = root / "home"
            bindir = root / "bin"
            argv = root / "argv"
            home.mkdir()
            bindir.mkdir()
            argv.mkdir()
            _write_exec(
                bindir / "timeout",
                "#!/bin/bash\nshift\nexec \"$@\"\n",
            )
            _write_exec(
                bindir / "brew",
                '#!/bin/bash\nprintf "brew %s\\n" "$*" >> "'
                + str(root / "pkg.log")
                + '"\n',
            )
            _write_exec(
                bindir / "npm",
                '#!/bin/bash\nprintf "npm %s\\n" "$*" >> "'
                + str(root / "pkg.log")
                + '"\n',
            )
            (root / "pkg.log").write_text("")
            stubs = {}
            if grok:
                log = argv / "grok"
                _write_exec(home / ".grok/bin/grok", _cli_stub(log, grok_rc))
                stubs["grok"] = log
            if others:
                for name, rel in (
                    ("claude", ".local/bin/claude"),
                    ("cursor-agent", ".local/bin/cursor-agent"),
                    ("opencode", ".opencode/bin/opencode"),
                ):
                    log = argv / name
                    _write_exec(home / rel, _cli_stub(log, 0))
                    stubs[name] = log
            env = dict(os.environ)
            env["TEST_HOME"] = str(home)
            env["TEST_BIN"] = str(bindir)
            env["LIB"] = str(LIB)
            env["HOME"] = str(home)
            env["PATH"] = f"{bindir}{os.pathsep}{env.get('PATH', '')}"
            result = subprocess.run(
                ["bash", "-c", DRIVER],
                env=env,
                capture_output=True,
                text=True,
                cwd=str(ROOT),
            )
            logs = {
                name: path.read_text().splitlines() if path.exists() else []
                for name, path in stubs.items()
            }
            pkg = (root / "pkg.log").read_text().splitlines()
            grok_path = home / ".grok/bin/grok"
            return result, logs, pkg, grok_path.exists()

    def test_grok_native_argv_uses_channel_alpha(self):
        result, logs, _, _ = self.run_module(grok=True)
        non_version = [line for line in logs["grok"] if line != "--version"]
        self.assertTrue(non_version, msg=result.stderr)
        self.assertEqual(non_version[0], "update --channel alpha")

    def test_other_native_argv_omits_channel(self):
        result, logs, _, _ = self.run_module(grok=True, others=True)
        self.assertIn("grok", logs, msg=result.stderr)
        for name in ("claude", "cursor-agent", "opencode"):
            joined = " ".join(logs[name])
            self.assertNotIn("--channel", joined, name)
            self.assertNotIn("alpha", joined, name)

    def test_missing_grok_is_not_installed(self):
        result, _, pkg, grok_exists = self.run_module(grok=False)
        self.assertFalse(grok_exists)
        joined = " ".join(pkg)
        self.assertNotIn("grok", joined.lower())
        self.assertNotRegex(joined, r"\b(brew|npm) install\b.*grok")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_grok_failure_retries_with_channel_alpha(self):
        result, logs, _, _ = self.run_module(grok=True, grok_rc=23)
        updates = [
            line for line in logs["grok"] if line == "update --channel alpha"
        ]
        self.assertEqual(len(updates), 2, msg=logs)
        self.assertIn("ERROR", result.stdout)
        self.assertNotIn("SUCCESS", result.stdout)
        self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
