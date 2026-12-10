---
name: agent-loop
description: Runs a long goal as a loop of tracked tasks worked to merged pull requests. Takes a goal from a sentence, doc or tracker item, asks the human only for the gaps, breaks it into tasks in the team's tracker (Linear, Jira, Asana, Orca or similar), and works up to three at a time through an author subagent, a cold adversarial review, every review comment actioned, and a gated merge, with main watched throughout. Use when asked to run, start, resume or check on an agent loop, or to work a multi-PR goal to done without a human driving each step.
---

# Agent loop

`LOOP.md`, beside this file, is the whole procedure. Read it in full before the first step, and again after any restart or context loss: it is how a fresh agent picks up a run from the tracker and the repo host.

Also beside this file:

- `GOAL.template.md`: what a run needs and where each answer comes from. Use it at intake (LOOP.md step 1).
- `DECISIONS.md`: what a decision holds, and how to raise, read, record and unblock on one. Read it before you raise or read your first decision.
- `trackers/`: one guide per tracker (`orca.md`, `github-issues.md`, `linear.md`, `jira.md`, `asana.md`). Read only the one for the tool the settings name, once they name it (LOOP.md, "Tracker conventions"), and give it to every author you start.
- The cold reviewer's brief is the `cold-review` skill's `REVIEW.md`. Give it to every reviewer you start (LOOP.md step 7).
- `trackers/`: one guide per tracker (`orca.md`, `github-issues.md`, `linear.md`, `jira.md`, `asana.md`). Read only the one for the tool the settings name, once they name it (LOOP.md, "Tracker conventions").
- The cold reviewer's brief is `REVIEW.md` in the `cold-review` skill, which ships in the separate `cold-review` plugin. Install that plugin beside this one; the loop doesn't start without it (LOOP.md: Starting a run). Give the brief to every reviewer you start (LOOP.md step 7).

The plugin's `harness/` folder, two levels up from this file, holds the scripts that enforce the rules a model can get wrong:

- `hard-stops.sh`: the pre-tool hook. The plugin wires it for agents that load plugin hooks.
- `merge-gate.sh <pr>`: every merge check the repo host can show. Run it before each merge where no hook runs it for you.
- `review-verdict.sh <pr>`: the latest review's `loop-review` verdict as JSON, and whether it covers the PR's current changes.
- `loop-status.sh`: the repo host's part of the STATUS block.

They need `git`, `gh` (signed in) and `jq`. They do nothing until intake writes the `loop/active` marker (LOOP.md step 1).

## Starting

1. Read `LOOP.md`.
2. If `<git-common-dir>/loop/active` exists, a run is in progress: reconcile it (LOOP.md step 5) before anything else.
3. Otherwise start at intake (LOOP.md step 1) with what the human gave you.
