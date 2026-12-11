# Guide for Creating SubAgent Delegation Skills

Process guide for /create-skill when creating skills that involve SubAgent delegation.

## Applicability

Apply this guide when any of the following conditions are met:

- The workflow delivers more than one thing, each of which may be judged, sent back or redone on its own
- Parts of the work need knowledge that hardly overlaps, so one session holding both would muddle its judgment
- Tasks are large enough to exhaust the main thread's context
- Parallel execution would improve efficiency

## Reference Files

| File | Purpose |
|------|---------|
| `subagent-protocol.md` | Protocol (B). create-skill's authoring reference (not copied into generated skills) |
| `prompt.md` | Prompt Template stub (C). Copy and fill in per task type |

## Creation Process

### Step 1: Understand the Workflow

Confirm the following with the user:

- What is the purpose of this skill?
- What are the inputs (data files, documents, code, etc.)?
- What is the expected final output?
- What is the general flow of the workflow?

### Step 2: Task Decomposition

Decompose the workflow into task types. A task type = a unit of work handled by a single SubAgent invocation.

A SubAgent starts with nothing but its prompt and the files it names. Each task type costs a session's fixed overhead and a hand-over: what the SubAgent needs must be written into its task description, and what the writing leaves out, the SubAgent gets wrong. So work stays in one task type unless a reason below separates it. Draw a boundary between two task types only for one of these reasons:

| Reason | Split when |
|--------|------------|
| deliverable | the two deliver different things, so one can be judged, sent back or redone without the other |
| context | the two need knowledge that hardly overlaps, and holding both in one session would muddle its judgment |
| parallel | running them side by side is worth it, and they touch nothing in common |
| deadline | merged, the work would not fit one session's time limit |
| user | the user asked for this split |

None of these is a reason: that files or parts are independent; a point where the SubAgent could stop and report (write it into the task as a condition to stop at); that an input document splits its sections or steps; a line that only says how another line's result is checked or when it is done (put it in that line's task type: a task type checks its own result).

Present to the user, with the reason for every boundary, and obtain agreement:

```
Proposed task types:
1. {task-type-a}: {what it does}
2. {task-type-b}: {what it does} (split from a: {reason and its substance})
3. (Integration): {if cross-validation / final output is needed}

Dependencies:
- {task-type-a} and {task-type-b} touch nothing in common and parallel pays (can run in parallel)
- Integration runs after all tasks complete
```

### Step 3: Design Each Task Type

Determine the following for each task type through dialogue with the user.

#### 3a. role

- What kind of specialist is this task type's SubAgent?
- What is it responsible for and what is out of scope?

#### 3b. rules

- What are the quality criteria (accuracy, completeness, reproducibility, etc.)?
- What is prohibited (no guessing, no data modification, etc.)?
- What are the output format constraints?

#### 3c. procedure

- Step-by-step instructions
- Is each step specific and verifiable?
- Are verification/confirmation steps included?
- Are tool usage points clearly identified?

#### 3d. tools

- Tools, commands, and APIs to use
- How to invoke them, where to find documentation
- Omit if not needed

#### 3e. task_description schema

- What information items should be included in each subtask description?
- Examples: issue name, target variables, analysis perspective, etc.

### Step 4: Runtime Design

Determine the following:

- Information to include in Context Handoff (agreements, term definitions, task decomposition results, etc.)
- Naming convention for output_file_path
- Whether Integration is needed and how to execute it
    - Cross-validation perspectives
    - Final output format
    - Execute on main thread or delegate to SubAgent

### Step 5: File Generation

Generate in the following order:

1. Create skill_dir
2. Create a directory for each task type
3. Copy `prompt.md` to each directory
4. Fill in domain-specific content from Step 3 into each prompt.md
5. If delegating Integration to a SubAgent, create an Integration directory as well
6. Generate SKILL.md (see template below)

Generated skills do NOT receive a copy of `subagent-protocol.md`; it is create-skill's authoring reference, and its structural conventions are applied directly when filling in each prompt.md.

### Step 6: Verification

- Does each prompt.md follow the structural conventions in create-skill's `subagent-protocol.md`?
- Are runtime variables `{context_handoff_path}`, `{task_description}`, `{output_file_path}` correctly placed?
- Does a `<constraints>` section exist in every prompt.md?
- Does SKILL.md list all task types and naming conventions?

## SKILL.md Template

```markdown
---
name: {skill-name}
description: {description}
---

# {Skill Name}

## Overview
{Purpose and target of the skill}

## Input
{Types and formats of input}

## SubAgent Delegation

Task types:
- {task-type-a}: {overview}
- {task-type-b}: {overview}

Runtime variables:
- Information to include in task_description: {list items}
- Naming convention for output_file_path: {convention}

## Discovery
{What the main thread does first: requirements confirmation, task decomposition, Context Handoff creation}

## Final Output
{Format and destination of the final deliverable}
```
