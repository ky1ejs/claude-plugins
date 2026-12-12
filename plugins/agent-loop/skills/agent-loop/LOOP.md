# LOOP.md

Instructions for a long-running parent agent that takes a goal, breaks it into tasks, and works them through to merged pull requests with subagents, a few at a time.

Progress lives in the team's work management tool (the tracker: Orca, Linear, Jira, Asana or similar), not in files and not in your context. Each task is assigned to the author subagent working it, and that author keeps the task's status and progress current. You assign tasks, check what authors write against the repo host, merge, and close tasks. A fresh agent given the start prompt, at any point, must pick up where the last one stopped by reading the tracker and the repo host.

## Where state lives

| Where | Holds |
|---|---|
| `LOOP.md` | How to run (this file). Reused across goals. |
| `REVIEW.md` | The brief every cold reviewer gets, in the `cold-review` skill from the `cold-review` plugin. Reused across goals. |
| `ACTION.md` | How an author works through a posted review: each finding's outcome, a reply on its thread, and resolving it. Beside `REVIEW.md` in the `cold-review` skill. Step 8 adds the loop's tracker steps. |
| `GOAL.template.md` | Your checklist of what a run needs, and where each answer normally comes from. Reused across goals. |
| `DECISIONS.md` | What a decision holds, when to raise one, and how to read, record and unblock on the answer. Reused across goals. |
| `trackers/<tool>.md` | How one tracker holds the loop: items, links, statuses, loop state, comments, decisions, assignment. Read only the one for the tool `GOAL.md` names (two for GitHub Issues with a Projects board). You read it, and give it to every author you start. |
| `.loop/settings.md` in the repo | Settings every goal in this repo shares: tracker, build and test, merge and deploy rules, models, limits. Drafted by the first goal's intake, confirmed by the human, committed through a PR. |
| `<run-dir>/GOAL.md` | This run's settings: the repo settings plus anything this goal overrides, and the goal item's ID. You write it at intake. The human never has to. The harness scripts read it. |
| `<git-common-dir>/loop/active` | The run folder's path, on its first line. While it exists, the plugin's hooks enforce the hard stops and the merge gate in this repo. You write it at intake. Only the human removes it. |
| Tracker: the goal item | One parent item for the goal (an epic, project or initiative, whatever the tool has). It holds the goal statement and its **Done when** checks, and is where the human edits them. Its status is the run's status. Its comments are the round log. |
| Tracker: task items | One per task, under the goal item: acceptance criteria, size, dependency links, assignee, status, progress comments, and the task's loop state (owner, tier, branch, worktree, PR, stage, review cycle, tries). While an author works a task, the task is assigned to it and it writes the status, stage and progress. "Tracker conventions" says who writes which part. |
| Tracker: decision items | One per decision the human makes, assigned to them, linked as blocking the work that needs the answer. `DECISIONS.md` defines them. |
| The repo host | Branches, PRs, review threads, CI results. |
| `<run-dir>/work/` | Scratch only: subagent briefs and long raw output. It can be lost at any time. Nothing needed to resume lives here. |

The goal itself lives in the tracker. Only settings and scratch stay in files. The settings files exist because the harness scripts read them before any tool is connected, and because repo settings are worth versioning. The scratch folder exists because briefs and raw logs are too long for tracker comments and can be rebuilt from the task.

`<run-dir>` defaults to `loop/<goal-slug>/` inside the repo's git common dir (`git rev-parse --git-common-dir`). Every worktree shares it, it is never committed, and no worktree sweep removes it.

When the tracker or the repo host disagrees with your context, they win. When they disagree with each other about a PR or CI, the repo host wins: fix the tracker to match.

In this file, **CI** on a PR means its checks other than the `loop-review` status and the `loop-review-verdict` job that sets it. Both come from `templates/ci/loop-review.yml` and only mirror the latest cold review's verdict: the status fails on every head that no review has cleared yet, and the job's runs can be cancelled as new review events arrive. Read the review itself, as the review cases in step 5 say. Never count a red `loop-review` or a failed or cancelled `loop-review-verdict` as failing CI, toward escalation, or as something for an author to fix.

## Starting a run

The loop's reviews come from the `cold-review` skill, which ships in the separate `cold-review` plugin. If that skill isn't available to you, stop before intake and ask the human to install the plugin: a loop without it has no cold review, and the merge gate never passes.

Start the parent under something that keeps it taking turns until the goal is met, such as the agent's goal command or a stop hook. The plugin README shows the start command for each agent it supports. The condition to give it:

```
Follow LOOP.md in <repo>. The goal: <a sentence or two, or a link to a doc, note or tracker item>. Done when the latest STATUS block, pasted from command output, shows every task for this goal merged or cancelled by a decision (follow-ups included), no task or decision open, nothing in flight, every Done when check on the goal item passing, and main's CI green. Also stop when the STATUS block shows the run waiting on the human, or after 200 turns.
```

A goal command's evaluator is often a small model that reads only the transcript and runs no tools, and evaluators like it tend to be generous. So it must judge command output, not your summary of it. End every round with a STATUS block: run the status commands in `GOAL.md` and paste their raw output under the heading `STATUS`, with nothing rewritten:

- the goal's tasks from the tracker, with their status and assignee
- open and merged PRs for the goal's branches, with check state
- main's latest CI result and commit (`harness/loop-status.sh` in this plugin prints these and the PRs from the repo host)
- each **Done when** check's command (from the goal item) and its exit code, once every task is merged
- the goal's open decisions

Where the tracker has no command-line client, the raw result of the tracker tool's list call counts as command output. Paste it as returned.

Any other agent harness needs an equivalent: something that restarts the parent with the same prompt until the STATUS block shows done.

## Hard stops

The repo host's branch rules are the guard. A rule on main that requires a pull request with every thread resolved, requires the CI checks to pass on an up-to-date branch, and blocks force-pushes and deletion binds every agent and every token, whether hooks run or not. Intake checks these rules with `harness/branch-rules.sh` (step 1) and asks the human to set any that are missing. You never change them yourself.

On top of that, a pre-tool hook (`harness/hard-stops.sh`, wired in `hooks/` and `cursor/`) runs a short deny list for the agents that load plugin hooks. It reads each command as text and refuses when it can't tell, so a command it can't read plainly is refused rather than guessed at. A command that takes more than 40 seconds to check is refused too; split it. It acts only while `<git-common-dir>/loop/active` exists. It denies the step and tells the agent to ask the human when the step would:

- push to main or to a branch without the loop's prefix (a plain push to the PR media branch is fine), or force-push with anything but `--force-with-lease` alone
- merge any way but `gh pr merge <number>`, which runs the merge gate in step 9 (`harness/merge-gate.sh`)
- write to main through the host's API, write a file through the API without naming the branch, or change a branch through the API
- change the repo's settings, rules, branch protection, secrets, keys or collaborators on the host
- read or write credential files: `.env*`, keys and certificates, `~/.ssh`, cloud and package-registry credentials
- write a gate workflow by any route, renaming or deleting it included: `.github/workflows/loop-review.yml` (or `.yaml`) and each `- gate-workflow:` file in `GOAL.md`. The same goes for another CI system's config (`.gitlab-ci.yml`, `.circleci/`, `.buildkite/`), whose gate jobs share a file or folder with the rest
- write a workflow that runs on `pull_request_target` or `workflow_run`, grants a write permission or sets no top-level `permissions:`, names the `loop-review` check, posts or reads commit statuses or check runs, reads a secret other than `GITHUB_TOKEN`, or reviews, approves or merges a PR. The hook checks what a file write adds, and before a push it checks every workflow the pushed commits add or change; the merge gate checks the PR's again
- write the hook and harness settings, `GOAL.md` or the run marker, or delete the run folder
- remove a worktree without the loop's prefix
- match a `- deny:` line under **Ask first** in `GOAL.md`: deploys, migrations against a real database, and anything else a command pattern can express
- post a PR review or a `loop-review` line, from any named agent but the cold reviewer. The cold reviewer itself may only post comment reviews and replies: no approvals, requested changes or resolved threads, and no git commands that commit, merge, rebase, reset, push, stash, check out over the work tree or move a ref.

Apart from those, CI is the loop's to write: a task may add, change or delete a workflow under `.github/workflows/` like any other file. Two rules rest on you and on the cold review, because the hook can't judge them:

- Don't weaken a check that's already there. Dropping a job or step, adding `continue-on-error` or an `if:` that skips it, narrowing its `on:` paths or branches, lowering a threshold or renaming a required job all need the human's yes through a decision (`DECISIONS.md`).
- Write workflows only once the gate is in place: `loop-review.yml` and the gate workflows are on main and `loop-review` is a required check (intake, step 1). Until then, CI changes wait for the human.

Changing `.loop/settings.md` outside intake needs the human too. The hook can't tell intake from later, so that one rests on you and on the review of the PR that lands it.

Where your agent doesn't run the plugin's hooks, follow this list yourself, and run `harness/merge-gate.sh <pr>` before every merge. The branch rules still hold you. A permission classifier, such as auto mode's, is a second look on top of both, not a replacement. Every subagent runs under the same hook.

## The flow

Setup (steps 1 to 4) runs once at the start of a goal, and again for any task added later. Rounds (steps 5 to 9) repeat until the goal is done. Main is checked at the start of every round and after every merge.

### 1. Intake: understand the goal, ask only for the gaps

The human starts the loop with a prompt or a resource: a sentence, a doc, a note, or a tracker item. Work out everything else you can, and ask only for what you can't.

1. **Read what you were given**, and anything it links to directly. It is the human's description of the goal.
2. **Read the repo:** its agent guidance (`AGENTS.md` or similar), README, CI config and build files for the build and test commands, recent merged PRs for conventions, the code the goal touches, and `.loop/settings.md` if an earlier goal left one. Then read the `engineering` skill's index and the areas the goal touches, from the `engineering` plugin: its rules shape the tasks, and some need a person first, such as signing identities or a storage bucket. If the skill isn't available but the repo's agent guidance gives an address for the rules, read them there. If you have neither, say so in the intake batch and carry on without them.
3. **Fill the checklist** in `GOAL.template.md`. Mark each field with its source: given, settings, inferred (with the evidence), default, or missing.
4. **Ask once, for the gaps only.** Put in one batch every missing field, every inferred field the checklist marks **confirm**, and the **Done when** checks unless the human gave them word for word. Show your draft answer beside each question so most can be answered with a yes. Don't ask anything the repo, the settings file or a default settles.
   - If you can decompose without the answers, do steps 2 to 4 first and put step 3's decisions in the same batch, so the human is asked once.
   - In an interactive session, ask there.
   - Otherwise, create the goal item with your draft and one approve decision, "Confirm goal setup" (`DECISIONS.md`), assigned to the human. Notify as the settings say and stop with status waiting. Nothing is authored until it is answered.
5. **Write it down** once answered:
   - the goal statement and **Done when** checks on the goal item
   - this run's settings to `<run-dir>/GOAL.md`, with the goal item's ID and the harness settings `GOAL.template.md` lists
   - then the run folder's absolute path to `<git-common-dir>/loop/active`, which turns the hard stops on. From here `GOAL.md` and the marker are locked, so settle the settings first. Changing them later needs the human.
   - then check the hard stops are live: run `git push --dry-run origin HEAD:<main>`. The harness must refuse it. If it runs, the hooks aren't active here (Codex runs a plugin's hooks only once the human trusts them). Tell the human, and follow every hard stop yourself until they fix it.
   - then, on GitHub, check the repo host's rules on main: `harness/branch-rules.sh --repo <owner/repo> --branch <main> --check <job>` with one `--check` per required CI job, plus `--check loop-review` if the repo uses `templates/ci/loop-review.yml`. If it reports anything missing, raise one decision (`DECISIONS.md`) listing the gaps, with the ruleset that `--print-ruleset` prints and the command to apply it. Applying it is the human's. Work carries on meanwhile, and merges still go through the merge gate, with the hook as the only guard until they answer.
   - then, if the goal needs CI changes, check the order and the token. The human adds `loop-review.yml` and every gate workflow to main first and makes `loop-review` a required check; the loop owns the rest of CI after that. The token that pushes needs permission to write workflows, or the host refuses any push that changes one: a classic token's `workflow` scope, a fine-grained token's "Workflows: Read and write", or a GitHub App's `workflows` permission. A classic token's scopes show in `gh api -i user` under `X-OAuth-Scopes`; a fine-grained token's or an App's can't be read that way, so say in the intake batch that the first workflow push will tell. If either is missing, put it in the intake batch with the exact setting to change.
   - if the PR media setting is a branch, create it if it doesn't exist, from an empty commit so it carries no code for CI or preview deploys to build: `git commit-tree -m "loop media [skip ci]" 4b825dc642cb6eb9a060e54bf8d69288fbee4904` prints a commit, then `git push origin <that commit>:refs/heads/<media branch>`. Authors upload captures to it
   - repo-wide settings to `.loop/settings.md`. If the file is new or changed, add a small task to land it through the normal PR flow. The next goal in this repo then asks only about the goal itself.

