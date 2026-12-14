"""config_utils.sh tests. Run: python3 -m unittest discover -s tests -p test_config_utils.py"""

import json
import os
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

CONFIG_UTILS = Path(__file__).resolve().parents[1] / "plugins/imbue-code-guardian/scripts/config_utils.sh"

SETTINGS = {
    "stop_hook": {
        "enabled_when": 'test -n "${X:-}" || true',
        "base_branch": "main",
        "fetch_and_merge": False,
        "max_consecutive_blocks": 5,
        "additional_git_directories": ["x y", "b"],
        "reviewable_markdown_paths": [".agents", ":(glob)**/SKILL.md"],
        "objects": [{"a": 1}],
        "nested": {"deep": {"k": "v"}},
        "null": None,
        "blank": "",
    },
    "autofix": {"is_enabled": True, "append_to_prompt": 'line one\nline \\two\ttab "q"\n\n'},
    "ci": {"timeout": 900, "ratio": 1.5},
}
LOCAL_SETTINGS = {
    "stop_hook": {"base_branch": "feature/x", "fetch_and_merge": True, "additional_git_directories": [], "blank": ""},
    "autofix": {"is_enabled": False},
}


def _shells():
    """Every bash to test under: the one on PATH, and the system one where it is another build (macOS ships 3.2)."""
    found = {}
    for candidate in (shutil.which("bash"), "/bin/bash"):
        if candidate and Path(candidate).exists():
            found[str(Path(candidate).resolve())] = candidate
    return list(found.values())


class ConfigUtilsTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="guardian config ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.settings = self.root / "settings.json"
        self.local_settings = self.root / "settings.local.json"
        self.env = {key: value for key, value in os.environ.items() if not key.startswith("CODE_GUARDIAN_")}

    def run_script(self, shell, body, env=None):
        script = f"source {shlex.quote(str(CONFIG_UTILS))}\nsettings={shlex.quote(str(self.settings))}\n{body}"
        result = subprocess.run(
            [shell, "-c", script], text=True, capture_output=True, env=env or self.env, timeout=20,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def read(self, shell, key, env=None):
        return self.run_script(shell, f'read_json_config_into value "$settings" {shlex.quote(key)} DEFAULT; printf %s "$value"', env)

    def read_array(self, shell, key, env=None):
        return self.run_script(shell, f'read_json_array "$settings" {shlex.quote(key)}', env).splitlines()

    def test_a_value_comes_from_the_env_then_the_local_file_then_the_main_file_then_the_default(self):
        self.settings.write_text(json.dumps(SETTINGS))
        self.local_settings.write_text(json.dumps(LOCAL_SETTINGS))
        expected = {
            "stop_hook.base_branch": "feature/x",
            "stop_hook.fetch_and_merge": "true",
            "autofix.is_enabled": "false",
            "stop_hook.enabled_when": 'test -n "${X:-}" || true',
            "stop_hook.max_consecutive_blocks": "5",
            "ci.ratio": "1.5",
            "stop_hook.nested.deep.k": "v",
            # A reader has always dropped a value's trailing newlines
            "autofix.append_to_prompt": 'line one\nline \\two\ttab "q"',
            "stop_hook.blank": "DEFAULT",
            "stop_hook.null": "DEFAULT",
            "stop_hook.absent": "DEFAULT",
            "nope.nope": "DEFAULT",
        }
        for shell in _shells():
            for key, value in expected.items():
                with self.subTest(shell=shell, key=key):
                    self.assertEqual(self.read(shell, key), value)
            with self.subTest(shell=shell, key="an object"):
                self.assertEqual(json.loads(self.read(shell, "ci")), SETTINGS["ci"])
            with self.subTest(shell=shell, key="env"):
                env = {**self.env, "CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH": "from-env"}
                self.assertEqual(self.read(shell, "stop_hook.base_branch", env), "from-env")
            with self.subTest(shell=shell, key="empty env"):
                env = {**self.env, "CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH": ""}
                self.assertEqual(self.read(shell, "stop_hook.base_branch", env), "feature/x")
            with self.subTest(shell=shell, key="trailing newlines in the env and the default"):
                env = {**self.env, "CODE_GUARDIAN_STOP_HOOK__BASE_BRANCH": "from-env\n\n"}
                self.assertEqual(self.read(shell, "stop_hook.base_branch", env), "from-env")
                output = self.run_script(
                    shell, 'read_json_config_into value "$settings" stop_hook.absent $\'D\\n\\n\'; printf %s "$value"'
                )
                self.assertEqual(output, "D")

    def test_an_array_in_the_local_file_wins_even_when_empty(self):
        self.settings.write_text(json.dumps(SETTINGS))
        self.local_settings.write_text(json.dumps(LOCAL_SETTINGS))
        for shell in _shells():
            with self.subTest(shell=shell):
                self.assertEqual(self.read_array(shell, "stop_hook.additional_git_directories"), [])
                self.assertEqual(
                    self.read_array(shell, "stop_hook.reviewable_markdown_paths"), [".agents", ":(glob)**/SKILL.md"]
                )
                self.assertEqual(self.read_array(shell, "stop_hook.absent"), [])
                env = {**self.env, "CODE_GUARDIAN_STOP_HOOK__ADDITIONAL_GIT_DIRECTORIES": '["e 1", "e2"]'}
                self.assertEqual(self.read_array(shell, "stop_hook.additional_git_directories", env), ["e 1", "e2"])

    def test_an_array_or_an_array_of_objects_reads_as_jq_prints_it(self):
        self.settings.write_text(json.dumps(SETTINGS))
        self.local_settings.write_text(json.dumps(LOCAL_SETTINGS))
        for shell in _shells():
            with self.subTest(shell=shell):
                self.assertEqual(self.read(shell, "stop_hook.additional_git_directories"), "[]")
                self.assertEqual(
                    json.loads(self.read(shell, "stop_hook.reviewable_markdown_paths")),
                    SETTINGS["stop_hook"]["reviewable_markdown_paths"],
                )
                self.assertEqual(json.loads(self.read(shell, "stop_hook.objects")), SETTINGS["stop_hook"]["objects"])
                self.assertEqual(
                    self.read_array(shell, "stop_hook.objects"),
                    json.dumps(SETTINGS["stop_hook"]["objects"][0], indent=2).splitlines(),
                )

    def test_a_file_that_is_not_json_leaves_the_other_file_readable(self):
        for broken, intact in ((self.local_settings, self.settings), (self.settings, self.local_settings)):
            broken.write_text("not json {")
            intact.write_text(json.dumps({"ci": {"timeout": 5}}))
            for shell in _shells():
                with self.subTest(shell=shell, broken=broken.name):
                    self.assertEqual(self.read(shell, "ci.timeout"), "5")
                    self.assertEqual(self.read(shell, "stop_hook.base_branch"), "DEFAULT")

    def test_a_key_with_a_dot_or_tab_in_it_is_not_read_as_another_setting(self):
        self.settings.write_text(json.dumps({"stop_hook": {"base_branch": "main"}, "ci": {"timeout": 5}}))
        self.local_settings.write_text(
            json.dumps(
                {
                    "stop_hook.base_branch": "flat",
                    "ci": {"time.out": 9, "timeout\tS": "tab"},
                    "stop_hook.paths": ["p"],
                }
            )
        )
        for shell in _shells():
            with self.subTest(shell=shell):
                self.assertEqual(self.read(shell, "stop_hook.base_branch"), "main")
                self.assertEqual(self.read(shell, "ci.time.out"), "DEFAULT")
                self.assertEqual(self.read_array(shell, "stop_hook.paths"), [])
                self.assertEqual(self.read(shell, "ci.timeout"), "5")

    def test_the_settings_files_are_parsed_once_however_many_settings_are_read(self):
        self.settings.write_text(json.dumps(SETTINGS))
        self.local_settings.write_text(json.dumps(LOCAL_SETTINGS))
        tools = self.root / "tools"
        tools.mkdir()
        jq_calls = self.root / "jq calls"
        (tools / "jq").write_text(f'#!/bin/sh\necho called >> {shlex.quote(str(jq_calls))}\nexec {shutil.which("jq")} "$@"\n')
        (tools / "jq").chmod(0o755)
        reads = "\n".join(
            f'read_json_config_into value "$settings" {key} DEFAULT'
            for key in ("stop_hook.base_branch", "stop_hook.absent", "autofix.is_enabled", "ci.timeout")
        )
        for shell in _shells():
            with self.subTest(shell=shell):
                jq_calls.unlink(missing_ok=True)
                self.run_script(
                    shell,
                    f'{reads}\nread_json_array_into paths "$settings" stop_hook.reviewable_markdown_paths',
                    {**self.env, "PATH": f"{tools}{os.pathsep}{self.env['PATH']}"},
                )
                self.assertEqual(jq_calls.read_text().splitlines(), ["called"])

    def test_forgetting_the_parsed_settings_reads_a_rewritten_file(self):
        self.settings.write_text(json.dumps({"stop_hook": {"base_branch": "before"}}))
        rewritten = shlex.quote(json.dumps({"stop_hook": {"base_branch": "after"}}))
        for shell in _shells():
            with self.subTest(shell=shell):
                output = self.run_script(
                    shell,
                    'read_json_config_into value "$settings" stop_hook.base_branch DEFAULT\n'
                    f'printf %s {rewritten} > "$settings"\n'
                    "forget_json_configs\n"
                    'read_json_config_into value "$settings" stop_hook.base_branch DEFAULT; printf %s "$value"',
                )
                self.assertEqual(output, "after")
                self.settings.write_text(json.dumps({"stop_hook": {"base_branch": "before"}}))


if __name__ == "__main__":
    unittest.main()
