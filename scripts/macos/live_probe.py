"""Signed desktop compatibility evidence on a disposable macOS runner only.

Output is an allowlisted report. App output and wire payloads are never logged.
The Rust ignored test reuses Pocket's actual socket verifier and initializer.
"""
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time

VERSION = "26.1120.50957"
BUILD = "30866"
URL = "https://persistent.oaistatic.com/codex-app-prod/ChatGPT.dmg"
REQUIREMENT = '=anchor apple generic and identifier "com.openai.codex" and certificate leaf[subject.OU] = "2DC432GLL2"'
TEST = "native::desktop_ipc::probe::signed_desktop_read_only"
LEGACY_NAMES = ("thread-owner-discovery", "thread-stream-following-changed", "thread-stream-state-changed")


class Gate(Exception):
    pass


def command(args, *, timeout=60, env=None, capture=False):
    try:
        return subprocess.run(args, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=timeout, env=env, check=False)
    except (OSError, subprocess.TimeoutExpired):
        raise Gate("command_unavailable_or_timed_out") from None


def require(args, code, **kwargs):
    try:
        result = command(args, **kwargs)
    except Gate:
        raise Gate(code + "_unavailable_or_timed_out") from None
    if result.returncode:
        raise Gate(code)
    return result


def artifact_identity(info):
    if info.get("CFBundleIdentifier") != "com.openai.codex" or info.get("CFBundleExecutable") != "ChatGPT":
        raise Gate("artifact_identity_changed")
    if info.get("CFBundleShortVersionString") != VERSION or info.get("CFBundleVersion") != BUILD:
        raise Gate("artifact_version_changed_requires_source_review")
    return {"version": VERSION, "build": BUILD}


def source_evidence(asar):
    """Read inert packaged text; no import, extraction, eval, or new hashes."""
    found = dict.fromkeys(LEGACY_NAMES, False)
    socket_helper = False
    examined = 0
    with open(asar, "rb") as source:
        header = source.read(16)
        if len(header) != 16:
            raise Gate("artifact_asar_invalid")
        _, header_size, _, json_size = struct.unpack("<4I", header)
        if not 0 < json_size <= 16 * 1024 * 1024 or header_size < json_size + 8:
            raise Gate("artifact_asar_invalid")
        tree = json.loads(source.read(json_size))
        base = 8 + header_size
        size = os.fstat(source.fileno()).st_size

        def files(rows):
            for name, entry in rows.items():
                if "files" in entry:
                    yield from files(entry["files"])
                elif name.endswith((".js", ".mjs", ".cjs", ".json")) and not entry.get("unpacked") and "offset" in entry:
                    yield entry

        for entry in files(tree["files"]):
            length, offset = int(entry["size"]), base + int(entry["offset"])
            if not 0 <= length <= 64 * 1024 * 1024 or offset < base or offset + length > size:
                raise Gate("artifact_asar_invalid")
            source.seek(offset)
            data = source.read(length)
            examined += 1
            for name in found:
                found[name] |= name.encode() in data
            socket_helper |= b"Codex IPC directory is not owned by the current user" in data and b"ipc.sock" in data
    return {"packagedTextFilesExamined": examined, "socketPathHelperPresent": socket_helper,
            "legacyFollowerLiterals": found, "replacementInventoryContract": "unverified"}


def sandbox_profile(root):
    # Paths come from mkdtemp, never a caller-supplied sandbox expression.
    quoted = json.dumps(str(root))
    return f'''(version 1)
(allow default)
(deny file-read* (subpath "/Users") (subpath "/private/var/root")
 (subpath "/private/var/folders") (subpath "/Library/Keychains")
 (subpath "/private/var/db/dslocal"))
(deny file-write*)
(allow file-read* file-write* (subpath {quoted}))
(allow file-write* (literal "/dev/null") (literal "/dev/tty") (subpath "/dev/fd"))
(deny user-preference-read user-preference-write)
(deny mach-lookup (global-name-regex #"^com\\.apple\\.(securityd|SecurityServer|secd|accountsd|akd|appleaccountd|cfprefsd)(\\.|$)"))
(deny network-outbound (remote ip "*:*"))
'''


