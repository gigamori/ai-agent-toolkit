import os
import re

import pytest

_PKG_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_AGENTS_DIR = os.path.join(_PKG_ROOT, "agents")


def _load_agent_md(name):
    path = os.path.join(_AGENTS_DIR, name)
    with open(path, encoding="utf-8") as f:
        text = f.read()
    m = re.match(r"^---\r?\n(.*?)\r?\n---\r?\n(.*)$", text, re.DOTALL)
    assert m, f"{name}: missing frontmatter block"
    return m.group(1), m.group(2)


def _tools(frontmatter, name):
    for line in frontmatter.splitlines():
        if line.startswith("tools:"):
            return [t.strip() for t in line[len("tools:"):].split(",")]
    pytest.fail(f"{name}: no tools: line in frontmatter")


@pytest.mark.parametrize(
    "agent_md",
    ["wiki-ingest-apply.md", "wiki-lint.md", "wiki-ingest-extract.md"],
)
def test_frontmatter_tools_is_read_only(agent_md):
    frontmatter, _ = _load_agent_md(agent_md)
    tools = _tools(frontmatter, agent_md)
    assert "Bash" not in tools, f"{agent_md}: tools must not include Bash"
    assert tools == ["Read"], (
        f"{agent_md}: tools must be exactly ['Read'], got {tools}"
    )


@pytest.mark.parametrize("agent_md", ["wiki-ingest-apply.md", "wiki-lint.md"])
def test_body_has_no_bash_fence(agent_md):
    _, body = _load_agent_md(agent_md)
    assert "```bash" not in body, (
        f"{agent_md}: body must not contain a ```bash fence "
        "(verb execution belongs to the orchestrator command)"
    )


_REPLACED_FACETS = ("work performed", "outstanding items", "current state",
                    "objective", "intent changes")
_FLOOR_SURFACES = (
    ("templates", "SCHEMA.md"),
    ("agents", "wiki-ingest-extract.md"),
    ("agents", "wiki-lint.md"),
    ("llmwiki", "ingest", "transcript_floor.py"),
)


def _read(*parts):
    with open(os.path.join(_PKG_ROOT, *parts), encoding="utf-8") as f:
        return f.read()


def _flat(text):
    return " ".join(text.split())


def _unmet(*checks):
    return [label for label, holds in checks if not holds]


def _section(body, heading_pattern):
    m = re.search(heading_pattern + r".*?(?=^## |\Z)", body,
                  re.DOTALL | re.MULTILINE)
    return _flat(m.group(0)) if m else ""


def _transcript_profile(template):
    m = re.match(r"^---\n(.*?)\n---\n", template, re.DOTALL)
    assert m, "templates/SCHEMA.md must open with a frontmatter block"
    lines = m.group(1).split("\n")
    start = next(i for i, line in enumerate(lines)
                 if line.startswith("  transcript:"))
    preserve = next(line for line in lines[start + 1:]
                    if line.lstrip().startswith("preserve:"))
    return lines[start], preserve


_TRANSCRIPT_HEADING = r"^## Transcript: write the wiki's articles \(plugin-owned\)"
_ABOLISHED_MARK_WORDS = ("[不採用]", "[置換済み", "[実施", "[確認")
_OLD_RULE_PHRASES = ("nothing else", "one item per line", "Never record",
                     "Record four kinds", "Decide every item by one question",
                     "Search results on the docs site", "Rank by page views")
_STAGE1_SECTION_PHRASES = (
    ("it replaces the wiki entry with its facet list",
     "It replaces the wiki SCHEMA.md `transcript` entry, including its facet list "
     "and its rule for unapproved claims."),
    ("the editor frame", "You are the editor of this wiki."),
    ("the reader who has not read the conversation",
     "someone who has not read the conversation"),
    ("every line stays true when read later",
     "still true when someone reads it later"),
    ("every line reads correctly on its own", "reads correctly on its own"),
    ("a statement of now carries the date it rests on",
     "in the present tense with the date it rests on"),
    ("an event is a dated bullet line in the past tense",
     "`- YYYY-MM-DD: `, in the past tense"),
    ("an alternative not adopted is said to be so",
     "An alternative that was considered and not adopted is said to be so"),
    ("what stops being true goes to the task tracker",
     "belongs in the project's task tracker"),
    ("dates come from the turn heading",
     "`## Turn n [YYYY-MM-DD hh:mm:ss]` (UTC)"),
    ("the fixed conditions are introduced",
     "These hold whatever the content seems to call for:"),
    ("approval needs an explicit affirmative",
     "A proposal is a decision only when the deciding speaker approved it with an "
     "explicit affirmative."),
    ("silence is not approval",
     "Silence or the absence of objection is not approval."),
    ("no page about the conversation itself",
     "Make no page about the conversation itself"),
    ("the source path is stated on every page",
     "State the `raw_rel_path` of the source in plain prose on every page you "
     "write or update."),
    ("links go only to the catalog or touched",
     "Link `[[page-name]]` only to a page in the catalog or in this proposal's "
     "`touched`."),
    ("a narrowing sentence limits what is written",
     "write only what concerns it"),
    ("an empty proposal is allowed once",
     "return `\"touched\": []` and `\"edits\": []`"),
)


