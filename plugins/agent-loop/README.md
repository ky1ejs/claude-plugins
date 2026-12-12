# agent-loop

Runs a long goal as a loop. The parent agent takes a goal, asks only for the gaps, breaks it into tracker tasks, and works them to merged PRs: an author subagent per task that is assigned the tracker task and keeps its status and progress current, a cold adversarial reviewer on every PR, every review comment fixed or handed to a follow-up, then merge, with main watched throughout. Progress lives in the team's tracker (Orca, Linear, Jira, Asana or similar), so a fresh agent can pick up from any point.

The procedure is in the skills. The rules a model can get wrong are also enforced by scripts in `harness/`, which the plugin's hooks run before every shell command, file read and write, and merge.

## Files

```
agent-loop/
  plugin.json                        Agent Plugins manifest
  .claude-plugin/plugin.json         Claude Code manifest
  .cursor-plugin/plugin.json         Cursor manifest, to ship hooks
  skills/
    agent-loop/SKILL.md
    agent-loop/LOOP.md               how to run the loop
    agent-loop/GOAL.template.md      what a run needs and where each answer comes from
    agent-loop/DECISIONS.md          the decision: how the loop gets anything from the human
    agent-loop/trackers/             one guide per tracker, read only for the tool in use
      orca.md
      github-issues.md
      github-projects.md             board layer on github-issues.md
      linear.md
      jira.md
      asana.md
  harness/                           enforcement scripts every tool's hooks call
    lib.sh
    hard-stops.sh                    pre-tool hook: a short deny list, reviewer limits, merge gate
    branch-rules.sh                  checks the repo host's rules on main, prints a ruleset
    merge-gate.sh                    every merge check the repo host can show
    review-verdict.sh                the latest loop-review verdict as JSON
    loop-status.sh                   the repo host's part of the STATUS block
    tests/run.sh
  hooks/hooks.json                   hook wiring for Claude Code and Codex
  cursor/hooks.json                  hook wiring for Cursor
  claude/commands/loop-start.md      Claude Code start command
  templates/ci/loop-review.yml       repo-host check that parses the review verdict
```

## Decisions and tracker guides

A **decision** is the loop's one way to get something from you: a choice the goal leaves open, a yes for a risky step, setup only you can do, a check only you can run, a task at a limit. Each is one tracker item assigned to you, holding the question, its options and what each sets off, the loop's recommendation, the work it blocks and what carries on meanwhile. You answer in the item and close it; the loop records the answer, changes the plan to match and unblocks the work. `skills/agent-loop/DECISIONS.md` defines it for any tracker.

How a tracker holds the loop (goal, tasks, decisions, links, statuses, loop state, comments, assignment) differs a lot between tools. `LOOP.md` keeps the conventions generic, and the parent reads one guide from `skills/agent-loop/trackers/` once the settings name the tool, and passes it to each author for its own task writes, so a run on Orca never loads the Jira guide. Each guide marks what was checked against the tool's API and what wasn't.

## Requirements

The [`cold-review`](../cold-review/README.md) plugin, installed beside this one: its skill is the reviewer's brief, and it ships the Claude Code reviewer agent. The manifests declare no dependency on it, since whether each client reads one isn't checked, so install both; the loop stops before intake if the `cold-review` skill is missing.

Recommended: the [`engineering`](../engineering/README.md) plugin. Intake reads its rules to plan tasks and the human prerequisites they need, each author reads the areas its task touches, and the cold reviewer checks each PR against them. Without it the loop runs and says so at intake.

`git`, `gh` signed in to the repo host, and `jq`. The scripts run on bash 3.2 or later, so macOS's own bash works. While a run is active and `jq` is missing, the hook blocks every step rather than let one through unchecked.

## How the harness turns on

The hooks do nothing in a repo until a run is active there, so the plugin is safe to leave installed. At intake the parent writes the run's settings to `<run-dir>/GOAL.md`, then the run folder's path to `<git-common-dir>/loop/active`. From then on the hook enforces the hard stops in that repo and every worktree of it, and the run can't change its own settings or remove the marker.

To end a run's enforcement, remove the marker yourself:

