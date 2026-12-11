# cold-review

A cold adversarial review of one GitHub pull request, on github.com or GitHub Enterprise Server. The reviewer has never seen how the change was written. It reads the PR, its acceptance criteria and the repo's agent guidance, runs the tests, tries to break the change, and posts one comment-only review: inline comments anchored to the exact diff lines, each labelled blocking or non-blocking, and a summary ending in a machine-readable verdict.

Where the [`engineering`](../engineering/README.md) plugin is installed, or the repo's agent guidance points to its rules, the reviewer also checks the PR against the rules for the areas it touches, and checks the PR's evidence section and "not verified" list.

The reviewer records findings and fixes nothing. Once the review is posted, `ACTION.md` works through every finding: fix it, hand it to a follow-up or dispute it, reply on its thread, and resolve the fixed and handed-on threads. A person's conversation follows it straight after posting; [`agent-loop`](../agent-loop/README.md) hands it to the PR's author.

It replaces the `pr-reviewer` plugin.

## How it runs

- **Started by an agent loop or another agent:** that agent is the cold reviewer. It follows `REVIEW.md` and posts.
- **Asked by a person in a conversation:** the conversation may hold how the change was written, so the agent starts a fresh one that has seen none of it, passing only the PR, any acceptance criteria and the brief. The fresh agent drafts the review; the person sees it and one yes posts it. The conversation then works through every finding as `ACTION.md` says, unless the person asked for the review alone. The fresh reviewer never acts on its own findings.

## Files

```
cold-review/
  plugin.json                        Agent Plugins manifest
  .claude-plugin/plugin.json         Claude Code manifest
  skills/cold-review/
    SKILL.md                         who reviews, and how a person's request is handled
    REVIEW.md                        the reviewer's brief: steps, what to look for, scoring, the verdict line
    ACTION.md                        working through a posted review: outcomes, replies, resolving
    fetch-pr.sh                      PR metadata, diff and line-numbered diff as JSON
    build-review.sh                  checks anchors and writes the review's JSON; never posts
    review-threads.sh                every cold review's threads, replies and resolved state as JSON
    resolve-thread.sh                resolves the thread a comment starts (GraphQL)
    lib/diff-lines.awk               diff parsing for both scripts
    evals/                           behaviour evals with a stub gh and a fixture PR
  claude/agents/cold-reviewer.md     Claude Code reviewer agent: strong model, no edit tools
  tests/run.sh                       tests for the scripts against the stub gh
```

## Requirements

`gh` signed in to the PR's host (`gh auth login --hostname <host>` for Enterprise), `jq` and `awk`. Resolving threads needs the host's GraphQL API; where it is refused, `resolve-thread.sh` exits 3 and the threads are listed for a person to resolve.

## Why posting is a separate step

`build-review.sh` writes the review JSON, always with event `COMMENT` and pinned to the head commit the reviewer read, and prints the `gh api ... --input <file>` command that posts it. Posting that file as its own command lets a pre-tool hook read the event before the review goes out. A hook can't see inside a script, so a script that posted would be a way around it.

## Rules the harness should enforce

| Rule | Fallback in the skills | Enforced by |
|---|---|---|
| The reviewer only comments: no edits, commits, pushes, approvals, requested changes, merges or resolved threads | REVIEW.md: Rules | During an agent loop, `agent-loop`'s hard-stop hook, for any agent type containing `cold-review`. It lets the reviewer write files only in a temp folder outside the repo, with a file tool or the shell (`cp`, `mv`, `rm`, `touch`, `mkdir` and the like have their paths checked, through symlinks; it names each file, with no glob, brace or `$'...'` string, gives the path in full after `cd`, `pushd` or `popd`, and neither makes links nor copies or moves them), for its findings and summary. Its git commands only read, fetch, or add and remove a detached worktree in a temp folder, and the options and settings known to make git write a file or run a command are refused. Its gh commands are an allow-list of reads, reviews and comments, its REST writes are reviews and comments only, its GraphQL calls are queries, and running `resolve-thread.sh` is refused. A script the reviewer writes can still run commands, so the hook guards against mistakes and is not a sandbox. The hook reads a review's `--input` file before the command runs, so it refuses a post chained, piped, redirected or nested with anything else, and a file that isn't JSON, and `gh pr review` short flags that approve or request changes, grouped or not. The Claude Code agent also has no edit tools. Used alone, nothing but those tools: this plugin ships no hook. |
| The reviewer never sees the author's reasoning | SKILL.md | A fresh subagent's context. Nothing checks what the starting agent passes on. |
| Every finding gets an outcome and a reply on its own thread; fixed and handed-on threads are resolved, disputed ones left open | ACTION.md | Nothing in this plugin. During an agent loop, `agent-loop`'s merge gate and the repo host's "conversations resolved" rule refuse a merge with a thread left open. |
| One review per run, event `COMMENT` | REVIEW.md: steps 7 and 8 | `build-review.sh` writes only `COMMENT`; `agent-loop`'s hook refuses `APPROVE` and `REQUEST_CHANGES` and a review read from standard input. |
| Only the cold reviewer posts a `loop-review` verdict | REVIEW.md: Summary | During an agent loop, `agent-loop`'s hook refuses one from any other agent, in the command or in a file it posts (`--input`, `-F x=@file`, `--body-file`), and lets no other agent post or edit a PR review at all. |

## What changed from pr-reviewer

Kept: inline comments validated against the diff before posting, GitHub Enterprise hosts, confidence scoring with the same thresholds and drop rules, the "verify what you can't see, never drop what the diff proves" rule, the reviewability gate, and the person's approval before posting. The hand-off to `pr-review-handler` became `ACTION.md`, which the conversation follows itself once the review is posted.

Dropped:

- **Fan-out to parallel lens sub-agents.** One cold reviewer covers every lens as a checklist. The Claude Code reviewer agent has no tool to start sub-agents, and one reviewer that runs the tests beats several that only read.
- **`APPROVE` and `REQUEST_CHANGES` events.** Every review is a comment. Blocking is said by the label and the verdict line.
- **Three severities** (blocker, important, nit). Findings are blocking or non-blocking, which is what decides when they get fixed.
- **The configuration table** (`bugRecall`, `includeNits`, `event`, `requireApproval`). A person can still ask for a pass that includes nits; approval applies whenever a person asked for the review.
- **Reviewing in the same conversation.** A person's request now always goes to a fresh agent, unless none can be started.

## Evals

`skills/cold-review/evals/evals.json` describes two suites: behaviour evals against the committed stub `gh` and notifier fixture, and finding-quality fixtures kept locally in `cold-review-workspace/` (gitignored). Neither runs in CI.

## Open questions

- **A hook of its own.** Used without `agent-loop`, nothing enforces comment-only beyond the agent's tool list. A small pre-tool hook here would cover it, at the cost of duplicating part of `agent-loop`'s.
- **Codex and Cursor** read the skill but get no reviewer agent; whether their subagents start with a clean context isn't checked.