def test_template_transcript_entry_mirrors_the_stage1_section_and_the_schema_has_no_marks():
    template = _read("templates", "SCHEMA.md")
    entry, preserve = _transcript_profile(template)
    unmet = _unmet(
        *((f"the template preserve list drops `{facet}`", facet not in preserve)
          for facet in _REPLACED_FACETS),
        ("the template entry names the Stage1 file",
         "agents/wiki-ingest-extract.md" in entry),
        ("the template entry names the Stage1 section by its heading",
         "Transcript: write the wiki's articles" in entry),
        ("the template entry says it mirrors that section", "mirrors" in entry),
        ("the template has no item-marks section",
         not re.search(r"^## \d+\. Item marks", template, re.MULTILINE)),
        *((f"the template names no abolished mark word {word}", word not in template)
          for word in _ABOLISHED_MARK_WORDS),
    )
    assert not unmet, (
        "an older wiki SCHEMA.md still lists the replaced facets, so the template "
        "entry must follow the Stage1 section and the closed mark set must be "
        f"gone; unmet: {unmet}")


def test_stage1_transcript_section_writes_articles_for_a_reader_and_keeps_four_fixed_conditions():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    section = _section(body, _TRANSCRIPT_HEADING)
    unmet = _unmet(
        ("the article section exists", bool(section)),
        ("the old section heading is gone", "Transcript distillation" not in body),
        *((f"the section has: {label}", phrase in section)
          for label, phrase in _STAGE1_SECTION_PHRASES),
        *((f"the section no longer says {phrase!r}", phrase not in section)
          for phrase in _OLD_RULE_PHRASES),
        *((f"Stage1 names no abolished mark word {word}", word not in body)
          for word in _ABOLISHED_MARK_WORDS),
    )
    assert not unmet, (
        "the section conditions the model as the editor of articles for a reader "
        "and keeps only the four conditions that must win over the content; a "
        f"closed item list or a mark word drags the old frame back; unmet: {unmet}")


_HEADING_PARAGRAPH_OPENING = (
    "In a transcript headed `# CC Session transcript` or `# Pi Session transcript`, "
    "the line under each turn heading says where the turn came from.")


def test_stage1_heading_paragraph_is_tied_to_the_projectors_transcript_headings():
    from llmwiki.ingest import cc_log_project

    _, body = _load_agent_md("wiki-ingest-extract.md")
    section = _section(body, _TRANSCRIPT_HEADING)
    cc_source = _read("llmwiki", "ingest", "cc_log_project.py")
    pi_source = _read("llmwiki", "ingest", "pi_log_project.py")
    paragraph_at = section.find(_HEADING_PARAGRAPH_OPENING)
    unmet = _unmet(
        ("the paragraph opens with both transcript headings", paragraph_at >= 0),
        ("the cc projector writes that cc heading",
         '"# CC Session transcript"' in cc_source),
        ("the pi projector writes that pi heading",
         '"# Pi Session transcript"' in pi_source),
        ("it comes after the dates paragraph",
         0 <= section.find("into a date.") < paragraph_at),
        ("it comes before the fixed conditions",
         0 <= paragraph_at < section.find("These hold whatever the content seems")),
        *((f"it names the heading {heading}", heading in section[paragraph_at:])
          for heading in ("`**Human**:`", "`**Assistant**:`", "`**Subagent**:`",
                          "`**To a subagent**:`")),
        ("each heading it names is a projector speaker",
         all(name in cc_log_project.SPEAKERS
             for name in ("Human", "Assistant", "Subagent", "To a subagent"))),
        ("it says every other heading is not from that person",
         "marks a turn that did not come from that person."
         in section[paragraph_at:]),
    )
    assert not unmet, (
        "Stage1 reads the heading under each turn as the turn's origin, so the "
        "paragraph must name the headings the projectors really write; "
        f"unmet: {unmet}")


def test_stage1_condition_one_says_only_a_human_headed_turn_can_approve():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    section = _section(body, _TRANSCRIPT_HEADING)
    first = "A proposal is a decision only when the deciding speaker approved it with an explicit affirmative."
    added = ("In such a transcript, an affirmative in a turn not headed "
             "`**Human**:` is not that approval.")
    silence = "Silence or the absence of objection is not approval."
    unmet = _unmet(
        ("the added sentence is present once", section.count(added) == 1),
        ("it follows the first sentence and precedes the silence sentence",
         0 <= section.find(first) < section.find(added) < section.find(silence)),
        ("the section still has exactly four numbered conditions",
         len(re.findall(r"(?:^|\s)[1-4]\. (?=[A-Z])",
                        section[section.find("These hold whatever"):])) == 4),
    )
    assert not unmet, (
        "an affirmative that a subagent, another session or the harness wrote must "
        f"not turn a proposal into a decision; unmet: {unmet}")