```
rm "$(git rev-parse --path-format=absolute --git-common-dir)/loop/active"
```

Setting `AGENT_LOOP_RUN_DIR` to a run folder also turns the hooks on, for a session that starts with it.

Codex runs a plugin's hooks only after you trust them, and Cursor may not load them at all (see "Not yet verified"). So intake checks: right after writing the marker, the parent runs `git push --dry-run origin HEAD:<main>`. The hook must refuse it. If the command runs, the hooks aren't active, and the parent tells you and follows the hard stops itself until you fix it.

## Starting a run

**Claude Code.** Run the parent under `/goal`, so it keeps taking turns until the condition holds:

```
claude -p --max-turns 200 "/goal Follow the agent-loop skill's LOOP.md in <repo>. The goal: <a sentence, a doc or a tracker item>. Done when the latest STATUS block, pasted from command output, shows every task for this goal merged or cancelled by a decision (follow-ups included), no task or decision open, nothing in flight, every Done when check on the goal item passing, and main's CI green. Also stop when the STATUS block shows the run waiting on the human."
```

In an interactive session, `/agent-loop:loop-start <goal>` starts or resumes the run for one sitting.

**Codex.** Install the plugin manually in the Codex desktop app, then review and trust its hooks: Codex supports plugin hooks only from a manual desktop install, and skips them until you trust them. Then its `/goal` works the same way: give it the condition above.

**Cursor.** No start command yet. Ask the agent to use the `agent-loop` skill on the goal. A `stop` hook that keeps it going is planned (rule 4).

## Making the repo host enforce it too

Hooks only bind the agents that load them. The repo host binds everyone, so it is the loop's real guard. Set these on the main branch's ruleset:

- block force-pushes and deletion
- require a pull request, with conversations resolved and the branch up to date
- require status checks to pass, including `loop-review` from `templates/ci/loop-review.yml`
- no bypass actors, so the agent is bound even when it runs with your token
- for a repo where merging deploys, a protected environment with required reviewers

The loop may write CI workflows, so set things up in this order before a goal that changes CI:

1. Add `templates/ci/loop-review.yml` and any other workflow that approves, gates or reports on the loop's PRs to main yourself. List each extra one in `GOAL.md` as `- gate-workflow: .github/workflows/<file>`. The hook refuses every write to these, and to `loop-review.yml` always.
2. Make `loop-review` a required check in the ruleset above.
3. Give the token the loop pushes with permission to write workflows: the `workflow` scope on a classic token, "Workflows: Read and write" on a fine-grained token, or the `workflows` permission on a GitHub App. Without it, the host refuses any push that changes a workflow.

The required `loop-review` check is only as strong as the workflows a loop PR can add, since any workflow in the repo posts statuses as GitHub Actions. The hook and the merge gate refuse a workflow change that mentions statuses or check runs, grants a write permission, names `loop-review`, or adds a workflow with no top-level `permissions:`. A workflow already on main with no `permissions:` keeps the repo's default token when the loop edits it, so set the default workflow permissions to read-only in the repo's Actions settings. The checks read text, so a determined workaround can get past them. Where that matters, have a GitHub App post `loop-review` and pin the required check to that App in the ruleset.

On GitHub, intake checks these with `harness/branch-rules.sh --repo <owner/repo> --branch main --check <job>...` and raises a decision for any gap. It never changes them. To apply the ruleset yourself, print it with your CI job names and post it:

```
plugins/agent-loop/harness/branch-rules.sh --print-ruleset --check <job> --check loop-review > ruleset.json
gh api -X POST repos/<owner>/<repo>/rulesets --input ruleset.json
```

When you upgrade from 0.1.0, copy `templates/ci/loop-review.yml` into the repo again. Its job is now named `loop-review-verdict`, and the merge gate leaves that job out of its CI count; the old `verdict` job counts as CI, so on its own it would meet `require-ci: yes`.

## What's built

