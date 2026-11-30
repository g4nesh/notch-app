#!/usr/bin/env python3
"""Framed Chrome messages against the shipped helper, using a temporary state directory."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import unittest

HOST = sys.argv.pop(1)
ORIGIN = "chrome-extension://dodhlgagbfelkankchplgnhkpkelligh/"


def frame(data):
    payload = json.dumps(data).encode()
    return struct.pack("=I", len(payload)) + payload


class ChromeBridgeTest(unittest.TestCase):
    def test_live_frames_are_atomic_private_and_cleaned_up(self):
        with tempfile.TemporaryDirectory() as directory:
            with subprocess.Popen([HOST, ORIGIN], env={**os.environ, "NOTCH_CHROME_STATE_DIR": directory},
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE) as host:
                path = Path(directory) / f"{host.pid}.json"

                def state(**fields):
                    message = {"version": 1, "youtubePlaying": True, "otherAudible": False,
                               "youtubeTabs": 1, **fields}
                    return frame(message)

                playing = state()
                host.stdin.write(playing[:2])
                host.stdin.flush()
                host.stdin.write(playing[2:])
                host.stdin.flush()
                size, = struct.unpack("=I", host.stdout.read(4))
                self.assertEqual(json.loads(host.stdout.read(size)), {"ready": True})
                initial = json.loads(path.read_bytes())
                self.assertTrue(initial["youtubePlaying"])
                self.assertIsNone(initial.get("lastYouTubeStop"))
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                host.stdin.write(state(youtubePlaying=False, otherAudible=True))
                host.stdin.flush()
                stop = time.monotonic() + 2
                while (snapshot := json.loads(path.read_bytes()))["youtubePlaying"] and time.monotonic() < stop:
                    time.sleep(.002)
                self.assertFalse(snapshot["youtubePlaying"])
                self.assertTrue(snapshot["otherAudible"])
                self.assertLess(abs(time.time() - snapshot["lastYouTubeStop"]), 2)
                host.stdin.close()
                self.assertEqual(host.wait(timeout=2), 0)
                self.assertFalse(path.exists())

    def test_truncated_frames_and_unexpected_origins_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            env = {**os.environ, "NOTCH_CHROME_STATE_DIR": directory}
            for origin, payload in [(ORIGIN, struct.pack("=I", 48) + b"{}"),
                                    ("chrome-extension://wrong/", b""), (ORIGIN, struct.pack("=I", 9000))]:
                result = subprocess.run([HOST, origin], input=payload, capture_output=True, env=env, timeout=2)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(list(Path(directory).iterdir()), [])


if __name__ == "__main__":
    unittest.main()