def test_template_decision_floor_line_says_only_a_human_headed_turn_can_carry_it():
    template = _read("templates", "SCHEMA.md")
    lines = [line.strip() for line in template.splitlines()
             if line.strip().startswith(
                 "- record a decision only with an explicit affirmative token")]
    assert len(lines) == 1, (
        "the template must carry the decision-floor line exactly once")
    assert lines[0].endswith(
        "from the deciding speaker (in a session transcript, only a turn headed "
        "**Human** can carry it)"), (
        "the template mirrors the Stage1 condition, so its decision-floor line "
        "must say that only a Human-headed turn can carry the affirmative")
    assert ": " not in lines[0], (
        "a colon followed by a space would turn this YAML list item into a mapping")


def test_stage1_input_lists_catalog_path_and_names_the_section_that_replaces_the_wiki_entry():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    inputs = _section(body, r"^## Input")
    unmet = _unmet(
        ("the Input list exists", bool(inputs)),
        ("Input lists catalog_path", "`catalog_path`" in inputs),
        ("Input names the replacing section by its new heading",
         'section "Transcript: write the wiki\'s articles"' in inputs),
    )
    assert not unmet, (
        "Stage1 reads the existing pages from catalog_path and must find the "
        f"section that replaces the wiki's transcript entry; unmet: {unmet}")


def test_stage1_step_two_opens_with_the_existing_article_paragraph_for_every_doc_type():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    step_two = _section(body, r"^## Step 2")
    opening = "The wiki may already have an article on a subject."
    unmet = _unmet(
        ("Step 2 exists", bool(step_two)),
        ("the paragraph opens Step 2 ahead of the profile instruction",
         0 <= step_two.find(opening) < step_two.find("Apply the matched profile's")),
        ("it names the catalog at catalog_path",
         "The catalog at `catalog_path` lists the pages you can write" in step_two),
        ("it proposes an update instead of a new page",
         "propose `op: update` for it instead of a new page" in step_two),
        ("it keeps every existing dated line",
         "keep every existing dated line as it is" in step_two),
        ("it defines a dated line",
         "a dated line is a bullet line that starts with `YYYY-MM-DD`" in step_two),
        ("the later date is the current statement",
         "the statement with the later date is the current one" in step_two),
        ("an undecidable date keeps both and names the disagreement",
         "keep both and name the disagreement in `contradictions`" in step_two),
        ("a new page only for a subject that has none",
         "Propose a new page only for a subject that has none" in step_two),
        ("transcript hands over to the section above",
         'the section "Transcript: write the wiki\'s articles" above replaces'
         in step_two),
        ("Step 2 no longer carries the lint floor list",
         "lint floor" not in step_two),
        ("Step 2 no longer carries the decision-critical wording rule",
         "decision-critical" not in step_two),
    )
    assert not unmet, (
        "an existing article is edited, not duplicated, whatever the doc type, "
        f"and the dated lines it holds are never dropped; unmet: {unmet}")


def test_stage1_step_three_ends_with_the_review_sentence_before_the_return_line():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    flat = _flat(body)
    review = ("Before you return: read each line of each proposal as someone who "
              "has not read the source and does not know when the line was written. "
              "Fix any line that would mislead them, and add anything they would "
              "need that the source settles but no proposal holds.")
    seam_at = flat.find("Quarantine seam")
    review_at = flat.find(review)
    return_at = flat.find("Do not write anything.")
    unmet = _unmet(
        ("the review sentence is present once", flat.count(review) == 1),
        ("it comes after the quarantine seam note", 0 <= seam_at < review_at),
        ("it comes before the return line", 0 <= review_at < return_at),
        ("the return line ends the definition",
         flat.endswith("(bare, `json.loads`-able) to the orchestrator.")),
    )
    assert not unmet, (
        "the review is the last act before the model returns, so it sits at the "
        f"end of Step 3; unmet: {unmet}")


