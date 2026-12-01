"""Run the actual SSH installer shell against isolated executable fixtures."""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
GIT_BASH = Path("C:/Program Files/Git/bin/bash.exe")
BASH = str(GIT_BASH) if os.name == "nt" and GIT_BASH.exists() else shutil.which("bash")


@unittest.skipUnless(BASH, "bash required for the remote shell fixture")
class SSHLifecycleTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.posix_home = subprocess.check_output([BASH, "-c", 'cd "$1" && pwd -P', "fixture", str(self.home)], text=True).strip()
        self.root = self.home / ".local/share/codex-pocket"
        self.state = self.home / ".local/state/codex-pocket/agent"
        self.state.mkdir(parents=True)
        self.executables = self.home / ".local/bin"
        self.executables.mkdir(parents=True)
        self.write_script(self.executables / "systemctl", 'printf "%s\\n" "$*" >> "$HOME/systemctl-calls"\nexit 1\n')
        self.write_script(self.executables / "sleep", "/bin/sleep 0.02\n")
        self.old = "a" * 64
        self.new = "b" * 64
        self.agent(self.old)
        self.agent(self.new)
        (self.state / "config.json").write_text('{"computerId":"keep-this-identity"}')

    def write_script(self, path, content):
        path.write_text("#!/bin/sh\nset -eu\n" + content, newline="\n")
        path.chmod(0o700)

    def agent(self, generation, fails=False):
        folder = self.root / "versions" / generation
        folder.mkdir(parents=True, exist_ok=True)
        self.write_script(folder / "pocket-agent", f'''
state="$HOME/.local/state/codex-pocket/agent"
generation={generation}
case "$1" in
  init) printf '{{}}' > "$state/config.json" ;;
  health) if [ -e "$state/fail-health-once" ]; then rm "$state/fail-health-once"; exit 1; fi
    [ "$(cat "$state/running" 2>/dev/null)" = "$generation" ] || exit 1
    printf '{{"generation":"%s"}}\\n' "$generation" ;;
  run) {'exit 42' if fails else 'printf "%s" "$generation" > "$state/running"'} ;;
  pair) printf '{{"v":1,"pairingToken":"fixture"}}\\n' > "$state/pairing-qr.json" ;;
  *) exit 1 ;;
esac
''')

    def install(self):
        script = (ROOT / "crates/apple-client/src/ssh_prepare.sh").read_text()
        values = {"ROOT": self.posix_home + "/.local/share/codex-pocket",
                  "STATE": self.posix_home + "/.local/state/codex-pocket/agent",
                  "GENERATION": self.new, "PORT": "42831"}
        for key, value in values.items():
            script = script.replace("@" + key + "@", shlex.quote(value))
        env = os.environ.copy()
        env["HOME"] = self.posix_home
        return subprocess.run([BASH, "-s"], input=script, env=env, text=True, capture_output=True, timeout=15)

    def test_existing_healthy_host_is_reused_without_stop_or_downgrade(self):
        (self.root / "active").write_text(self.old)
        (self.state / "running").write_text(self.old)
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)["v"], 1)
        self.assertEqual((self.root / "active").read_text(), self.old)
        self.assertFalse((self.home / "systemctl-calls").exists())

    def test_fresh_start_preserves_identity_and_pairs(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "active").read_text().strip(), self.new)
        self.assertEqual(json.loads((self.state / "config.json").read_text())["computerId"], "keep-this-identity")
        self.assertEqual(json.loads(result.stdout)["pairingToken"], "fixture")

    def test_existing_stopped_generation_is_recovered_without_replacement(self):
        (self.root / "active").write_text(self.old)
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "active").read_text().strip(), self.old)
        self.assertEqual((self.state / "running").read_text(), self.old)

    def test_transient_health_failure_never_downgrades_or_stops_live_host(self):
        (self.root / "active").write_text(self.old)
        (self.state / "running").write_text(self.old)
        (self.state / "fail-health-once").touch()
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "active").read_text().strip(), self.old)
        calls = self.home / "systemctl-calls"
        self.assertNotIn("stop", calls.read_text() if calls.exists() else "")
        self.assertNotIn("restart", calls.read_text() if calls.exists() else "")


if __name__ == "__main__":
    unittest.main()
