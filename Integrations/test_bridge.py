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
    "last_assistant_message": "private response",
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
                self.assertEqual(set(event), {"id", "source", "project", "finishedAt", "sessionID"})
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