def test_stage2_copies_dated_lines_exactly_and_says_the_engine_adds_back_a_dropped_one_under_a_fixed_heading():
    _, body = _load_agent_md("wiki-ingest-apply.md")
    flat = _flat(body)
    unmet = _unmet(
        ("it copies a dated line exactly as it is",
         "copy a line that starts with a date (`- YYYY-MM-DD: `) exactly as it is"
         in flat),
        ("it uses the entry title and summary",
         "Use the entry's `title` as the page title and its `summary` as the first "
         "paragraph" in flat),
        ("it states the raw source path once in plain prose",
         "state in plain prose, once on the page, the `raw/\u2026` source path the "
         "proposal names" in flat),
        ("on update every dated line of the existing page stays unchanged",
         "every line in it that starts with a date stays in the new page unchanged"
         in flat),
        ("it no longer says a page that drops one is rejected",
         "rejects a page that drops one" not in flat),
        ("it says the engine adds back a dated line the returned page leaves out, "
         "at the end of the page under the fixed heading",
         "The engine adds back any such line that the page you return leaves out, "
         "at the end of the page under `## Earlier dated lines`." in flat),
        ("the Step 2 gate list names no history_dropped gate",
         "history_dropped" not in body),
        ("it still honors the contradictions",
         "Honor the blob's `contradictions`" in flat),
        ("Stage2 no longer lists the marks", "The marks are" not in flat),
        *((f"Stage2 names no abolished mark word {word}", word not in body)
          for word in _ABOLISHED_MARK_WORDS),
    )
    assert not unmet, (
        "a dated line the proposal or the existing page holds must reach the new "
        "page unchanged; a line the page leaves out is not a rejection but is put "
        f"back by the engine under a fixed heading; unmet: {unmet}")


def test_floor_surfaces_no_longer_demote_to_outstanding_items():
    demotion = re.compile(r'"intent changes"\s+or\s+"outstanding items"')
    texts = {"/".join(parts): _read(*parts) for parts in _FLOOR_SURFACES}
    unmet = _unmet(
        *((f"{name} no longer demotes to outstanding items",
           not demotion.search(text)) for name, text in texts.items()),
        *((f"{name} names no abolished mark word {word}", word not in text)
          for name, text in texts.items() for word in _ABOLISHED_MARK_WORDS),
        *((f"{name} names no abolished facet `decisions`", "`decisions`" not in text)
          for name, text in texts.items()),
        ("the lint agent sends the reader to the raw transcript",
         "check the approval in the raw transcript"
         in _flat(texts["agents/wiki-lint.md"])),
    )
    assert not unmet, (
        "a distilled page does not quote the approval, so lint must send the "
        "reader to the raw transcript rather than tell them to drop the "
        f"decision; unmet: {unmet}")


def test_stage1_contract_sets_no_page_quota_and_carries_preview_fields():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    m = re.search(r"^- `touched`.*?(?=^- `)", body, re.DOTALL | re.MULTILINE)
    touched = m.group(0) if m else ""
    blocks = re.findall(r"```json\n(.*?)\n```", body, re.DOTALL)
    unmet = _unmet(
        ("the output contract describes the touched field", m is not None),
        ("touched sets no tilde count target", not re.search(r"~\s*\d", touched)),
        ("touched sets no numeric count range",
         not re.search(r"\d+\s*[\u2013-]\s*\d+", touched)),
        ("an empty proposal is stated as a valid answer",
         '"touched": []' in body),
        ("the output example carries title and summary",
         any('"title"' in b and '"summary"' in b for b in blocks)),
        ("touched does not tell the model to pad", "do not pad" not in touched),
    )
    assert not unmet, (
        "a page-count target is read as a quota and pads a short input, and the "
        f"preview needs a title and summary per page; unmet: {unmet}")


def test_stage2_reads_the_page_at_the_wiki_root_and_updates_it_whatever_the_op_says():
    _, body = _load_agent_md("wiki-ingest-apply.md")
    flat = _flat(body)
    unmet = _unmet(
        ("the list of what the orchestrator passes names the wiki root",
         "and the wiki root" in flat),
        ("it Reads the page at the wiki root for each path of its cluster",
         "Read `<wiki root>/<rel_path>`" in flat),
        ("an existing page is written as an update whatever op says",
         "write the entry as an update of that page, whatever its `op` says" in flat),
        ("it reads only its own cluster's paths",
         "only your own cluster's paths" in flat),
        ("op no longer tells new from update", "`op` tells new vs update" not in flat),
        ("the read is no longer tied to op: update", "On `op: update`, Read" not in flat),
        ("the dated-line sentence is kept",
         "every line in it that starts with a date stays in the new page unchanged"
         in flat),
    )
    assert not unmet, (
        "a page that is already there is updated, not replaced, whatever Stage1 wrote "
        f"in op; unmet: {unmet}")


def test_stage1_says_title_and_summary_serve_a_document_ingest_approval_too():
    _, body = _load_agent_md("wiki-ingest-extract.md")
    flat = _flat(body)
    assert ("on a whole-session filing and on a document ingest (unless the user waived "
            "it) the orchestrator shows them for approval before Stage2") in flat, (
        "title and summary are required because a document ingest shows them too, "
        "not only a whole-session filing")
