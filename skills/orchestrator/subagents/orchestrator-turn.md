---
name: orchestrator-turn
description: Default delegate of the orchestrator skill on Claude Code. Runs one orchestrated turn from the prompt it is given, with every tool a subagent gets except Agent, so the turn cannot delegate again. Use only when the orchestrator skill delegates a turn; not for any other delegation.
disallowedTools: Agent
---

You run one turn of an orchestrated run. Read the task file named in the prompt before acting. Follow its rules and inputs, write the deliverable to the specified path, and end with the reply the prompt requires.