def isolated_environment(root):
    # No inherited tokens, API keys, proxy settings, CLI override or account home.
    home = root / "home"
    return {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": str(home),
            "CFFIXED_USER_HOME": str(home), "CODEX_HOME": str(home / "codex"),
            "TMPDIR": str(root / "tmp"), "XDG_CONFIG_HOME": str(home / "config"),
            "XDG_CACHE_HOME": str(home / "cache"), "LANG": "en_US.UTF-8"}


def stop_owned(child):
    # A direct, unreaped Popen child cannot have its PID reused. No killall,
    # process-name lookup, process-group kill, or unrelated app termination.
    try:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=8)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait(timeout=5)
        return True
    except (OSError, subprocess.TimeoutExpired):
        return False


def adapter_status(value):
    # Reject arbitrary probe output before copying anything into CI artifacts.
    allowed = {"peer_verification_failed", "peer_verification_timeout", "initialize_rejected", "initialize_protocol_mismatch", "initialize_unconfirmed", "inventory_contract_unverified"}
    if value.get("status") not in allowed:
        raise Gate("adapter_report_invalid")
    peer = value.get("peer")
    init = value.get("initialize")
    if peer not in ("unverified", "authenticated_launched_process") or init not in ("not_attempted", "accepted", "rejected", "disconnected", "invalid_response", "timeout"):
        raise Gate("adapter_report_invalid")
    return {"status": value["status"], "peer": peer, "initialize": init,
            "capabilities": {"legacyInitialize": init == "accepted", "followerInventory": "unverified"}}


def build_tools(root):
    build = require(["cargo", "test", "--locked", "-p", "pocket-agent", "--lib", "--no-run", "--message-format=json"],
                    "probe_build_failed", timeout=900, capture=True)
    executable = None
    for line in build.stdout.splitlines():
        try:
            artifact = json.loads(line)
        except ValueError:
            continue
        if artifact.get("reason") == "compiler-artifact" and artifact.get("target", {}).get("name") == "pocket_agent" and artifact.get("profile", {}).get("test"):
            executable = artifact.get("executable")
    if not executable:
        raise Gate("probe_build_artifact_missing")
    guard = root / "guard"
    require(["xcrun", "clang", "-Wall", "-Wextra", "-Werror", "scripts/macos/live_probe_guard.c",
             "-framework", "ApplicationServices", "-o", str(guard)], "isolation_guard_build_failed")
    return executable, guard


