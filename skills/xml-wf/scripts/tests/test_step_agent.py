import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from wfrun import ccdeny  # noqa: E402

_SKILL = Path(__file__).resolve().parents[2]
_AGENT = _SKILL / "subagents" / "xml-wf-step.md"
_DOCS = _SKILL.parents[1] / "docs" / "skills" / "xml-wf"
_ALLOWED_KEYS = {"name", "description", "disallowedTools"}
_WIDENING_KEYS = ("tools", "model", "permissionMode", "hooks", "mcpServers", "skills")


def _frontmatter(text: str) -> dict[str, str]:
    lines = text.splitlines()
    if not lines or lines[0] != "---":
        return {}
    fields = {}
    for line in lines[1:]:
        if line == "---":
            return fields
        key, sep, value = line.partition(":")
        if sep and not line.startswith(" "):
            fields[key.strip()] = value.strip()
    return {}


def agent_problems(text: str, file_stem: str) -> list[str]:
    fields = _frontmatter(text)
    if not fields:
        return ["no frontmatter"]
    problems = []
    if fields.get("name") != file_stem:
        problems.append(f"name {fields.get('name')!r} is not the file name {file_stem!r}")
    for key in sorted(set(fields) - _ALLOWED_KEYS):
        problems.append(f"key {key!r} is not allowed")
    for key in _WIDENING_KEYS:
        if key in fields:
            problems.append(f"widening key {key!r} is set")
    denied = [part.strip() for part in fields.get("disallowedTools", "").split(",")]
    if "Agent" not in denied:
        problems.append("disallowedTools does not list Agent")
    if "Skill" in denied:
        problems.append("disallowedTools lists Skill")
    if not fields.get("description"):
        problems.append("no description")
    return problems


_GOOD = ("---\nname: xml-wf-step\ndescription: d\ndisallowedTools: Agent\n---\n\nbody\n")


class TestAgentProblems(unittest.TestCase):
    def test_a_definition_that_withholds_only_agent_has_no_problem(self):
        self.assertEqual(agent_problems(_GOOD, "xml-wf-step"), [])

    def test_each_bad_definition_is_reported(self):
        cases = {
            "no Agent": _GOOD.replace("disallowedTools: Agent", "disallowedTools: Bash"),
            "also Skill": _GOOD.replace("disallowedTools: Agent", "disallowedTools: Agent, Skill"),
            "tools set": _GOOD.replace("disallowedTools: Agent", "disallowedTools: Agent\ntools: Read"),
            "model set": _GOOD.replace("disallowedTools: Agent", "disallowedTools: Agent\nmodel: opus"),
            "other name": _GOOD.replace("name: xml-wf-step", "name: other"),
            "no frontmatter": "body only\n",
        }
        for label, text in cases.items():
            with self.subTest(label=label):
                self.assertTrue(agent_problems(text, "xml-wf-step"), label)


class TestBundledStepAgent(unittest.TestCase):
    def test_the_bundled_definition_withholds_only_agent(self):
        text = _AGENT.read_text(encoding="utf-8")
        self.assertEqual(agent_problems(text, _AGENT.stem), [])

    def test_the_name_is_the_one_wfrun_checks_a_step_against(self):
        self.assertEqual(_AGENT.stem, ccdeny.STEP_AGENT)
        self.assertEqual(_frontmatter(_AGENT.read_text(encoding="utf-8"))["name"],
                         ccdeny.STEP_AGENT)

    def test_run_llm_names_the_agent_it_delegates_to(self):
        text = (_SKILL / "references" / "run-llm.md").read_text(encoding="utf-8")
        self.assertIn(f'subagent_type: "{ccdeny.STEP_AGENT}"', text)
        self.assertIn(f"- {ccdeny.STEP_AGENT}:", text)

    def test_both_readmes_give_the_install_command_for_this_file(self):
        if not _DOCS.is_dir():
            self.skipTest("the skill is outside the repository, so its docs are not here")
        for name in ("README.md", "README_ja.md"):
            with self.subTest(name=name):
                text = (_DOCS / name).read_text(encoding="utf-8")
                self.assertIn("skills/xml-wf/subagents/xml-wf-step.md", text)
                self.assertIn("agents/xml-wf-step.md", text)


if __name__ == "__main__":
    unittest.main()
