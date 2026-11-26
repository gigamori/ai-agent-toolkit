"""Claude Code decision cards. Real cards are disabled outside isolated probes."""
from __future__ import annotations

import hashlib
import json
import os
import re
import secrets
from pathlib import Path

from . import decision

_MARKER = re.compile(r"^wfrun-decision: ([\w.-]+) ([^\r\n]+)$", re.MULTILINE)
_PLACEHOLDERS = ("Answer later", "Skip for now")


def _hash(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def _pre_result(reason: str, updated: dict | None = None) -> dict:
    output = {"hookEventName": "PreToolUse",
              "permissionDecision": "ask" if updated else "deny",
              "permissionDecisionReason": reason}
    if updated:
        output["updatedInput"] = updated
    return {"hookSpecificOutput": output}


def _post_result(message: str) -> dict:
    return {"hookSpecificOutput": {"hookEventName": "PostToolUse",
                                   "updatedToolOutput": message}}


def _marker(event: dict):
    try:
        question = event["tool_input"]["questions"][0]["question"]
        return _MARKER.search(question)
    except (TypeError, KeyError, IndexError):
        return None


def _probe_root() -> Path | None:
    # No production enablement until the host's two asymmetric failure paths
    # and the parent input after compaction and resume have been observed.
    path = Path(os.environ.get("WFRUN_CC_DECISION_PROBE_ROOT", ""))
    return path.resolve() if path.is_absolute() and path.is_dir() else None


def _binding_file(root: Path | None, event: dict) -> Path | None:
    identity = [event.get(k) for k in ("session_id", "tool_use_id")]
    if root is None or not all(isinstance(v, str) and v for v in identity):
        return None
    return root / f".decision-card-{_hash(json.dumps(identity))}.json"


def _pre(marker, root, binding) -> dict:
    step, directory = marker.groups()
    run = Path(directory)
    if (binding is None or not run.is_absolute()
            or not run.resolve().is_relative_to(root)):
        return _pre_result(decision.presentation_result("unpresentable", "unverified-host"))
    view = decision.view_pending(run, step)
    if len(view["options"]) > 4:
        return _pre_result(decision.presentation_result("unpresentable", "too-many-options"))
    if view["kind"] == decision.APPROVAL:
        return _pre_result(decision.presentation_result("unpresentable", "approval-card-unverified"))
    labels = {f"Option {i['number']}" + (" (recommended)" if i["number"] == view["recommendation"] else ""):
              str(i["number"]) for i in view["options"]}
    options = [{"label": label, "description": item["text"]}
               for label, item in zip(labels, view["options"])]
    question = f"{view['reason']}\n\n{view['question']}"
    if view["kind"] == decision.FREE_INPUT:
        question += "\nEnter the requested input in Other."
        options = [{"label": label, "description": "Leave this decision unanswered."}
                   for label in _PLACEHOLDERS]
    nonce = secrets.token_hex(16)
    question += f"\n\n{marker.group()}\nCard: {nonce}"
    record = {"run": str(run.resolve()), "step": step, "rid": view["request_id"],
              "digest": view["digest"], "question": _hash(question), "labels": labels}
    with binding.open("x", encoding="utf-8") as stream:
        json.dump(record, stream)
    return _pre_result("Display the pending workflow decision.", {"questions": [{
        "question": question, "header": "Decision", "options": options, "multiSelect": False,
    }]})


def _post(binding, event) -> str:
    if binding is None or not binding.is_file():
        return decision.presentation_result("cancelled")
    used = binding.with_suffix(".used")
    try:
        used.touch(exist_ok=False)
    except FileExistsError:
        return decision.presentation_result("cancelled")
    record = json.loads(binding.read_text(encoding="utf-8"))
    response = event.get("tool_response")
    if not isinstance(response, dict) or response.get("reason"):
        return decision.presentation_result("cancelled")
    answers = response.get("answers")
    if not isinstance(answers, dict) or len(answers) != 1:
        return decision.presentation_result("cancelled")
    question, value = next(iter(answers.items()))
    if _hash(question) != record["question"] or not isinstance(value, str) or not value.strip():
        return decision.presentation_result("cancelled")
    view = decision.view_pending(record["run"], record["step"], record["rid"])
    if view["digest"] != record["digest"]:
        return decision.presentation_result("error", "request-changed")
    if value in record["labels"]:
        option = record["labels"][value]
        note = (response.get("annotations") or {}).get(question, {}).get("notes", "")
    elif value in _PLACEHOLDERS and view["kind"] == decision.FREE_INPUT:
        return decision.presentation_result("cancelled")
    else:
        option, note = "none", value
    target = decision.write_presented_answer(record["run"], record["step"], record["rid"],
                                             record["digest"], option, note)
    return decision.presentation_result("answered", target)


def handle(phase: str, event: dict) -> dict | None:
    marker = _marker(event)
    root = _probe_root()
    binding = _binding_file(root, event)
    if phase == "pre" and marker is None:
        return None
    if phase == "post" and marker is None and not (binding and binding.is_file()):
        return None
    try:
        if phase == "pre":
            return _pre(marker, root, binding)
        return _post_result(_post(binding, event))
    except decision.PresentationError as exc:
        message = decision.presentation_result(exc.status, exc.path or exc.kind)
    except Exception:
        message = decision.presentation_result("error", "hook")
    return _pre_result(message) if phase == "pre" else _post_result(message)
