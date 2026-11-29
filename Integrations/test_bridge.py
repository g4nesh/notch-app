#!/usr/bin/env python3
"""Run against a built hook executable, using isolated agent settings and a sample Stop event."""
import concurrent.futures
import datetime
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
import uuid

BINARY = Path(sys.argv.pop(1)).resolve()
OTHER = {"type": "command", "command": "true"}
STOP = {
    "hook_event_name": "Stop",
    "cwd": "/Users/example/Work/Example Project/",
    "session_id": "session-123",
    "last_assistant_message": "**Fixed the layout.**\n\nThe panel now stays attached.",
    "transcript_path": "/private/transcript.jsonl",
}


class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="turnbell test's home ")
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.inbox = self.home / "inbox"
        self.codex = self.home / "codex" / "hooks.json"
        self.claude = self.home / "claude" / "settings.json"
        self.env = dict(os.environ, HOME=str(self.home), CODEX_HOME=str(self.codex.parent),
                        CLAUDE_CONFIG_DIR=str(self.claude.parent), TURNBELL_INBOX=str(self.inbox))

    def run_helper(self, action, provider, **kwargs):
        return subprocess.run([BINARY, action, provider], env=self.env, text=True,
                              capture_output=True, check=kwargs.pop("check", True), **kwargs)

    def test_real_shell_commands_round_trip_and_preserve_settings(self):
        for provider, config in (("codex", self.codex), ("claude", self.claude)):
            with self.subTest(provider=provider):
                self.assertEqual(self.run_helper("status", provider).stdout.strip(), "not installed")
                old = {"description": "other settings", "hooks": {"Stop": [{"hooks": [OTHER]}],
                                                                  "SessionStart": [{"hooks": [OTHER]}]}}
                config.parent.mkdir()
                config.write_text(json.dumps(old))
                config.chmod(0o640)
                self.run_helper("install", provider)
                installed_contents = config.read_bytes()
                self.run_helper("install", provider)
                self.assertEqual(config.read_bytes(), installed_contents)
                self.assertEqual(stat.S_IMODE(config.stat().st_mode), 0o640)
                self.assertEqual(self.run_helper("status", provider).stdout.strip(), "installed")
                actual = json.loads(installed_contents)
                groups = actual["hooks"]["Stop"]
                self.assertEqual(len(groups), 2)
                command = groups[1]["hooks"][0]["command"]
                result = subprocess.run(["/bin/sh", "-c", command], env=self.env, text=True,
                                        input=json.dumps(STOP), capture_output=True, check=True)
                self.assertEqual(json.loads(result.stdout), {})
                events = [p for p in self.inbox.glob("*.json") if json.loads(p.read_text())["source"] == provider]
                self.assertEqual(len(events), 1)
                path = events[0]
                event = json.loads(path.read_text())
                self.assertEqual(set(event), {"id", "source", "project", "finishedAt", "sessionID",
                                              "workingDirectory", "summary"})
                self.assertEqual(event["summary"], "Fixed the layout.\nThe panel now stays attached.")
                self.assertEqual(event["workingDirectory"], STOP["cwd"])
                self.assertEqual(event["sessionID"], "session-123")
                self.assertEqual(event["project"], "Example Project")
                self.assertEqual(str(uuid.UUID(event["id"])), path.stem)
                self.assertIsNotNone(datetime.datetime.strptime(event["finishedAt"], "%Y-%m-%dT%H:%M:%S.%fZ"))
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
                self.run_helper("remove", provider)
                self.run_helper("remove", provider)
                self.assertEqual(json.loads(config.read_text()), old)
                self.assertEqual(self.run_helper("status", provider).stdout.strip(), "not installed")

    def test_unrelated_hooks_and_malformed_settings(self):
        self.codex.parent.mkdir()
        for content in (b"broken", b"null", b'{"hooks":42}', b'{"hooks":{"Stop":"wrong"}}'):
            self.codex.write_bytes(content)
            result = self.run_helper("install", "codex", check=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.codex.read_bytes(), content)
        self.run_helper("deliver", "claude", input=json.dumps(dict(STOP, hook_event_name="SubagentStop")))
        self.assertFalse(self.inbox.exists())
        invalid = self.run_helper("deliver", "claude", input="{", check=False)
        self.assertEqual(invalid.returncode, 1)
        self.assertFalse(self.inbox.exists())

    def test_repeated_and_concurrent_deliveries(self):
        def deliver(turn_id):
            return self.run_helper("deliver", "codex", input=json.dumps(dict(STOP, turn_id=turn_id)))
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(deliver, ["repeat", "repeat"] + [str(i) for i in range(16)]))
        self.assertEqual(len(list(self.inbox.glob("*.json"))), 17)
        self.assertEqual(len(list(self.inbox.iterdir())), 17)

    def test_reply_receipt_is_bound_to_its_provider_and_session(self):
        session, marker = str(uuid.uuid4()), str(uuid.uuid4())
        self.env.update(NOTCH_REPLY_ID=marker, NOTCH_REPLY_SESSION_ID=session, NOTCH_REPLY_PROVIDER="claude")
        self.run_helper("deliver", "claude", input=json.dumps(dict(STOP, session_id=session)))
        self.run_helper("deliver", "codex", input=json.dumps(dict(STOP, session_id=session)))
        self.run_helper("deliver", "claude", input=json.dumps(dict(STOP, session_id=str(uuid.uuid4()))))
        self.assertEqual(len(list(self.inbox.glob("*.json"))), 3)
        result = json.loads((self.inbox / (marker + ".json")).read_text())
        self.assertEqual(result["source"], "claude")
        self.assertEqual(result["sessionID"], session)

    def test_codex_hook_and_reader_share_the_native_turn_identity(self):
        session, marker, turn = (str(uuid.uuid4()) for _ in range(3))
        self.env.update(NOTCH_REPLY_ID=marker, NOTCH_REPLY_SESSION_ID=session, NOTCH_REPLY_PROVIDER="codex")
        self.run_helper("deliver", "codex", input=json.dumps(dict(STOP, session_id=session, turn_id=turn)))
        self.env.pop("NOTCH_REPLY_ID")
        self.run_helper("deliver", "codex", input=json.dumps(dict(STOP, session_id=session.upper(), turn_id=turn)))
        receipts = list(self.inbox.glob("*.json"))
        self.assertEqual(len(receipts), 1)
        self.assertNotEqual(receipts[0].stem, marker)

    def test_concurrent_setup_and_symlinked_settings(self):
        self.claude.parent.mkdir()
        real_path = self.home / "dotfiles-settings"
        real_path.write_text('{"theme":"dark"}')
        self.claude.symlink_to(real_path)
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(lambda _: self.run_helper("install", "claude"), range(8)))
        self.assertTrue(self.claude.is_symlink())
        config = json.loads(real_path.read_text())
        groups = config["hooks"]["Stop"]
        self.assertEqual(len(groups), 1)
        # A user can put extra handlers into our group. Uninstall only our command.
        groups[0]["hooks"].append(OTHER)
        real_path.write_text(json.dumps(config))
        self.run_helper("remove", "claude")
        self.assertEqual(json.loads(real_path.read_text()), {"theme": "dark", "hooks": {"Stop": [{"hooks": [OTHER]}]}})

    def test_upgrade_keeps_stop_command_and_unrelated_configuration(self):
        self.run_helper("install", "codex")
        latest = json.loads(self.codex.read_text())
        original_stop = latest["hooks"]["Stop"]
        legacy = {"version": 1, "hooks": {"Stop": original_stop, "UserPromptSubmit": [{"hooks": [OTHER]}]}}
        self.codex.write_text(json.dumps(legacy))
        partial = json.loads(self.run_helper("inspect", "codex").stdout)
        self.assertTrue(partial["events"]["Stop"])
        self.assertFalse(partial["events"]["UserPromptSubmit"])
        self.assertEqual(self.run_helper("status", "codex").stdout.strip(), "not installed")
        self.run_helper("install", "codex")
        actual = json.loads(self.codex.read_text())
        self.assertEqual(actual["hooks"]["Stop"], original_stop)
        self.assertEqual(actual["hooks"]["UserPromptSubmit"][0], {"hooks": [OTHER]})
        self.assertTrue(all(json.loads(self.run_helper("inspect", "codex").stdout)["events"].values()))
        self.run_helper("remove", "codex")
        self.assertEqual(json.loads(self.codex.read_text()), {"version": 1, "hooks": {"UserPromptSubmit": [{"hooks": [OTHER]}]}})

    def test_activity_lifecycle_tool_progress_privacy_and_late_stop(self):
        activity = self.inbox.parent / "Activity"
        def send(provider, name, **fields):
            payload = dict(STOP, hook_event_name=name, **fields)
            self.run_helper("deliver", provider, input=json.dumps(payload))
        def active():
            return {item["source"]: item for f in activity.glob("*.json") if (item := json.loads(f.read_text()))}

        for provider in ("codex", "claude"):
            send(provider, "UserPromptSubmit", prompt="secret prompt", turn_id="first")
        self.assertEqual(set(active()), {"codex", "claude"})
        self.assertNotEqual(active()["codex"]["id"], active()["claude"]["id"])
        started = active()["codex"]["startedAt"]
        send("codex", "UserPromptSubmit", turn_id="first")
        send("codex", "PreToolUse", tool_name="Bash", tool_input={"command": "private arguments"}, turn_id="first")
        self.assertEqual(active()["codex"]["lastTool"], "Shell requested")
        self.assertEqual(active()["codex"]["startedAt"], started)
        self.assertNotIn("secret", json.dumps(active()))
        self.assertNotIn("private", json.dumps(active()))
        send("codex", "UserPromptSubmit", turn_id="second")
        send("codex", "Stop", turn_id="first")
        self.assertEqual(active()["codex"]["turnID"], "second")
        send("codex", "Interrupt", turn_id="second")
        self.assertEqual(set(active()), {"claude"})
        send("claude", "StopFailure")
        self.assertEqual(active(), {})
        self.assertEqual(len(list(self.inbox.glob("*.json"))), 1)

        send("claude", "UserPromptSubmit")
        send("claude", "PreToolUse", tool_name="unpublished confidential tool name")
        self.assertEqual(active()["claude"]["lastTool"], "Tool requested")
        send("claude", "Stop")
        self.assertEqual(active(), {})
        self.assertEqual(len(list(self.inbox.glob("*.json"))), 2)
        send("claude", "UserPromptSubmit")
        send("claude", "SessionEnd")
        self.assertEqual(active(), {})
        send("claude", "UserPromptSubmit", agent_id="subagent-id")
        self.assertEqual(active(), {})

    def test_app_update_refreshes_only_previously_installed_helper(self):
        installed = self.home / "Library/Application Support/Turnbell/bin/turnbell-hook"
        def refresh():
            subprocess.run([BINARY, "update-helper"], env=self.env, check=True, capture_output=True)
        refresh()
        self.assertFalse(installed.exists())
        self.run_helper("install", "claude")
        config = self.claude.read_bytes()
        installed.write_bytes(b"previous version")
        self.assertFalse(json.loads(self.run_helper("inspect", "claude").stdout)["helperCurrent"])
        refresh()
        self.assertEqual(installed.read_bytes(), BINARY.read_bytes())
        self.assertEqual(self.claude.read_bytes(), config)
        self.assertFalse(self.codex.exists())

    def test_default_locations_and_independent_removal(self):
        for key in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "TURNBELL_INBOX"):
            self.env.pop(key)
        for provider in ("codex", "claude"):
            self.run_helper("install", provider)
        self.assertTrue((self.home / ".codex/hooks.json").is_file())
        self.assertTrue((self.home / ".claude/settings.json").is_file())
        self.run_helper("remove", "codex")
        self.assertEqual(self.run_helper("status", "claude").stdout.strip(), "installed")
        self.run_helper("deliver", "claude", input=json.dumps(STOP))
        events = list((self.home / "Library/Application Support/Turnbell/Inbox").glob("*.json"))
        self.assertEqual(len(events), 1)


if __name__ == "__main__":
    unittest.main()