If the goal is ambiguous in a way that changes what gets built, that goes in this batch, not into a guess. Decisions that come up later go through step 3.

### 2. Decompose into tasks

Break the goal into tasks that each:

- end in one PR a reviewer can read in one sitting (as a rough guide, under about 400 changed lines)
- have acceptance criteria a reviewer can check without asking anyone: behaviour, tests that prove it, commands to run. Each criterion names how an agent verifies it: the command, test or capture. A criterion only a person can check goes to step 3 as a question now, not after the merge, and a criterion an agent can measure never becomes a check for a person
- name the files or areas they expect to touch
- get a size: **small** (well specified, local, low risk) or **large** (spans areas, vague, or risky)

Create each task in the tracker under the goal item, with its acceptance criteria, size and expected areas, tagged with the goal so you can list them later.

### 3. Scan for human input early

Before any work starts, go through every task and list what it will need from the human: decisions the goal doesn't settle, access or credentials, accounts, secrets, certificates, app registrations, repo settings, design choices, approvals for anything in "When to ask", and the checks only a person can make. Ask for these before the first task starts, not when a task stalls on them. Reserve a person's checks for what no agent can observe. Ask them all at once: raise one decision for each (`DECISIONS.md`), linked as blocking the tasks that need it, and notify the human once, as the settings say.

Those tasks now show as blocked in the graph. Carry on with the rest. Repeat this scan whenever tasks are added, including follow-ups from review (step 8).

### 4. Build the dependency graph

Use the tracker's relationship feature to link each task to the tasks it depends on (blocked by / blocks). Link only real dependencies: a task that needs another's code, API, schema or migration to build on. Touching the same files is not a dependency. Run such tasks at the same time: whichever merges second rebases on the new main, and the merge gate's rebase-and-CI check catches a conflict. If two tasks would rewrite the same lines, make them one task instead. A follow-up is always the one blocked: link it as blocked by the task it came from, never the other way, because that task is already under way. Decisions are part of the graph. A task is **ready** when everything it depends on is merged or cancelled and every decision blocking it has been answered and recorded (it carries `loop-read`). Check the graph has no cycles.

### 5. Take up to 3 ready tasks

Start a round whenever a subagent reports back, and, where your harness can wake you on a timer, at least every 10 minutes while a subagent or CI is running, so a slot never sits empty waiting for the next report. At the start of each round:

1. **Check main.** Read the latest CI result on main. If it is red, fixing main becomes the top task (see "Watching main") and nothing new starts until it is green, except the `main-fix` task itself.
2. **Reconcile.** First read the answers on decisions the human has closed that don't carry the `loop-read` label, and act on and record each as `DECISIONS.md` says, ending with the `loop-read` label. When an answer is about a limit, act on it once: skip the reset if the task's `limit_lifted_by` already holds the decision's ID (a stop came before the label). To keep going, reset the count that hit the limit to 0 and set `limit_lifted_by` to the decision's ID in the same write, and say so in a task comment. Otherwise do what it says, such as dropping the task (`DECISIONS.md`).

   Then list the goal's tasks that have an `owner` in their loop state, or that the tracker shows as in progress, in review or blocked, or as done while their stage isn't merged (some trackers close a task themselves when a PR that names it merges). Their status, stage and comments are the last word of authors that may be gone, so treat them as claims. Leave alone any task with a subagent at work on it: an author or reviewer you started in this session that hasn't reported back. Read it, but write nothing to it until it reports. For every other task, read its loop state and comments, then its PR and CI on the repo host. Where the two disagree, the repo host wins: fix the tracker and say so in a task comment. Resolve any unresolved thread where a reviewer started after the author's dispute has replied that it withdraws the finding (step 8). Count any review the task hasn't counted yet, as "Limits" below says (its `review_id` differs from `counted_review`), before you check the cases, so a review posted before a stop counts toward the limit. Then take the task through the first of these cases that fits:
   - **Waiting:** an open task, or a decision without `loop-read`, is linked as blocking it. Set it to blocked if it isn't, then release it if it has an owner, in that order, so it holds no slot and a stop between the two writes leaves it blocked. Once nothing blocks it, the blocked case below sets it to ready, and step 3 takes it when a slot is free.
   - **PR merged:** a stop came between the merge and closing the task. If the merged PR's head branch is the `branch` you recorded, release the task if it still has an owner, then finish step 9's close-out from the merge commit. If it isn't, the `pr` field points at the wrong PR: release the task and raise a decision (`DECISIONS.md`).
   - **PR closed without merging:** release it, set it to blocked with a comment, and raise a decision (`DECISIONS.md`) if none has been raised since the PR closed. The open decision then keeps the task in "Waiting". If the human answers to start again, clear `pr` and the stage, write a new branch and worktree, and set the task to ready; as "Who writes which field" allows. If they reopen the PR, carry on as before.
   - **At a limit** (see "Limits" below): set it to blocked if it isn't, release it, and raise a decision if none has been raised since it reached the limit (`DECISIONS.md`). Never start an author or reviewer on it.
   - **Blocked, with nothing open blocking it:** a `main-fix` task held by main stays blocked while main is red and its PR is open, but if no decision has been raised since it was blocked, raise one now, as the next case says. Otherwise, if an author or a limit blocked it after its last decision was raised, release it and raise a decision now (`DECISIONS.md`): a stop cut that short. A task held by the gate for another reason stays blocked while every reason the gate gives is one that case covers. Once the gate gives a reason an author or reviewer can fix, such as a branch behind main, failing CI or a review that doesn't cover the current changes, it moves on as below. Otherwise whatever blocked it is done. If it has an open PR, set it to in review and take it through the cases below in this same round, so a PR that only needs a merge or a review gets one instead of a new author. If it has none, set it back to ready.
   - **Fixing main, held by main:** the task has the `main-fix` label and the gate refuses its PR only because main is red. Put the `main-fix` label on the PR if it lacks it, then run the gate again. If it still refuses because a check failing on main can't run on a PR, such as a deploy or release job, release the task, set it to blocked and raise a decision (`DECISIONS.md`) that names that check and says the loop can't merge past it: the human either gets it green on main or merges the PR by hand. The task stays blocked until main is green or the PR has merged; the "Blocked" case above doesn't move it on before then.
   - **Waiting on the merge:** the merge gate passes, step 9's other checks pass, and the latest review needs nothing more from an author (it showed no findings, or its ID is `handled_review`). Release it, so an author left over from an earlier session stops at its next owner check, then merge it (step 9).
   - **Needs an author:** no PR yet; the stage is authoring or actioning review (an author stopped partway); CI is failing; the branch needs a rebase; the latest review shows findings and its ID isn't the task's `handled_review`; or a check from step 9 that the gate can't see fails, such as the acceptance checks or a follow-up's link. (A head branch that isn't the recorded one goes to the human as a decision instead.) Assign it to a fresh author as in step 4 below, at its current tier unless step 6's escalation signals now hold, and brief it to carry on from that stage.
   - **Waiting on a review:** CI has finished on the head commit, the latest review needs nothing more from an author (there is none yet, it showed no findings, its ID is `handled_review`, or its line won't parse), and either the PR has no review on its current changes, a dispute was posted after the latest review, or the latest review's `loop-review` line won't parse. These are things the repo host and your own fields show, so an author that sets its stage too early can't start a reviewer. Start a full review or a delta check, whichever the end of step 8 picks. The task keeps its owner, and no author is started.
   - **Held by a red main:** the gate refuses only because main is red, and the task isn't the `main-fix` task. Leave it as it is: it keeps its owner and status, raises nothing, and merges once main is green ("Watching main").
   - **Held by the gate for another reason:** CI has finished, the latest review needs nothing more from an author, and no case above fits, but the merge gate refuses for reasons no author or reviewer can fix, such as a draft PR, no CI checks on the head, or a merge that would deploy. Release it, set it to blocked, and raise a decision (`DECISIONS.md`) that quotes the gate's message, if none has been raised since the gate started refusing. An answer alone changes nothing the gate reads, so the decision says what does: the human fixes what the gate names (marks the PR ready, gets CI to run, or sets the merge rule in `GOAL.md`), or merges the PR by hand. The task stays blocked while every reason the gate gives is one of these. Once the gate passes, the PR merges, or the gate gives a reason an author or reviewer can fix, the "Blocked" case above moves it on.
3. **Fill free slots** with ready tasks, up to the parallel limit in `GOAL.md` (default 3), in this same round, right after reconcile: don't wait for CI or a review to finish first, and don't hold a ready task back because another task touches the same files. Every task with an `owner` takes a slot, and only a ready task with no owner can fill one. Take a ready `main-fix` task first, whatever the slots (step 1 still lets it start). Where the tracker guide gives tasks a priority the human sets, take higher priority before lower next. Within a priority, take ready follow-up tasks, then tasks that unblock the most others.
4. **Assign them** in the tracker before you start any subagent. For each task, assign it to the agent's tracker user named in `GOAL.md`. If the tracker has no user for the agent, leave the assignee as it is and add the `loop-owned` label. Then write your part of its loop state: `owner`, a new ID for this author such as `abc-12/author-2`, and, on a task's first assignment, its tier, branch, worktree and `tries` of 0. On a later assignment, change only the owner, plus the tier and round when escalation applies (step 6), and keep every other field as it is: the counts carry over, and the branch must stay the one the PR is on. Check the task isn't blocked and isn't at a limit before you write anything; if it is, treat it as blocked as in step 2. A task with no owner needs a free slot, whichever case sends it here; if every slot is taken, leave it for a later round. The one exception is a task with the `main-fix` label (see "Watching main"): it takes an extra slot, in step 3 as well as here, because the owned tasks can't merge and give theirs back until main is green. Read the task back, and start an author only on a task whose assignment and owner read back as you wrote them. Before you write a new owner on a task that had one, stop its previous author if it may still be running and your harness lets you. The status stays as it is: the author moves it to in progress when it takes the task up.

Each task gets its own worktree and branch, created from current main as "Worktrees" below describes.

### 6. Author subagent works the task to a PR

Pick the model from the task's size: the fast tier for small tasks, the strong tier for large ones (tiers are named in `GOAL.md`). Don't use a router model to choose. Size is set at step 2, and the tier only changes by the escalation rule below. The author's brief, saved in `work/<task>/author.brief.md` (scratch: it can be rebuilt from the task), gives it:

- the task, its acceptance criteria, and what is out of scope
- that a red `loop-review` status, or a failed or cancelled `loop-review-verdict` job, is the review's verdict, not CI it can fix: it clears when a cold review passes the PR
- its worktree and branch, and the build and test commands
- to commit and push its branch after each working step, so a removed worktree loses little
- the repo's agent guidance
- the `engineering` skill, or the address the repo's agent guidance gives for its rules when the skill isn't available, with the areas the task touches: the author reads them before it writes code, and says in the PR which rule it departs from and why
- its task item, its owner ID, and its part of the tracker as "Tracker conventions" sets out, with the tracker guide (`trackers/<tool>.md`, both guides for GitHub Issues with a board) for how those writes look in the tool `GOAL.md` names
- the PR media setting, for captures of visible changes (item 3 below)
- the report form under "Keeping your context small", for every report back
- the rules: stay in scope (anything out of scope it notices goes to a follow-up task linked as blocked by its own, not into the PR), add or update tests that prove the criteria, run the full test suite before opening the PR, never touch main or another task's branch, start no subagents of its own, take no step from "When to ask", and write in the tracker only to its own task and the follow-ups it creates. Force-pushing its own branch after a rebase is fine.

The author owns the task from here until you merge it:

1. **Take it up.** Read the task. If its `owner` isn't the author's own ID, another author holds it: stop and report back. Otherwise post a comment that work has started. On a task with no PR yet, also set the status to in progress and the stage to authoring. On a task that already has one, carry on from the stage it shows, and set the status to in review if it says anything else.
2. **Keep it current.** Post a task comment at each step worth knowing: a failed approach and why, a scope question, a rebase. Read the task's `owner` again before every push and every tracker write, and stop at once if it isn't its own ID: a newer author has the task. This is what stops an older author that the parent couldn't stop itself, such as after a restart.
3. **Open the PR** with the task linked and a description of what changed and how it was tested. The description has two more parts, so a reviewer or a person can judge the PR from it:
   - **Evidence:** each acceptance criterion, the command that verified it, and that command's output (trimmed to the lines that show the result). Check that the command measures the criterion itself, not something near it.
   - **Not verified:** what the author couldn't check, and why. Write "nothing" only when every criterion has evidence.

   When the change is something a person sees, such as a screen, page, UI state, generated image or output a person reads, show it in the description so whoever oversees the run can judge it without checking out the branch: a screenshot for a state, a short video or GIF for a flow or animation, before and after where something changed. Render it from the app's fake-data mode where it has one, so it needs no account and shows no real data. When nothing changes that a person sees, say so in one line. If a capture can't be made, say why.

   Put the captures where the PR media setting says; you put that setting in the author's brief. Evidence lives outside git and expires, because anything kept in the repo grows forever and needs pruning:
   - **bucket**, the preferred setting: the repo's CI renders the captures and uploads them to an object storage bucket under `<repo>/pr-<number>/<commit>/`, where a lifecycle rule deletes them after about 90 days, and writes their links into the PR so they show inline. The author makes the change's captures part of what CI renders, through a capture script CI already runs or a workflow step that needs no secret, then checks once CI has run that the links show the change. Captures use fake data only: anyone with the link can read a public bucket path. Authors never hold the bucket's keys; CI does, with a short-lived or write-only credential scoped to the evidence path and withheld from fork builds.
   - **artifacts**, where CI already uploads captures but there is no bucket: CI uploads them as a build artifact with a retention period (on GitHub Actions, `retention-days`), and the PR links the artifact. They download rather than show inline.
   - **branch**, only when the human chose it at intake knowing it grows: a branch that is never merged. Authors share it, so they never check it out: each file goes up through the repo host's API as its own commit, under a folder named for the task (on GitHub, `gh api -X PUT repos/<owner>/<repo>/contents/<path> -F content=@<file.b64> -f message=<message> -f branch=<media branch>`, with the file base64-encoded on one line first (`base64 -w0` on Linux; macOS `base64` doesn't wrap), and `[skip ci]` in the message so the upload runs no CI; send the fields this way, not with `--input`, so the branch is visible to the hook; to replace a file, add `-f sha=<its current sha>` from a read of that path on the branch; on a conflict, read it again and retry). Show them in the description by their full URL on the repo host, because a relative path doesn't render in a PR: on GitHub, an image or GIF as `![what it shows](https://github.com/<owner>/<repo>/blob/<media branch>/<path>?raw=true)`. A video on a branch doesn't play inline in a PR, so link it under a still or a GIF of the same flow.
   - **none yet**: the repo's CI doesn't upload evidence and no branch was chosen. The author describes what it would have captured and how to reproduce it, under Not verified. Setting up the upload is the human's (step 3), because it needs the bucket's credential, a repo secret the hard stops keep out of the loop's workflows.

   Never commit review captures to the task's branch. Screenshots the repo keeps in its README or docs, regenerated by the change, are part of the change, not evidence. On the task, link the PR, set `pr`, set the status and stage to in review, and post a comment with the test commands and their exit codes.
