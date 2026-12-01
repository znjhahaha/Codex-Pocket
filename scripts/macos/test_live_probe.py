import json
from pathlib import Path, PurePosixPath
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

import live_probe as probe


class LiveProbeTests(unittest.TestCase):
    def test_changed_official_build_requires_source_review_before_launch(self):
        info = {"CFBundleIdentifier": "com.openai.codex", "CFBundleExecutable": "ChatGPT",
                "CFBundleShortVersionString": "26.1120.50957", "CFBundleVersion": "30866"}
        self.assertEqual(probe.artifact_identity(info), {"version": "26.1120.50957", "build": "30866"})
        for key in info:
            with self.assertRaises(probe.Gate):
                probe.artifact_identity({**info, key: "unexpected"})

    def test_environment_drops_credentials_and_ambient_paths(self):
        with patch.dict("os.environ", {"OPENAI_API_KEY": "secret", "HOME": "/Users/other", "CODEX_HOME": "/existing", "NODE_OPTIONS": "injected", "HTTPS_PROXY": "secret"}):
            env = probe.isolated_environment(PurePosixPath("/private/tmp/cp-live-fixture"))
        self.assertNotIn("secret", json.dumps(env))
        self.assertNotIn("/Users/other", json.dumps(env))
        self.assertNotIn("NODE_OPTIONS", env)
        self.assertEqual(env["CODEX_HOME"], "/private/tmp/cp-live-fixture/home/codex")

    def test_credential_and_network_denials_are_not_disabled_for_app(self):
        profile = probe.sandbox_profile(PurePosixPath("/private/tmp/cp-live-fixture"))
        self.assertIn('(deny file-read* (subpath "/Users")', profile)
        self.assertIn('(deny file-write*)', profile)
        self.assertIn('(deny user-preference-read user-preference-write)', profile)
        self.assertIn('(deny mach-lookup (global-name-regex #', profile)
        self.assertIn('securityd|SecurityServer|secd|accountsd|akd|appleaccountd|cfprefsd', profile)
        self.assertIn('(deny network-outbound (remote ip "*:*"))', profile)
        self.assertNotIn('(allow network', profile)

    def test_adapter_report_never_copies_unknown_fields_or_peer_text(self):
        report = probe.adapter_status({"status": "initialize_rejected", "peer": "authenticated_launched_process",
                                       "initialize": "rejected", "error": "private secret", "clientId": "secret", "version": "malicious"})
        self.assertNotIn("secret", json.dumps(report))
        self.assertNotIn("malicious", json.dumps(report))
        self.assertFalse(report["capabilities"]["legacyInitialize"])
        self.assertEqual(report["capabilities"]["followerInventory"], "unverified")
        for field in ["status", "peer", "initialize"]:
            invalid = {"status": "initialize_rejected", "peer": "unverified", "initialize": "not_attempted", field: "secret"}
            with self.assertRaises(probe.Gate):
                probe.adapter_status(invalid)

    def test_owned_process_cleanup_never_uses_process_names_or_groups(self):
        child = Mock()
        child.poll.return_value = None
        child.wait.side_effect = [subprocess.TimeoutExpired("owned", 8), 0]
        self.assertTrue(probe.stop_owned(child))
        child.terminate.assert_called_once_with()
        child.kill.assert_called_once_with()
        self.assertEqual(child.wait.call_args_list[1].kwargs, {"timeout": 5})
        exited = Mock()
        exited.poll.return_value = 0
        self.assertTrue(probe.stop_owned(exited))
        exited.terminate.assert_not_called()
        exited.kill.assert_not_called()

    def test_unconfirmed_cleanup_is_a_failure(self):
        child = Mock()
        child.poll.return_value = None
        child.wait.side_effect = subprocess.TimeoutExpired("owned", 8)
        self.assertFalse(probe.stop_owned(child))

    def test_packaged_source_read_is_inert_and_checks_all_text_extensions(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture.asar"
            bodies = [b'throw Error("must not execute"); thread-owner-discovery',
                      b'Codex IPC directory is not owned by the current user; ipc.sock',
                      b'thread-stream-state-changed']
            entries = {}
            offset = 0
            for name, body in zip(["one.cjs", "two.mjs", "three.json"], bodies):
                entries[name] = {"offset": str(offset), "size": len(body)}
                offset += len(body)
            header = json.dumps({"files": entries}).encode()
            path.write_bytes(struct.pack("<4I", 4, len(header) + 8, len(header) + 4, len(header)) + header + b"".join(bodies))
            evidence = probe.source_evidence(path)
            self.assertEqual(evidence["packagedTextFilesExamined"], 3)
            self.assertTrue(evidence["socketPathHelperPresent"])
            self.assertTrue(evidence["legacyFollowerLiterals"]["thread-owner-discovery"])
            self.assertFalse(evidence["legacyFollowerLiterals"]["thread-stream-following-changed"])
            self.assertEqual(evidence["replacementInventoryContract"], "unverified")
            path.write_bytes(b"truncated")
            with self.assertRaises(probe.Gate):
                probe.source_evidence(path)

    def test_non_ci_execution_is_rejected_before_any_state_or_process_change(self):
        with patch.dict("os.environ", {"POCKET_MACOS_LIVE_PROBE": "0"}), patch.object(probe, "run") as run, patch.object(probe.tempfile, "mkdtemp") as create:
            self.assertEqual(probe.main(), 2)
        run.assert_not_called()
        create.assert_not_called()


if __name__ == "__main__":
    unittest.main()
