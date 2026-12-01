import json
from pathlib import Path, PurePosixPath
import struct
import subprocess
import sys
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
        with patch.dict("os.environ", {"OPENAI_API_KEY": "secret", "HOME": "/Users/other", "CODEX_HOME": "/existing", "NODE_OPTIONS": "injected", "HTTPS_PROXY": "secret", "MAC_CHROMIUM_TMPDIR": "/Users/other/private"}):
            env = probe.isolated_environment(PurePosixPath("/private/tmp/cp-live-fixture"))
        self.assertNotIn("secret", json.dumps(env))
        self.assertNotIn("/Users/other", json.dumps(env))
        self.assertNotIn("NODE_OPTIONS", env)
        self.assertEqual(env["CODEX_HOME"], "/private/tmp/cp-live-fixture/home/codex")
        self.assertEqual(env["CODEX_ELECTRON_USER_DATA_PATH"], "/private/tmp/cp-live-fixture/user-data")
        self.assertEqual(env["CFFIXED_USER_HOME"], "/private/tmp/cp-live-fixture/home")
        self.assertEqual(env["MAC_CHROMIUM_TMPDIR"], "/private/tmp/cp-live-fixture/tmp")
        self.assertNotIn("CODEX_APP_SERVER_USE_LOCAL_DAEMON", env)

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

    def test_startup_report_only_emits_fixed_markers_and_real_exit_status(self):
        raw = b'Desktop startup policy read failed /Users/private/name token=secret\nEACCES at /private/sensitive\n'
        result = probe.startup_diagnostics([raw, b'Authorization: Bearer another-secret'], 1)
        self.assertEqual(result["exitCode"], 1)
        self.assertIsNone(result["signal"])
        self.assertEqual(result["markers"], ["startup_policy_read_failed", "filesystem_permission_denied"])
        self.assertNotIn("secret", json.dumps(result))
        self.assertNotIn("/Users", json.dumps(result))
        crash = probe.startup_diagnostics([b'private crash path'], -6)
        self.assertEqual(crash["signal"], "SIGABRT")
        self.assertEqual(crash["signalNumber"], 6)
        self.assertIsNone(crash["exitCode"])
        self.assertEqual(crash["reason"], "no_recognized_startup_marker")
        running = probe.startup_diagnostics([], None)
        self.assertEqual(running["stateBeforeCleanup"], "running")
        self.assertIsNone(running["signal"], "harness termination must not become a native crash")

    def test_capture_drains_both_streams_caps_private_files_and_removes_them(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = 'import os; os.write(1,b"secret"*50000); os.write(2,b"Desktop network requirements prevented startup\\n"+b"private"*50000)'
            child = subprocess.Popen([sys.executable, "-c", script], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            capture = probe.PrivateLaunchCapture(child, root)
            try:
                child.wait(timeout=10)
            finally:
                probe.stop_owned(child)
            result = capture.finish(child.returncode)
            self.assertEqual(result["exitCode"], 0)
            self.assertFalse(result["captureFailed"])
            for stream in ("stdout", "stderr"):
                self.assertEqual(result["capture"][stream]["capturedBytes"], probe.CAPTURE_BYTES)
                self.assertTrue(result["capture"][stream]["truncated"])
                self.assertTrue(result["capture"][stream]["eof"])
                self.assertFalse((root / (stream + ".private")).exists())
            self.assertIn("desktop_network_requirements_failed", result["markers"])
            self.assertNotIn("secret", json.dumps(result))
            self.assertNotIn("private", json.dumps(result))

    def test_unknown_native_error_survives_capture_with_source_and_function(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            # Deliberately absent from STARTUP_MARKERS: the diagnostic must not
            # depend on predicting the next native failure text.
            raw = (b'Native service registration refused (1100)\n'
                   b'  at base::MachPortRendezvousServerMac::Create() '
                   b'(/Users/runner/build/base/apple/mach_port_rendezvous_mac.cc:159)\n'
                   b'Authorization: Bearer short-secret\n')
            child = subprocess.Popen([sys.executable, "-c", "import os; os.write(2," + repr(raw) + ")"],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            capture = probe.PrivateLaunchCapture(child, root)
            try:
                child.wait(timeout=10)
            finally:
                probe.stop_owned(child)
            report = capture.finish(-5)
            self.assertEqual(report["signal"], "SIGTRAP")
            self.assertEqual(report["markers"], [])
            self.assertEqual(report["startupOutput"]["stdout"]["text"], "")
            excerpt = report["startupOutput"]["stderr"]
            self.assertFalse(excerpt["truncated"])
            self.assertIn("Native service registration refused (1100)", excerpt["text"])
            self.assertIn("base::MachPortRendezvousServerMac::Create()", excerpt["text"])
            self.assertIn("mach_port_rendezvous_mac.cc:159", excerpt["text"])
            self.assertNotIn("short-secret", json.dumps(report))
            self.assertNotIn("/Users", json.dumps(report))
            self.assertFalse((root / "stderr.private").exists())

    def test_excerpt_redacts_paths_urls_credentials_and_opaque_values(self):
        raw = (r'''Bootstrap failed at /Users/Alice Smith/build/seatbelt.cc:167
NativeFunction() at ..\src\native.cc(42)
file="/Users/Alice Smith/Private Notes/token.txt"
home=/Users/runner real home/.codex
library=C:\Users\Private User\Secret Folder\library.dylib
relative=config/private/settings.json
flags --access-token short-flag --password short-password
endpoint=https://name:password@example.invalid/start?token=abc
escaped=https:\/\/example.invalid\/auth?code=abc
email=private.person@example.invalid
{"accessToken":"tiny-sensitive", "refresh_token":"another-sensitive"}
OPENAI_API_KEY=short-key
Authorization: Bearer short-bearer
Cookie: session=short-cookie; next=value
password: "multi
line password"
bare sk-proj-AbCdEf1234567890AbCdEf1234567890
opaque QwErTyUiOpAsDfGhJkLzXcVb1234
jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJwcml2YXRlIn0.Abcdefghijklmnopqrstuvwxyz123456
-----BEGIN PRIVATE KEY-----
private-key-body
-----END PRIVATE KEY-----
bootstrap_check_in failed: unknown service (1102)
''').encode()
        text = probe.sanitized_startup_excerpt(raw)["text"]
        for forbidden in ["Alice", "/Users", "Private User", "Secret Folder", "real home", "token.txt",
                          "example.invalid", "private.person", "tiny-sensitive", "another-sensitive",
                          "short-key", "short-bearer", "short-cookie", "line password", "sk-proj-",
                          "QwErTy", "eyJhbGci", "private-key-body", "config/private", "short-flag", "short-password"]:
            self.assertNotIn(forbidden, text)
        for useful in ["Bootstrap failed", "seatbelt.cc:167", "NativeFunction()", "native.cc(42)",
                       "bootstrap_check_in failed: unknown service (1102)"]:
            self.assertIn(useful, text)

    def test_native_service_and_exception_names_survive_path_redaction(self):
        raw = (b'[123:FATAL:base/apple/mach_port_rendezvous_mac.cc:159] '
               b'bootstrap_check_in com.openai.codex.MachPortRendezvousServer.123: failure (1100)\n'
               b'NSInternalInconsistencyException: failed NativeFunction()\n'
               b'path /Users/runner/private file then base::NativeFunction() at /Users/runner/src/a.cc:21')
        text = probe.sanitized_startup_excerpt(raw)["text"]
        for useful in ["mach_port_rendezvous_mac.cc:159", "MachPortRendezvousServer", "failure (1100)",
                       "NSInternalInconsistencyException", "base::NativeFunction()", "a.cc:21"]:
            self.assertIn(useful, text)
        self.assertNotIn("/Users", text)
        self.assertNotIn("private file", text)

    def test_excerpt_redacts_before_byte_truncation_and_retains_both_ends(self):
        raw = ("first native failure\n" + "ordinary diagnostic line\n" * 500
               + "token=" + "a" * 20000 + "\nlast native frame\n").encode()
        excerpt = probe.sanitized_startup_excerpt(raw)
        self.assertTrue(excerpt["truncated"])
        self.assertLessEqual(len(excerpt["text"].encode()), probe.EXCERPT_BYTES)
        self.assertTrue(excerpt["text"].startswith("first native failure"))
        self.assertIn("last native frame", excerpt["text"])
        self.assertNotIn("a" * 30, excerpt["text"])
        unicode_excerpt = probe.sanitized_startup_excerpt(("错误行\n" * 10000).encode())
        self.assertLessEqual(len(unicode_excerpt["text"].encode()), probe.EXCERPT_BYTES)
        self.assertNotIn("\ufffd", unicode_excerpt["text"])

    def test_excerpt_strips_terminal_controls_without_hiding_error_words(self):
        raw = b'\x1b[31mNative fatal\x1b[0m\x00\n\x1b]8;;https://private.invalid\x07service\x1b]8;;\x07\n'
        text = probe.sanitized_startup_excerpt(raw)["text"]
        self.assertIn("Native fatal", text)
        self.assertIn("service", text)
        self.assertNotIn("private.invalid", text)
        self.assertNotIn("\x1b", text)
        self.assertNotIn("\x00", text)

    def test_singleton_exit_reports_source_meaning_without_claiming_lock_owner(self):
        result = probe.startup_diagnostics([
            b'Failed to create socket directory. /Users/private/name\n',
            b'Failed to create a ProcessSingleton for your profile directory. token=secret'], 21)
        self.assertEqual(result["exitCodeMeaning"], "chromium_profile_in_use_or_singleton_creation_failed")
        self.assertIn("singleton_socket_directory_failed", result["markers"])
        self.assertIn("singleton_creation_failed", result["markers"])
        self.assertNotIn("secret", json.dumps(result))
        self.assertNotIn("/Users", json.dumps(result))
        unknown = probe.startup_diagnostics([], 21)
        self.assertEqual(unknown["reason"], "no_recognized_startup_marker")
        self.assertEqual(unknown["markers"], [])
        self.assertIsNone(probe.startup_diagnostics([], 1)["exitCodeMeaning"])

    def test_path_report_retains_mismatches_and_only_fixed_classifications(self):
        values = {key: False for key in probe.PATH_BOOLEAN_KEYS}
        values.update({key: "tmp_alias" for key in probe.PATH_LOCATION_KEYS})
        values["rawHome"] = "/Users/private/secret"
        with patch.object(probe, "command", return_value=Mock(returncode=0, stdout=json.dumps(values).encode())):
            report = probe.path_diagnostics(["sandbox-exec"], "guard", PurePosixPath("/private/tmp/fixture"), {})
        self.assertEqual(report["status"], "observed")
        self.assertFalse(report["foundationHomeIsolated"])
        self.assertEqual(report["foundationHomeLocation"], "tmp_alias")
        self.assertNotIn("secret", json.dumps(report))
        for invalid in [{**values, "foundationHomeLocation": "/Users/private"},
                        {**values, "homeEnvironmentMatches": 1}, {}]:
            with patch.object(probe, "command", return_value=Mock(returncode=0, stdout=json.dumps(invalid).encode())):
                self.assertEqual(probe.path_diagnostics([], "guard", PurePosixPath("/private/tmp/fixture"), {}), {"status": "unavailable"})

    def test_capture_closes_without_waiting_for_an_inherited_pipe_owner(self):
        import os
        with tempfile.TemporaryDirectory() as directory:
            readers, writers = [], []
            for _ in range(2):
                reader, writer = os.pipe()
                readers.append(os.fdopen(reader, "rb"))
                writers.append(writer)
            child = Mock(stdout=readers[0], stderr=readers[1])
            capture = probe.PrivateLaunchCapture(child, Path(directory))
            try:
                result = capture.finish(None)
                self.assertFalse(result["captureFailed"])
                self.assertFalse(result["capture"]["stdout"]["eof"])
                self.assertTrue(all(reader.closed for reader in readers))
            finally:
                for writer in writers:
                    os.close(writer)

    def test_packaged_source_read_is_inert_and_checks_all_text_extensions(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture.asar"
            bodies = [b'throw Error("must not execute"); thread-owner-discovery; CODEX_ELECTRON_USER_DATA_PATH; setPath("userData"',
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
            self.assertTrue(evidence["routeEvidence"]["explicitUserDataOverride"])
            self.assertFalse(evidence["routeEvidence"]["rendererManagerPort"])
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