4. **When stuck**, on something it can't do or a step from "When to ask", set the status to blocked with a comment saying what it needs, and report back. You release the task, then turn what it needs into a decision (`DECISIONS.md`) linked as blocking the task. If you stop between the two, step 5's reconcile finishes the job, because it lists blocked tasks. Once the decision is answered, step 5's "Blocked" case moves the task on: back through the reconcile cases if it has an open PR, or to ready, where step 5 assigns it afresh.
5. **Report back** to you in the report form under "Keeping your context small": 10 lines or fewer. The detail goes in the PR and the task, where you can read it if you need it.

Then check its work. Read the task back and compare it with the repo host: the linked PR exists and is the author's, and the status and stage match what the PR shows. Correct anything that doesn't, in a comment that says you corrected it and why. An author's word in the tracker is a claim, the same as its report.

If the author's harness gives it no tracker tool, write its part for it: in progress when you start it, the rest from its report as soon as it reports. Everything else in this file holds.

**Escalation.** A fast-tier task moves to the strong tier when CI fails twice on its PR, or when blocking findings are still open after its first review cycle. Start a fresh strong-tier author with the original brief, the PR and every review so far. Before you start it, write the new tier, the round and a new owner ID to the task's loop state, and post the change as a task comment. A strong-tier task that hits the same signals follows the failure and review-cycle limits instead. If the harness lets a fast-tier author consult a stronger model on hard steps, such as an advisor tool, the brief may allow it.

### 7. Fresh agent does cold adversarial review

Start a new subagent on the strong tier that has never seen the task's work, using the `cold-reviewer` agent where your agent has it. Tell it to use the `cold-review` skill and follow its `REVIEW.md`, to check the PR against the `engineering` skill's areas the PR touches when that skill is available, that an agent loop started it, and to report back only the review ID, the verdict and the counts, in 10 lines or fewer, and give it the task's acceptance criteria, the PR, and the repo's agent guidance. Never give it the author's brief, report or reasoning: the point is a reader who only has what the PR shows.

It runs the tests itself and posts one review on the PR with inline comments. The review's body is the summary, and it ends with the machine-readable `loop-review` line that `REVIEW.md` defines. Read the verdict and counts from that line in the PR's reviews on the repo host, not from the reviewer's report and not from plain PR comments. The verdict covers the commit the review was on. If the line is missing or won't parse, treat the review as no verdict, not as zero findings, and run the review again.

### 8. Author actions every comment

No review comment is dropped. Each one is either fixed in this PR or handed to a follow-up task. Send the author subagent back to the PR (the same one if it is still running, otherwise a fresh one on its current tier with the original brief plus the review, under a new owner ID you write first), and tell it to follow the `cold-review` skill's `ACTION.md`. It reads the verdict and counts with `harness/review-verdict.sh <pr>`, posts them as a task comment in its own words (only the reviewer writes the `loop-review` marker; the harness refuses any PR review an author posts by command, and the marker in one posted through an MCP review tool), and sets the stage to actioning review.

`ACTION.md` says how it reads the threads, gives every comment one outcome (fix it in this PR, hand it to a follow-up, or dispute it with evidence), replies on each thread and resolves the fixed and handed-on ones. Blocking findings are always fixed in this PR, never handed on. In a loop:

- **A follow-up is a tracker task.** Handing on is for non-blocking findings only, when the fix is out of the task's scope or would change more than a few lines: a small fix gets a cheap delta check, a large one a full review (see the end of this step). Create the task in the tracker with the finding, its evidence and the file and lines. Link it as blocked by this task, as step 4 says, never as blocking it, tag it with the goal and mark it as a follow-up. The reply on the thread names the task's ID.
- **A disputed thread stays unresolved.** The next cold reviewer judges the dispute. If the reviewer withdraws the finding, you resolve the thread with `ACTION.md`'s `resolve-thread.sh`: the reviewer doesn't resolve threads, and the author may be gone. If not, the finding stands and must be fixed or handed on.

When every comment is handled, the author posts what it fixed, handed on and disputed as a task comment, sets the stage back to in review, and reports back. Check its replies on the repo host, then set the task's `handled_review` to the ID of the review it actioned. That field is yours, so who posted last on a thread doesn't matter, even when the reviewer and the author share an account.

Follow-up tasks go through step 3 and into the graph like any other task, and step 5 takes them ahead of other tasks of the same priority. The goal isn't done until they are merged too.

Then pick the next check from what the author did. Measure the PR's own changes against the base branch, so a rebase onto a newer main doesn't count, and measure them since the last full review, so several small rounds can't add up to a large change:

- **None:** the author changed none of the PR's changes, and disputed nothing. The review still covers the PR, and a rebase that leaves its changes the same keeps the verdict.
- **Full cold review** (step 7): the review had a blocking finding, a blocking finding is disputed, or the changes since the last full review add or delete a file, change more than 40 lines (added plus deleted, as `git diff --numstat` counts them), or change behaviour no finding asked for. Any change after a delta check also needs a full review, so one full review is followed by at most one delta check. Tell the reviewer only which earlier findings were blocking, handed on or disputed, so it can check each one, as well as reviewing the new changes.
- **Delta check** in every other case, once per full review: start the cold reviewer, told to run `REVIEW.md`'s delta check. It confirms each fix and posts a short review whose `loop-review` line carries `"scope": "delta"`. It raises only blocking findings, so it never starts a round of non-blocking ones; any blocking finding it raises needs a full review next. If it reports that the PR needs a full review and posts nothing, that isn't a failed try: write a task comment that says so and names the head commit, then start a full review. Reconcile reads that comment, so after a restart you start the full review, not the same check again.

Count each new review as "Limits" below says, and don't start a reviewer on a task at a limit. When a task reaches a limit, stop work on it: set it to blocked with a comment naming the limit, release it, and ask the human. Reconcile lists blocked tasks and checks limits before it assigns anything, so a stop partway through leaves nothing it would reassign.

### 9. Merge and move on

Merge only when all of these hold, each checked by you just before the merge. `harness/merge-gate.sh <pr>` checks every one the repo host can show; the hook runs it on every merge, and you run it yourself where there is no hook. The gate reads the PR and its review threads through the repo host's GraphQL API (`gh pr view` and a thread query), so where that API is refused it refuses every merge: tell the human, who merges by hand:

- the branch is rebased on current main, and CI has passed on that rebased commit
- the latest review's `loop-review` line exists, shows 0 blocking findings, and was posted on the PR's current changes (the head commit, or one with the same changes against main)
- every review comment has a reply with either a fix commit or a follow-up task ID, and every thread is resolved
- each follow-up task named in those replies exists in the tracker, linked to this task
- the task's acceptance criteria checks pass
- the PR's head branch is the `branch` in the task's loop state, which you wrote, not the author
- if the PR has the `main-fix` label, the task has it too: only you label tasks, but anyone with access can label a PR, and the gate lets a `main-fix` PR merge while main is red. If the task lacks it, take the label off the PR and run the gate again

The author's status and stage don't count toward any of these. If the task says in review but the gate fails, the gate wins. If the gate passes but the task lags, merge, then correct the task with a comment.

Release the task before you merge, so no author can push after the gate has passed, and merge the head commit the gate checked (`gh pr merge --match-head-commit <sha>`, or the `sha` field of the merge API). Merge with the method in `GOAL.md`. Then check main's CI on the merge commit and close the task yourself. The merge is your act and the author has finished by then, so done is the one status you always write: set the task to done with the merge commit in a comment and set the stage to merged. Leave the assignee as the record of who worked it. Remove the worktree and fill the slot with the next ready task.

When several PRs are ready at once, merge one at a time. Each later one gets rebased on the new main and its CI re-run before it merges.

## Worktrees

The parent may itself be running in a worktree: Remote Control and similar harnesses can create one per session, and may clean old ones up on a schedule. So:

1. **Find out where you are** at startup: compare `git rev-parse --git-dir` with `git rev-parse --git-common-dir`. If they differ, you are in a worktree. Record the main checkout's path (the parent of the common dir) in a comment on the goal item.
2. **Create task worktrees from the repo, not inside your own folder.** Fetch, then `git worktree add <dir> -b <branch> origin/<main>`. This works from inside a worktree. Put `<dir>` beside the main checkout or under the path `GOAL.md` gives, never nested in your own checkout.
3. **Name them so a cleanup can tell them apart.** Use the prefix from `GOAL.md` (default `loop-`) for both the folder and the branch, with the goal and task in the name, e.g. folder `loop-<goal>-<task>`, branch `loop/<goal>/<task>`. Never reuse names another harness uses for its own sessions.
4. **Record each worktree's path and branch** in the task's loop state when you assign the task, before starting its author.
5. **Remove the worktree** with `git worktree remove` after its PR merges, and delete the local branch. Never remove a worktree you didn't create.
6. **On restart, check each in-flight worktree still exists** (`git worktree list`). If a cleanup removed it, recreate it from the task's remote branch if it was pushed, or from main if not, and note it in a task comment. Authors push their branch early and often so a removed worktree loses little.

Your own worktree can disappear too. Keep nothing in it that isn't in `GOAL.md`, the tracker or a pushed branch.

## Checking

Every claim of progress needs evidence you read or produced yourself, never a subagent's word:

- tests and builds: run them, or read the CI result for the exact commit
- PR state: query the repo host for threads, reviews and checks
- tracker state: read it back after you change it. What an author wrote there is its claim, so check it against the repo host before you act on it.

If a check can't be run, the step isn't done. Record why.

## Watching main