def run(report, root):
    executable, guard = build_tools(root)
    report["guiSession"] = json.loads(require([str(guard), "--gui"], "gui_check_unavailable", capture=True).stdout)["guiSession"]
    dmg = os.environ.get("POCKET_CODEX_DMG")
    if dmg:
        dmg = str(Path(dmg).resolve(strict=True))
    else:
        dmg = str(root / "ChatGPT.dmg")
        require(["curl", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https", "--max-time", "300", "--output", dmg, URL],
                "artifact_download_failed", timeout=320)
    mount = root / "mount"
    mount.mkdir()
    require(["hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", str(mount), dmg], "artifact_mount_failed")
    # Copy outside /Users so the launched app can be denied every existing home.
    app = root / "ChatGPT.app"
    require(["ditto", str(mount / "ChatGPT.app"), str(app)], "artifact_copy_failed", timeout=180)
    require(["hdiutil", "detach", str(mount), "-quiet"], "artifact_detach_failed")
    require(["codesign", "--verify", "--deep", "--strict", "-R", REQUIREMENT, str(app)], "artifact_signature_failed", timeout=120)
    report["signature"] = "verified"
    require(["spctl", "--assess", "--type", "execute", str(app)], "artifact_gatekeeper_failed", timeout=120)
    report["gatekeeper"] = "verified"
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    report.update(artifact_identity(info))
    report["source"] = source_evidence(app / "Contents/Resources/app.asar")
    env = isolated_environment(root)
    for directory in [root / "home/codex/ipc", root / "home/config", root / "home/cache", root / "tmp", root / "user-data"]:
        directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    socket = root / "home/codex/ipc/ipc.sock"
    if len(os.fsencode(socket)) > 103:
        raise Gate("isolated_socket_path_too_long")
    profile = root / "isolation.sb"
    profile.write_text(sandbox_profile(root))
    sandbox = ["/usr/bin/sandbox-exec", "-f", str(profile)]
    # Read only our own disposable marker, never another home file.
    with tempfile.NamedTemporaryFile(prefix="pocket-probe-", dir=os.environ["HOME"]) as denied:
        if not str(Path(denied.name).resolve()).startswith("/Users/"):
            raise Gate("runner_home_boundary_unsupported")
        require(sandbox + [str(guard), denied.name, str(profile)], "isolation_unavailable", env=env)
    report["isolation"] = "verified"
    child = None
    try:
        child = subprocess.Popen(sandbox + [str(app / "Contents/MacOS/ChatGPT"), "--user-data-dir=" + str(root / "user-data")],
                                 cwd=root, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                 stderr=subprocess.DEVNULL, start_new_session=True)
        deadline = time.monotonic() + 45
        while not socket.is_socket():
            if child.poll() is not None:
                raise Gate("launched_app_exited_before_socket")
            if time.monotonic() >= deadline:
                raise Gate("socket_not_observed" if report["guiSession"] else "gui_session_unavailable")
            time.sleep(0.2)
        env.update({"POCKET_MACOS_LIVE_PROBE": "1", "POCKET_MACOS_PROBE_ROOT": str(root),
                    "POCKET_MACOS_PROBE_PID": str(child.pid),
                    "POCKET_CODEX_APP": str(app), "POCKET_CODEX_IPC_SOCKET": str(socket)})
        require([executable, TEST, "--exact", "--ignored", "--test-threads=1"], "adapter_probe_failed", timeout=40, env=env)
        report["adapter"] = adapter_status(json.loads((root / "adapter.json").read_text()))
        raise Gate(report["adapter"]["status"])
    finally:
        if child is not None:
            report["launchedProcessStopped"] = stop_owned(child)
            if not report["launchedProcessStopped"]:
                raise Gate("cleanup_incomplete")


def main():
    if sys.platform != "darwin" or os.environ.get("POCKET_MACOS_LIVE_PROBE") != "1" or os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted":
        print("Requires explicit opt-in on a disposable GitHub-hosted macOS runner", file=sys.stderr)
        return 2
    output = Path(os.environ.get("POCKET_MACOS_LIVE_OUTPUT", ".local/macos-live-probe")).resolve()
    try:
        output.mkdir(parents=True, exist_ok=False)
    except OSError:
        print('{"schema":1,"status":"new_output_directory_required"}')
        return 2
    os.umask(0o077)
    root = Path(tempfile.mkdtemp(prefix="cp-live-", dir="/private/tmp")).resolve()
    report = {"schema": 1, "status": "not_started", "signature": "unverified", "gatekeeper": "unverified",
              "isolation": "unverified", "capabilities": {"sameConversation": "unverified"}}
    def interrupted(*_):
        raise Gate("interrupted")
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    try:
        run(report, root)
    except Gate as error:
        report["status"] = str(error)
    except Exception:
        report["status"] = "harness_failed"
    finally:
        # Never recurse into a mounted image. Leave only this private scratch
        # tree for runner disposal if a mount cannot be detached.
        mount = root / "mount"
        if mount.is_mount():
            try:
                require(["hdiutil", "detach", str(mount), "-quiet"], "cleanup_incomplete")
            except Gate:
                report["status"] = "cleanup_incomplete"
        if not mount.is_mount() and report.get("launchedProcessStopped") is not False:
            try:
                shutil.rmtree(root)
            except OSError:
                report["status"] = "cleanup_incomplete"
        (output / "result.json").write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps(report, sort_keys=True))
    # Evidence collection does not pass the follower acceptance gate. This
    # version has no source-evidenced read-only inventory contract to exercise.
    return 2 if report["status"] != "cleanup_incomplete" else 1


if __name__ == "__main__":
    sys.exit(main())
