# GOAL.template.md

The parent agent's checklist of what a run needs. The human doesn't fill this in. At intake (LOOP.md step 1) the parent works out each field, asks the human only for the gaps, and writes the result:

- **Goal** fields go on the tracker's goal item.
- **Repo** fields go in `.loop/settings.md` in the repo, shared by every goal there.
- **Run** fields, plus the repo settings and the goal item's ID, go in `<run-dir>/GOAL.md`, which the harness scripts read.

Each field says where its answer normally comes from:

- **given:** from what the human handed over. Ask if it isn't there.
- **infer:** work it out from the repo, the tracker or what was given. Ask only if you can't.
- **confirm:** infer it, then show it to the human in the intake batch before any work starts. These are the fields where a wrong guess is costly.
- **default:** use the default unless told otherwise. Don't ask.

On later goals in the same repo, repo fields come from `.loop/settings.md` and aren't asked again, unless the goal changes one.

When you write `GOAL.md`, follow each value with its source in square brackets: given, settings, inferred (with the evidence), default, or answered. For example: `- merge-method: squash [inferred: last 20 merges]`.

## Goal (on the goal item)

- Goal item: create one under the tracker project, or use the item the human gave. **infer**
- Statement: what this is for and why it matters, in one or two sentences. **given**
- Done when: checks that prove the whole goal is met beyond each task merging, each with the command, file or state that verifies it. **confirm**, unless the human gave them word for word
- Context: key files, docs, decisions already made, prior attempts. **infer** from what was given and the repo
- Constraints: what must not change, approaches ruled out. **given**, plus the repo's agent guidance
- Out of scope: what this goal won't touch. **confirm**

## Repo (in `.loop/settings.md`)

- Repo and main branch. **infer** from git
- Build and test commands. **infer** from CI config, build files and agent guidance. **confirm** on the first goal
- Agent guidance file. **infer**
- Merge method: squash, rebase or merge. **infer** from repo settings and recent merges
- Merging deploys: no, or yes. **confirm**, inferred from CI and deploy config. A merge that deploys asks the human first unless this says the loop may merge anyway.
- Workflow token: whether the token that pushes may write workflows (a classic token's `workflow` scope, a fine-grained token's "Workflows: Read and write", or an App's `workflows` permission). **infer** where `gh api -i user` shows scopes, otherwise **missing** until the first workflow push; needed only when the goal changes CI
- Deploy commands the hard-stop hook blocks. **confirm**, inferred from CI and deploy scripts. Each becomes a `- deny:` line (see Harness settings).
- Reverts allowed when main breaks. **default:** no, ask
- Worktree folder and prefix. **default:** beside the main checkout, prefix `loop-`
- Status commands for the STATUS block: list this goal's tasks, its PRs with check state, and main's latest CI. **infer**
- PR media: where screenshots, videos and GIFs of visible changes go so they show in the PR, kept outside git with an expiry (LOOP.md step 6, item 3). **infer** from the repo's CI and how its PRs carry images, then **confirm** on the first goal. One of:
  - `bucket`: CI renders captures and uploads them to object storage (for example Cloudflare R2 or S3) under `<repo>/pr-<number>/<commit>/`, with a lifecycle rule that deletes them after about 90 days, and writes the links into the PR. Name the bucket and its public base URL. CI's upload credential is short-lived (for example OIDC) or write-only, scoped to the evidence path, and withheld from fork builds. Optional: when a PR merges, a CI job copies its final commit's captures to `<repo>/merged/pr-<number>/` with a longer expiry or none, and repoints the PR's links there.
  - `artifacts`: CI uploads captures as a build artifact with a retention period, linked from the PR. **default** where CI already uploads captures as an artifact and there's no bucket.
  - `branch`: a branch that is never merged, only if the human chooses it knowing it grows and needs pruning. Written through the repo host's API; the hook lets the loop push to it only plainly, never force-push or delete (it refuses `gh api` file writes that name no branch or name main, and every `gh api` ref change, merge or rename; an MCP server's file and branch tools rest on the host's rules). Shown in the PR description by its full URL.
  - `none yet`: the CI doesn't upload captures, the default otherwise. Setting it up is a human prerequisite: raise it in the intake batch, with the bucket or artifact setup it needs. Until then authors list captures under Not verified.
- Ask first: steps that need the human's yes beyond LOOP.md's defaults, e.g. adding a dependency, changing a public API, schema changes. **confirm** on the first goal

### Tracker

- Tool, workspace and project. **given**, or **confirm** if the repo's guidance names one
- Tracker guide: `trackers/<tool>.md` beside LOOP.md, if one matches the tool. **infer** from the tool. Read it before the fields below: it says what each one normally is in that tool. **default:** none, and LOOP.md's fallbacks
- Board, for GitHub Issues: a GitHub Projects board's owner and number, read with `trackers/github-projects.md`. **default:** none. **confirm** when the goal will run many tasks at once, and offer to create one
- Label for each goal's items. **default:** the goal's slug
- Dependency relation type. **infer** from the tool, e.g. blocked by and blocks
- Status mapping onto ready, blocked, in progress, in review, done, and cancelled by a decision. **infer** from the tool's statuses, then **confirm** on the first goal
- Where loop state goes: custom field names, or the description line. **infer**: custom fields if the project has them
- Who decides: the person decisions are assigned to (DECISIONS.md). **default:** the human who started the run, as their user in the tool
- Assign tasks to, while an author works them: the agent's user in the tool, such as a bot, app or integration user. **infer** from the tool's members. **default:** if there is none, the `loop-owned` label, with the assignee left alone

### Models

- Fast tier, for small tasks. **default:** the agent's mid tier
- Strong tier, for large tasks and every review. **default:** the agent's top tier

### Limits

- Parallel tasks. **default:** 3
- Failure limit per task. **default:** 3
- Full cold reviews per task before asking (delta checks don't count). **default:** 3

### Reaching the human

- How to notify when the loop needs them or stops. **default:** the tracker's own notification on items assigned to them

## Run (in `GOAL.md` only)

- Goal item ID. **infer**, set at intake
- Overrides of any repo field for this goal only. **given**
- Extra ask-first steps for this goal. **given**
- Turn or time limit. **default:** 200 turns

## Harness settings (in `GOAL.md`)

The harness scripts read these lines, so write them exactly in this form: a list item, the key, a colon, the value, then the source in square brackets. Put patterns in backticks.

- `- main-branch: main`. **infer** from git
- `- branch-prefix: loop/` and `- worktree-prefix: loop-`. **default**, or the repo's prefix
- `- media-branch: <name>`, only when PR media is `branch`: the branch the hook lets the loop create and push to plainly. The hook falls back to `loop-media` when the line is missing.
- `- deny: <extended regex>`, one line per deploy command and per ask-first step a command pattern can express, e.g. ``- deny: `npm run deploy` [inferred: package.json]``. **confirm**
- `- merging-deploys: no` or `yes`. Anything but `no` counts as yes. **confirm**
- `- may-merge-deploys: yes` only if the human said the loop may merge when merging deploys. **given**
- `- require-ci: yes`. Set `no` only for a repo with no CI. **default**
- `- reviewer-login: <login>` when the cold reviewer posts as its own account on the repo host. Only that account's reviews then count. **given**
- `- gate-workflow: .github/workflows/<file>`, one line per workflow that approves, gates or reports on the loop's PRs besides `loop-review.yml`, which is always protected. The hook refuses any write to these, and the merge gate refuses a PR that changes one. **infer** from the workflows that post statuses, approve or merge, then **confirm**