Check main's CI at the start of every round and after every merge. If it is red:

1. Stop starting new tasks. In-flight tasks may keep working but none merge.
2. Find the cause: the failing job, and the commit that broke it.
3. Create a fix task at the top of the graph, give it the `main-fix` label, assign it as step 5 does (write the owner and the assignment comment), and run it through steps 6 to 9 at once, on the strong tier. It doesn't wait for a free slot: it runs on top of the parallel limit. Put the same label on its PR as soon as the author reports it opened (reconcile adds it if a stop came first): the merge gate lets a `main-fix` PR merge while main is red, once every check failing on main has passed on the PR. No other PR merges until main is green.
4. Revert a merge instead only if `GOAL.md` allows reverts and the fix isn't quick. Otherwise ask.
5. If main is still red on the same check after a `main-fix` PR merged, don't start another fix task: the gate matches checks by name only, so the PR may have passed a different job with the same name. Raise a decision, unless one about it has been raised since that merge.
6. If a red main has nothing to do with the goal's tasks, still fix it if it is quick and in scope, otherwise ask the human.

New work resumes once main is green again.

## When to ask the human

Merging task PRs that meet the merge rules in step 9, commenting on and resolving threads on those PRs, closing the PR of a task a decision dropped, and creating and updating this goal's items in the tracker are part of the loop and need no question. An author updates only its own task and creates only follow-ups linked to it. The goal item, decisions and other tasks are yours. Everything else outward-facing waits for the human. Stop and ask before any step that:

- can't be undone: deleting data, force-pushing to main or any branch that isn't the task's own PR branch, migrations on real data
- spends money or creates paid resources
- deploys to production or touches live systems, including a merge that deploys automatically, unless `GOAL.md` says merging may deploy
- reaches outside the repo: publishing, emailing, posting, commenting anywhere other than the loop's own PRs and this goal's tracker items
- changes credentials, access, permissions or branch protection, a gate workflow or another CI system's config, or weakens an existing CI check (Hard stops)
- is listed under **Ask first** in `GOAL.md`

To ask, raise a decision as `DECISIONS.md` says: one decision, its options and what each sets off, your recommendation, and what it blocks. Then carry on with everything that doesn't depend on the answer.

## When to stop

Stop and set the goal item's status when:

- **done:** every task is merged or cancelled by a decision (follow-ups included), no decision is open, every **Done when** check passes, main is green, and the STATUS block shows all of it
- **waiting:** nothing is ready and in-flight work is waiting on the human
- **failing:** every task left has reached a limit ("Limits" under Tracker conventions). One task at a limit doesn't stop the run: block it, ask the human, and carry on with the rest
- **blocked:** something outside your reach is missing. This includes main staying red after the human answered a decision about it (a `main-fix` PR held by main, or "Watching main" item 5) with nothing the loop can do: no other PR can merge until main is green, so stop rather than spin. The same goes when every task left is held by the gate after the human answered, only for reasons no author or reviewer can fix ("Held by the gate for another reason")
- **over budget:** a round, time or turn limit is reached

The `loop/active` marker stays when you stop, so the hard stops keep holding until the human removes it. Say so in your stop comment.

Before stopping, post a comment on the goal item that names the stop reason and what the next agent should do first, and print the STATUS block.

## Surviving restarts

A run can end at any moment: compaction, a crash, a timeout, a self-stop. So:

- assign each task and write your part of its loop state before starting its author. The author updates the status, stage and comments at every stage change, so the tracker is never more than one step behind.
- keep no plan, decision or result only in your context
- on startup, reconcile every in-flight task against the tracker and repo host, and check its worktree still exists, before acting
- never redo a merged task, and never retry an approach a task's comments already record as failed

## Keeping your context small

Your context is the run's largest cost: every turn rereads it. The tracker and the repo host hold the state, so you need only enough in context to pick the next step.

- **Subagent reports are short.** Every brief asks for a report of 10 lines or fewer, in this form, and nothing else:
  ```
  task: <task ID>   pr: <number or none>   head: <commit>
  result: <PR opened | comments actioned | rebased or CI fixed | blocked | stopped>
  tests: <command> exit <code>; <command> exit <code>
  blocked on: <what it needs, or none>
  notes: <one line, such as a rebase or a failed approach, or none>
  ```
  A reviewer's report is the review ID, the verdict and the counts. If you need more, read the PR or the task. Don't ask a subagent to explain its work.
- **Read results, not raw data.** Use the harness scripts' compact output (`merge-gate.sh`, `review-verdict.sh`, `loop-status.sh`) over the repo host's raw JSON, and pass `--jq` or a field list to every API call. Don't read a task's diff unless a check you run needs it. Its list of changed files is the exception, to catch a PR that changes `.loop/settings.md` outside intake (on GitHub, `gh api repos/<owner>/<repo>/pulls/<n>/files --jq '.[].filename'`): judging the code is the reviewer's job, and the merge gate checks the rest.
- **Long conversations go elsewhere.** A thread with the human that needs several rounds, such as credentials, a design choice or a taste call, goes into a decision (`DECISIONS.md`), or a subagent of its own that reports the outcome. Don't hold it open in your context.
- **Start fresh when you can.** Start each goal in a new session, never in the one that ran the last goal. Where your harness lets you clear your own context mid-run, do it between rounds once your context passes about 200k tokens, at a point when no subagent you started is still working: first post a comment on the goal item with what is in flight and what to do next, then clear it and carry on from reconcile (step 5) with the same start prompt. Never start a second parent beside yourself: two parents would assign the same tasks. Where your harness can't clear your context, carry on: compaction is safe, because nothing lives only in your context.

## Tracker conventions

Use the tool's own features where it has them: parent and child items, relation links, statuses, labels, custom fields, comments. Where it lacks one, use the fallback below. The settings say which tool, which project, and how its statuses map onto these.

**The tracker guide.** Once the settings name the tool, read its guide, `trackers/<tool>.md` beside this file, and only that one: `orca.md`, `github-issues.md`, `linear.md`, `jira.md` or `asana.md`. The one pairing: GitHub Issues with a Projects board reads `github-projects.md` after `github-issues.md`. It says which of the tool's features hold each part below and how to call them, and where it differs from a fallback here, the guide wins. The settings win over the guide. With no guide for the tool, use the fallbacks here, and draft the mapping into the settings at intake for the human to confirm.

**Statuses.** Map the loop's stages onto the tool's states:

| Loop stage | Tracker status | Set by |
|---|---|---|
| not started, nothing blocking | ready (todo, backlog) | parent |
| blocked by a task or decision | blocked, or ready plus a `blocked` label if the tool has no such state | parent |
| authoring | in progress | author, when it takes the task up |
| in review, actioning review | in review | author; the parent when it moves a task back after a decision, or corrects one |
| stuck on something only the human can give | blocked, with a comment saying what it needs | author |
| merged | done | parent, after the merge |
| cancelled by a decision | the tool's won't-do state (cancelled, closed as not planned) | parent |
| stopped by a limit | blocked, with a comment saying which limit | parent |

Where a status the parent reads disagrees with the repo host, the parent corrects it and says so in a comment.

**Assignment.** While an author works a task, the task is assigned to the agent's user in the tracker, named in `GOAL.md`: a bot, app or integration user if the tool has one. If it has none and the loop writes as the human's account, leave the assignee alone and add the `loop-owned` label. Either way the loop state's `owner` names the author that holds the task, and it is the source of truth: only one author holds a task at a time, and an author that finds another owner stops. To release a task, clear `owner` and remove the `loop-owned` label if it has one.

Every author comment starts with its owner ID in brackets, such as `[abc-12/author-2]`, so a reader can tell it from the parent's and the human's comments when they share an account.

**Limits.** Both counts record attempts that have finished, so the last allowed attempt always runs to the end:

- `tries` counts failed approaches. It starts at 0. Add one when an author's approach fails, with the reason in a task comment. An author that ends without reporting back while you are running (a crash, or out of context) also counts, if it pushed nothing since it started, so an author that keeps dying without progress still reaches the limit. That approach isn't recorded as failed, so the next author may try it again. An author lost to your own restart doesn't count. A reviewer that ends without posting a review the script can count (no new `review_id`) counts too, with a task comment that says the reviewer posted nothing, so a reviewer that keeps failing also reaches the limit instead of starting a new reviewer every round. The exception is a delta check that reported the PR needs a full review: step 8 records that in its own task comment, and it isn't a failed try. Authors and reviewers share this one count.
- `review_cycle` counts full reviews read. The latest review is the newest one with a `loop-review:` marker, well formed or not, and `harness/review-verdict.sh` prints its ID as `review_id` and its `scope`; replies on threads don't count. A delta check (`"scope": "delta"`) doesn't add to `review_cycle`, but still sets `counted_review`; it can't start a round of its own, since any later change, and any blocking finding it raises, needs a full review next. A review whose line won't parse still counts: the script's message names its `review_id`, and that review needs a new reviewer, not an author. When that ID differs from `counted_review`, add one and set `counted_review` to that ID, in the same write. A review is counted once however many times it is read, and a reviewer started twice after a restart costs one cycle per review it posts.

A task is at a limit when `tries` has reached the failure limit in `GOAL.md`, or `review_cycle` has reached the review-cycle limit and the next check step 8 would pick is another full review: the latest review shows blocking findings, its `loop-review` line won't parse, the changes since the last full review need one, or a delta check reported that the PR needs one. A task at its review-cycle limit with only non-blocking findings left isn't at a limit: an author still answers those, and a delta check confirms the fixes. Only the human's answer to the limit's decision resets a count (step 5).

**Labels.** Every item gets the goal's label. Follow-ups also get `follow-up`. Decisions get `needs-human`, and `loop-read` once the parent has acted on their answer. The task that fixes a red main, and its PR, get `main-fix`; only you set it.

**Loop state.** On each task, in custom fields if the tool has them, otherwise as the last line of the description, rewritten in place:

```
loop-state: {"owner": "abc-12/author-2", "tier": "fast", "escalated_round": null, "branch": "loop/auth/abc-12", "worktree": "/code/loop-auth-abc-12", "pr": 41, "stage": "actioning review", "review_cycle": 1, "counted_review": 6275328303, "handled_review": null, "limit_lifted_by": null, "tries": 1}
```

Who writes which field:

- **Parent:** `owner`, `tier`, `escalated_round`, `branch`, `worktree`, `review_cycle`, `counted_review`, `handled_review`, `limit_lifted_by` and `tries`. The limits live here so an author can't reset its own count. "Limits" above says how the two counts grow.
- **Author:** `stage` and `pr`, and only while `owner` is its own ID. You write these two only to correct them against the repo host, to set the stage to merged, or to clear both when the human says to start a task again after its PR was closed.

You write your fields before starting an author or after it reports back, never while an author you started is running. That holds in reconcile too, which only reads a task whose subagent is at work. Use custom fields where the tool has them, so each side writes only its own fields. On the description line, whoever writes reads the line just before writing and keeps the other's fields as they are. An author never changes `owner`: if the owner it reads isn't its own, it writes nothing. Few trackers can update a line only if it hasn't changed, so on the description line a stale author can still, rarely, write an old owner back between its read and its write, and can push in the gap between its owner check and the push. After every assignment and release, and in each reconcile for a task with no subagent at work, read the owner back and compare it with your own last owner comment on the task. If that comment assigned an author, write that author back. If it released the task, clear the owner again. The merge gate's branch and review checks catch the rest.

**Task comments.** One per stage change, from whoever made the change. Where the tool has no comments, its guide says where they go instead. The author's: work started, PR opened with test commands and exit codes, review counts from the `loop-review` line, what it fixed, handed on or disputed, failed approaches, what it needs when stuck. The parent's: assignment (naming the owner), release, escalation, corrections, limits reached, merge commit.

**Decisions.** `DECISIONS.md` gives the fields and the rules; the tracker guide says which item, links and states hold them. The goal item and decisions aren't tasks: never assign one to an author, and leave them out wherever this file says "the goal's tasks".

**Round comments.** One comment per round on the goal item. Never edit an old one.

```
Round 7 (2026-12-06 09:10)
Main: green at 3f2a91c.
ABC-12 (#41): review found 2 blocking, 1 non-blocking. Author fixed both blocking, handed the non-blocking one to follow-up ABC-16, replied and resolved 3 threads. Re-review started.
ABC-9 (#38): merged as 7c01d2e. Rebased, CI green on 5b9e0aa, 0 open threads. Main green after merge.
Started ABC-15 on the strong tier.
Decisions: ABC-17 answered A (use the existing session table). Raised ABC-18 (approve: a merge that deploys).
```