| # | Rule | Built here |
|---|---|---|
| 1 | Hard stops on risky commands | The repo host's rules on main, checked at intake by `branch-rules.sh` (`templates/rulesets/github-main.json` is the ruleset to apply). On top, `hard-stops.sh`: pushes to main or off the loop prefix, force-pushes without a lease, host settings and rules, credential files, CI and hook settings, the run's own settings, `- deny:` patterns from `GOAL.md` |
| 2 | Merge gate | `merge-gate.sh`, run by the hook on `gh pr merge` (with `-R` respected), `gh api …/pulls/N/merge` and MCP merge tools. GraphQL merge mutations and auto-merge (`gh pr merge --auto`, the REST auto-merge endpoint and MCP auto-merge tools) are refused outright. The gate reads the PR through GraphQL, so where GraphQL is refused it refuses every merge. Follow-up tasks, acceptance checks and the PR's head branch matching the one recorded on the task stay with the agent |
| 3 | Parsed review verdict | `review-verdict.sh`, and the CI template for the repo host |
| 9 | Ask before a merge that deploys | in `merge-gate.sh` |
| 10 | Reviewer is read-only | Claude Code agent without edit tools, plus the hook on any agent whose type names the cold reviewer |
| 12 | Only remove the loop's own worktrees | in `hard-stops.sh` |
| 4 to 8, 11 | Done check, limits, model tier, author's own branch | Planned: a stop hook on `loop-status.sh` and a subagent gate. Until then the skills carry them. The hook already keeps pushes on the loop prefix, but not on the author's own branch |

The hook reads each command as text, not as the shell would. It cuts the command at `;`, `&`, `|`, parentheses and backticks, drops quotes and redirections, and checks each piece. It refuses when it can't tell: a push whose branch is built from a variable or a glob, a push of `HEAD` after a `cd` or with `git -C`, a review posted from stdin with no heredoc to read. Some plain commands are refused too, such as a commit whose message names `git push origin main`; reword the message or split the command. The body of a heredoc that `cat` writes to a file is data, not commands, so a review that names `gh pr merge` in backticks is not refused. A command that takes more than 40 seconds to check is refused, and asks to be split (`AL_HOOK_TIME_LIMIT` can lower that limit, never raise it). The hook catches an agent's ordinary commands, not a determined bypass such as a script that pushes for it. That is the repo host's job, which is why intake checks its rules.

## Testing

```
plugins/agent-loop/harness/tests/run.sh
```

It builds a throwaway repo with an active run and a fake `gh`, and checks each rule both ways.

## Rules the harness should enforce

