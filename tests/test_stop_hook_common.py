"""stop_hook_common.sh log-line tests. Run: python3 -m unittest discover -s tests -p test_stop_hook_common.py"""

import datetime
import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

STOP_HOOK_COMMON = Path(__file__).resolve().parents[1] / "plugins/imbue-code-guardian/scripts/stop_hook_common.sh"

MESSAGE = 'say "hi" \\ to\ta\nnew\rline'


def _shells():
    """Every bash to test under: the one on PATH, and the system one where it is another build (macOS ships 3.2)."""
    found = {}
    for candidate in (shutil.which("bash"), "/bin/bash"):
        if candidate and Path(candidate).exists():
            found[str(Path(candidate).resolve())] = candidate
    return list(found.values())


class LogLineTests(unittest.TestCase):
    def test_a_log_line_is_json_stamped_with_the_utc_time_whatever_the_zone_and_locale(self):
        for shell in _shells():
            with self.subTest(shell=shell), tempfile.TemporaryDirectory() as temp:
                log = Path(temp) / "not yet made" / "stop_hook.jsonl"
                env = {
                    **os.environ,
                    "STOP_HOOK_LOG": str(log),
                    "STOP_HOOK_SCRIPT_NAME": "tester",
                    "TZ": "Pacific/Kiritimati",
                    "LC_ALL": "de_DE.UTF-8",
                }
                script = (
                    f"source {shlex.quote(str(STOP_HOOK_COMMON))}\n"
                    f"_log_to_file INFO {shlex.quote(MESSAGE)}\n"
                    '_log_to_file ERROR ""\n'
                    "echo $$"
                )
                before = datetime.datetime.now(datetime.timezone.utc)
                result = subprocess.run([shell, "-c", script], env=env, text=True, capture_output=True, timeout=20)
                after = datetime.datetime.now(datetime.timezone.utc)
                self.assertEqual(result.returncode, 0, result.stderr)

                lines = [json.loads(line) for line in log.read_text().splitlines()]
                self.assertEqual([(line["level"], line["message"]) for line in lines], [("INFO", MESSAGE), ("ERROR", "")])
                for line in lines:
                    self.assertEqual((line["type"], line["source"], line["pid"]), ("stop_hook", "tester", int(result.stdout)))
                    self.assertRegex(line["timestamp"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{9}Z$")
                    stamped = datetime.datetime.strptime(line["timestamp"][:26], "%Y-%m-%dT%H:%M:%S.%f").replace(
                        tzinfo=datetime.timezone.utc
                    )
                    self.assertLessEqual(before - datetime.timedelta(seconds=2), stamped)
                    self.assertLessEqual(stamped, after + datetime.timedelta(seconds=2))
                    self.assertTrue(re.fullmatch(r"evt-[0-9a-f]{32}", line["event_id"]), line["event_id"])
                self.assertNotEqual(lines[0]["event_id"], lines[1]["event_id"])


if __name__ == "__main__":
    unittest.main()