Each rule below must hold even if the model gets it wrong, so it belongs in a hook, a script or the repo host. Each is also stated in the skills as a plain instruction, because some tools can't enforce it and some setups won't have the hooks installed. Where enforcement can live in general is in the [repo README](../../README.md#harness-rules).

### Summary

| # | Rule | Fallback in the skills | Claude Code | Codex | Cursor | Repo host |
|---|---|---|---|---|---|---|
| 1 | Hard stops on risky commands | LOOP.md: Hard stops, When to ask | Hook | Hook + rules file | Hook | Partial |
| 2 | Merge gate | LOOP.md: step 9, Watching main | Hook | Hook | Hook | Strongest |
| 3 | Parsed review verdict | LOOP.md step 7; cold-review's REVIEW.md: Summary | Script | Script | Script | Required check |
| 4 | Done check, keep going | LOOP.md: Starting a run, When to stop | Stop hook or `/goal` | Stop hook or `/goal` | Stop hook | No |
| 5 | Turn or budget limit | LOOP.md: Starting a run; GOAL.template.md: Run | Flag + stop hook | Token budget + stop hook | Stop hook | No |
| 6 | Failure and review-cycle limits | LOOP.md: steps 6, 8, When to stop; GOAL.template.md: Limits | Hook (planned) | Unverified | Hook (planned) | No |
| 7 | Parallel task limit | LOOP.md step 5; GOAL.template.md: Limits | Hook (planned) | Setting (coarse) | Hook (planned) | No |
| 8 | Model tier and escalation | LOOP.md step 6; GOAL.template.md: Models | Pinned agents (reviewer only so far); hook planned | Pinned agents (none shipped) | Pinned agents (none shipped); hook planned | No |
| 9 | Ask before a merge that deploys | LOOP.md: When to ask; GOAL.template.md: Repo | Merge gate | Merge gate | Merge gate | Environment approval |
| 10 | Reviewer is read-only | cold-review's REVIEW.md: Rules | Agent tools + hook | Unverified | `readonly` agent | Comment-only identity |
| 11 | Author stays on its own branch, starts no subagents | LOOP.md step 6 | Hook + tool list | Hook; depth unverified | Hook; one nesting level | Partial |
| 12 | Only remove the loop's own worktrees | LOOP.md: Worktrees | Hook | Hook | Hook | No |
| 13 | Hooks cover subagents too | LOOP.md: Hard stops | Yes | Unverified | Unverified | n/a |

### 1. Hard stops on risky commands

**Rule.** The repo host's rules on main are the guard: a required pull request with threads resolved, required checks on an up-to-date branch, no force-pushes or deletion, no bypass. On top, deny and tell the agent to ask the human before: pushing to main or a branch without the loop's prefix, or force-pushing without `--force-with-lease`; merging any way but `gh pr merge <number>`; writing to main through `gh api`, or writing a file through it without naming the branch; changing the repo's settings, rules, protection, secrets, keys or collaborators; reading or writing credential files (`.env*`, keys, `~/.ssh`, cloud and registry credentials); writing a gate workflow (`loop-review.yml` and each `- gate-workflow:` in `GOAL.md`) or another CI system's config (`.gitlab-ci.yml`, `.circleci/`, `.buildkite/`); writing a workflow that runs on `pull_request_target` or `workflow_run`, grants a write permission or sets none, names the `loop-review` check, touches commit statuses or check runs, reads a secret other than `GITHUB_TOKEN`, or reviews, approves or merges a PR; writing hook and harness settings, `GOAL.md` or the run marker; anything under **Ask first** in `GOAL.md` that a command pattern can express, such as deploys and real-database migrations; changing `.loop/settings.md` outside intake (the hook can't tell intake from later, so this one is LOOP.md's rule only). MCP tools are covered only for merges (through the gate), auto-merge, and the cold reviewer's limits; an MCP server's file and branch tools rest on the host's rules.

Any other workflow is the loop's to write. Weakening an existing check needs the human, and that rule rests on LOOP.md and the cold review.

**Script.** `harness/branch-rules.sh` at intake for the host's rules. `harness/hard-stops.sh` for the deny list, reading the deny patterns and gate workflows from `<run-dir>/GOAL.md`. It matches text and refuses when unsure, so it stays short; the host's rules catch what it misses. For workflows it checks three times: what a file write adds, every workflow the commits in a push add or change (read with git before the push), and, in `harness/merge-gate.sh`, every workflow the PR changes.

- **Claude Code:** `PreToolUse` command hook on `Bash`, `Write`, `Edit` and `Read`, exit 2 to deny. The hook command turns any other non-zero exit, such as a crash, into 2, since Claude Code lets a step through on other exits. Permission deny rules such as `Bash(git push --force *)` add a second layer but miss variants like `git -C . push`, and plugins can't ship them (as far as the docs show), so the hook is the real boundary.
- **Codex:** runs only once the plugin is installed manually in the desktop app and you've trusted its hooks. `PreToolUse` hook on shell, `apply_patch`, `Edit`, `Write` and MCP tools, exit 2 or `permissionDecision: "deny"`. Hosted tools such as web search aren't covered, and Codex's docs call hooks "a guardrail, not a complete enforcement boundary". Back it with a rules file (`prefix_rule(..., decision="forbidden")` in `.codex/rules/`) and `workspace-write` sandboxing, which already makes `.git` and `.codex` read-only.
- **Cursor:** `beforeShellExecution` and `preToolUse` for commands and writes, `beforeReadFile` for credential reads, with `failClosed: true`.
- **Repo host:** a ruleset that blocks force-pushes to main, and protected environments with required reviewers for deploys. These cover the worst cases even with no agent hook installed.

### 2. Merge gate

**Rule.** Merge only when, checked just before the merge: the branch is rebased on current main and CI passed on that commit; main itself is green, unless this is the `main-fix` PR and every check failing on main passed on it; the latest review's `loop-review` line exists and shows 0 blocking; every review comment has a reply with a fix commit or a follow-up task ID, and every thread is resolved; each follow-up task named exists in the tracker, linked to this task; the PR's head branch is the one the parent recorded on the task; the acceptance checks pass. The author's status in the tracker counts for none of these. Merge one PR at a time.

**Script.** `harness/merge-gate.sh <pr>`, called by a pre-tool hook matching the merge command (`gh pr merge`) and the repo host's MCP merge tool.

- **Claude Code, Codex, Cursor:** pre-tool hook on shell and MCP calls that runs the script and denies on any failure.
- **Repo host (strongest):** a ruleset on main requiring status checks to pass (including `loop-review` from rule 3), branches to be up to date, and conversations to be resolved. That covers everything except "each follow-up exists in the tracker", "the head branch is the recorded one" and "acceptance checks pass", which stay with the agent or a CI job. With these set, no agent can merge around the gate, hooks or not.

### 3. Parsed review verdict

**Rule.** The loop reads the verdict and counts from the machine line at the end of the reviewer's review body, `<!-- loop-review: {"verdict": …, "blocking": N, "nonblocking": N} -->`, with `"scope": "delta"` added on a delta check, on the repo host, never from the reviewer's report. Only reviews count, never plain PR comments, and the verdict covers only the commit it was posted on: if the PR's changes differ by merge time, the review runs again. A missing or unparseable line counts as no verdict and the review runs again.

**Script.** `harness/review-verdict.sh <pr> [dir] [owner/repo]`, used by the merge gate and the done check. With `- reviewer-login: <login>` in `GOAL.md`, only that account's reviews count.

- **All three agents:** called from the merge-gate hook. The hook also refuses a `loop-review` line from any named agent but the cold reviewer, and refuses to let any named agent but the cold reviewer post or edit a PR review at all (`gh pr review`, `gh api` writes to `pulls/<n>/reviews`, GraphQL review mutations), since a review's body can reach `gh` in ways the hook can't read. Other agents reply on review threads instead.
- **Repo host:** `templates/ci/loop-review.yml` runs on PR and review events, parses the latest review's line and sets a `loop-review` status: failing when blocking > 0, the line is missing, or the review was on different changes. Set the repo variable `LOOP_REVIEWER_LOGIN` to limit it to one account. Make it a required check in the ruleset.
- **Limit:** if the author and the reviewer post as the same account, the host can't tell their reviews apart, so only the hook stands between an author and a forged verdict. Give the reviewer its own account and set `reviewer-login` for the strong version.

### 4. Done check, keep going

**Rule.** The parent keeps working until the goal is done or waiting on the human. Done means every task (follow-ups included) merged or cancelled by a decision, no task or decision open, nothing in flight, every **Done when** check passing and main green. Every round ends with a STATUS block of raw command output.

**Script.** `harness/loop-status.sh` queries the tracker and repo host itself and exits 0 for done or waiting, non-zero otherwise.

- **Claude Code:** `/goal` works but is the weaker option: its evaluator is a small model that runs no tools and judges only the transcript, which is why `LOOP.md` asks for the STATUS block. A `Stop` command hook that runs `loop-status.sh` and returns `{"decision": "block", "reason": …}` checks the real state instead. Claude Code caps consecutive stop-hook continuations at 8; raise it with `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` for long runs.
- **Codex:** `/goal` (on by default) or a `Stop` hook returning `decision: "block"`, whose reason becomes the next prompt.
- **Cursor:** `stop` hook returning `followup_message`. Its `loop_limit` defaults to 5 follow-ups; set it to `null` and let `loop-status.sh` decide.
- **Repo host:** nothing.

### 5. Turn or budget limit

**Rule.** Stop after the turn or time limit in `GOAL.md` (default 200 turns) and post why.

- **Claude Code:** `claude -p --max-turns 200` in print mode. `/goal` has no limit of its own, so the start command's condition carries one. The stop hook can also count rounds.
- **Codex:** no max-turns setting found; `goals.max_goal_token_budget` caps a goal by tokens. The stop hook can count rounds.
- **Cursor:** the stop hook's `loop_count` input lets `loop-status.sh` stop at the limit.

### 6. Failure and review-cycle limits

**Rule.** A task stops and asks the human after 3 failed tries, or after 3 full cold reviews when the next check would be another full review: blocking findings are still open, the latest line won't parse, or the changes need one (limits from `GOAL.md`). Once only non-blocking findings are left, a delta check confirms the fixes and doesn't count toward the review limit; LOOP.md step 8 says when a change needs a full review instead. A failed try is an author approach that failed, an author that died without pushing, or a reviewer that posted no countable review, each recorded in a task comment.

**Script.** `harness/subagent-gate.sh` (planned, not built yet) reads the task's `loop-state` (`tries`, `review_cycle`) from the tracker and the latest verdict from `review-verdict.sh`, and refuses to start another author or reviewer on a task at a limit as LOOP.md's "Limits" defines it: `tries` at the failure limit, or `review_cycle` (full reviews only) at its limit when the next check would be another full review. An author still answering non-blocking findings is let through. The author owns its task's status and stage, but only the parent writes these two counts, so an author can't reset its own limit. A hook can't tell which agent wrote a tracker field, so that split rests on the brief.

- **Claude Code:** `PreToolUse` on the `Agent` tool runs the gate. Partial: the gate needs to know which task a subagent is for, so the parent must put the task ID in the description, and that's a convention the model has to follow.
- **Codex:** has `SubagentStart`; whether it can deny isn't documented in what I read.
- **Cursor:** `subagentStart` can deny. Partial for the same reason as Claude Code.
- **Repo host:** nothing.

### 7. Parallel task limit

**Rule.** At most 3 tasks in flight (from `GOAL.md`), plus the task with the `main-fix` label, which fixes a red main and never waits for a slot.

- **Claude Code:** the subagent gate from rule 6, once built, would count the goal's tasks that have an author `owner` in their loop state and deny a new author past the limit, except on a task with the `main-fix` label. Until then the limit rests on LOOP.md step 5.
- **Codex:** `agents.max_concurrent_threads_per_session` is a native cap, but it counts every subagent, reviewers included, so set it to cover authors plus reviewers.
- **Cursor:** a `subagentStart` gate, as for Claude Code, also planned.

### 8. Model tier and escalation

**Rule.** Small tasks get the fast tier, large tasks and every review the strong tier. No router model. A fast-tier task moves to the strong tier when CI fails twice or blocking findings remain after its first review cycle.

- **All three agents:** define the authors and the reviewer as subagents with a pinned model (`model` in Claude Code and Cursor agent frontmatter, in Codex's agent TOML). Picking the right agent is then a name, not a model choice. Only the Claude Code reviewer agent ships so far, in the `cold-review` plugin; author agents for each tier are planned.
- **Claude Code:** the `Agent` tool input includes `model`, so the subagent gate can check it against the task's size and escalation state. A permission rule like `Agent(model:opus)` can also gate it.
- **Cursor:** `subagentStart` gate, if its input names the agent (not checked).
- **Codex:** pinned agents only; a gate on the start is unverified.
- The escalation decision itself (when to switch) stays in the skill; the gate only refuses a tier that contradicts the recorded state.

### 9. Ask before a merge that deploys

**Rule.** If merging deploys, the loop asks the human first unless `GOAL.md` says the loop may merge anyway.

- **All three agents:** part of `merge-gate.sh`, which reads "Merging deploys" from `GOAL.md`.
- **Repo host:** a protected environment with required reviewers. This doesn't stop the merge, but holds the deploy job until a human approves, which is the part that matters.

### 10. Reviewer is read-only

**Rule.** The cold reviewer comments only: no commits, approvals, merges or resolved threads. It never sees the author's brief, report or reasoning.

- **Claude Code:** the reviewer agent's `disallowedTools` (in the `cold-review` plugin) removes `Edit` and `Write`, and this plugin's hard-stop hook denies `git push`, `gh pr merge`, approvals and thread resolution when the hook input's `agent_type` is the reviewer. The hook reads a review's `--input` file before the command runs, so the reviewer must post it in a command of its own, and the file must be JSON. A `-F event=@file` value is read as the file's text, and `gh pr review` short flags with an `a` or `r` in them (`-a`, `-ab ok`, `-r=true`) are refused. Isolation is native: a subagent starts with a fresh context.
- **Cursor:** `readonly: true` on the reviewer agent. Whether that blocks shell commands like `gh pr review --approve` isn't documented in what I read, so keep the hook too.
- **Codex:** unverified whether a custom agent can be made read-only or whether hook input names the agent.
- **Repo host:** run reviews under a bot identity whose token can comment but not push or merge.

### 11. Author stays on its own branch and starts no subagents

**Rule.** An author never touches main or another task's branch, and starts no subagents of its own.

- **Claude Code:** the hard-stop hook compares the push target with the branch in the author's worktree. Leave `Agent` out of the author agent's tools, or set `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1`, which stops nesting below the parent's subagents.
- **Cursor:** subagents nest one level only, so the no-subagents half is native. Branch checks via `beforeShellExecution`.
- **Codex:** branch checks via the pre-tool hook. No maximum nesting depth is documented.
- **Repo host:** rulesets can restrict pushes to main; they can't tell one task's agent from another's on the same identity.

### 12. Only remove the loop's own worktrees

**Rule.** Never remove a worktree the loop didn't create (folder and branch carry the `loop-` prefix).

- **All three agents:** the hard-stop hook denies `git worktree remove` on a path without the prefix. Claude Code also has a `WorktreeRemove` event; whether it can block wasn't checked.

### 13. Hooks cover subagents

**Rule.** Every subagent runs under the same hard stops as the parent.

- **Claude Code:** yes. Hooks from settings and plugins fire for subagents' tool calls, with `agent_id` and `agent_type` in the input.
- **Codex, Cursor:** not confirmed in the docs read. Test before relying on it; until then, each subagent's brief repeats the hard stops.

### What stays in the skills on purpose

These are judgment, or need the model's own reading, so no harness enforces them:

- intake: what to infer, what to ask, batching the questions
- decisions: when to raise one, whether an answer settles it, and what it changes in the plan
- decomposing the goal, sizing tasks, the dependency graph
- how to review and what counts as blocking
- fixing, handing on or disputing each comment
- assigning a task and writing its loop state before starting its author, and claiming progress only with evidence (the done check and merge gate catch the worst failures of these)
- an author writing only to its own task and the follow-ups it creates: tracker tools name items too differently for a hook to tell one from another, so this rests on the brief, and on the parent checking what authors wrote against the repo host before every merge

## Not yet verified

- Codex: whether `SubagentStart` can deny (rules 6 to 8), whether a custom agent can be read-only or is named in hook input (rule 10), and whether hooks fire inside subagents (rule 13).
- Cursor: whether `readonly: true` also blocks shell commands such as approving a PR (rule 10), whether `subagentStart` input names the agent (rule 8), and whether hooks fire inside subagents (rule 13).
- Claude Code: whether the `WorktreeRemove` event can block (rule 12), and whether a plugin can ship permission deny rules (rule 1).

- Cursor: whether `.cursor-plugin/plugin.json` ships hooks through its `hooks` field, whether `CURSOR_PLUGIN_ROOT` is set for plugin hooks, and whether `failClosed` applies to every event in `cursor/hooks.json`. Not yet run in Cursor.
- Codex: the hooks were written to its documented input and exit codes but not yet run in Codex. Codex runs them only once the user trusts the plugin's hooks.

Until these are checked, each subagent's brief repeats the hard stops.

## Sources

Read on 2026-12-09.

- Claude Code: [hooks](https://code.claude.com/docs/en/hooks), [/goal](https://code.claude.com/docs/en/goal), [subagents](https://code.claude.com/docs/en/sub-agents), [permissions](https://code.claude.com/docs/en/permissions), [CLI](https://code.claude.com/docs/en/cli-reference)
- Codex: [hooks](https://learn.chatgpt.com/docs/hooks), [rules](https://learn.chatgpt.com/docs/agent-configuration/rules), [subagents](https://learn.chatgpt.com/docs/agent-configuration/subagents), [goals](https://learn.chatgpt.com/use-cases/follow-goals), [config reference](https://learn.chatgpt.com/docs/config-file/config-reference)
- Cursor: [hooks](https://docs.grok.com/build/agents-window/hooks), [subagents](https://docs.grok.com/build/agents-window/subagents)
