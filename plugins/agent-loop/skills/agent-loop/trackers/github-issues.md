# GitHub Issues

How to hold an agent loop in GitHub Issues, in the same repo as the code or another one. Read this once the settings name GitHub Issues, alongside "Tracker conventions" in `LOOP.md` and `DECISIONS.md`. Where this guide and a fallback in `LOOP.md` differ, this guide wins; the settings win over both.

This mapping is the one the `ky1ejs/pr-bar` loop ran its goals on (its `.loop/settings.md`), checked against GitHub's REST API and docs on 2026-12-10. Anything marked **unverified** was not tried.

## What GitHub Issues has, and what it lacks

| The loop needs | GitHub Issues has |
|---|---|
| a goal item | an issue with **sub-issues** (up to 100 per parent) |
| dependency links | **issue dependencies**: "blocked by" and "blocking", up to 50 of each per issue |
| statuses | open and closed, with a close reason (`completed`, `not_planned`, `duplicate`). Richer statuses only through a Projects board (`github-projects.md`). |
| labels | yes, and the loop can create them |
| custom fields | org-level issue fields on organisation repos only. A personal repo has none. |
| comments | yes, with the author's account type (`User` or `Bot`) |
| assignees | users with access to the repo. A GitHub App can't be assigned. |

## Connecting

`gh` signed in, as the harness scripts already need. The REST calls below go through `gh api`. GitHub's MCP server (`https://api.githubcopilot.com/mcp/`) covers issues, sub-issues, comments and labels; its dependency tools are behind a feature flag **(unverified)**, so use `gh api` for dependencies. `gh` 2.89 has no flags for sub-issues or dependencies, so those go through `gh api` too.

Sub-issue and dependency endpoints take the issue's numeric `id`, not its `number`: `gh api repos/<owner>/<repo>/issues/<number> --jq .id`.

## Setup at intake

Create the labels if they don't exist (`gh label create <name> -R <owner>/<repo>`): `goal`, the goal's slug, `needs-human`, `loop-read`, `follow-up`, `main-fix`, `loop-owned`, `loop:ready`, `loop:blocked`, `loop:in-progress`, `loop:in-review`, and `size:small` and `size:large`. With a Projects board, skip the `loop:` and `size:` labels: the board's fields hold them (`github-projects.md`). Creating a label in the loop's own tracker repo is part of creating this goal's items; in another team's repo, ask first.

## The goal

An issue labelled `goal` and the goal's slug, titled `Goal: <the goal>`. Its description holds the goal statement and the **Done when** checks, and the human edits them there. Its comments are the round log. Its state is the run's state: open while the run works, closed as completed once done. Put any other stop reason in that round's comment.

## Task items

- An issue labelled with the goal's slug and its size (with a board, its Size field instead), then added as a sub-issue of the goal issue: `gh api repos/<owner>/<repo>/issues/<goal-number>/sub_issues -F sub_issue_id=<task-id>`.
- **Follow-ups:** also labelled `follow-up` and linked as blocked by the origin task. Their description names the origin task and the review thread. The goal issue is the parent's alone, so an author that creates a follow-up doesn't add it there: the parent adds it as a sub-issue of the goal issue (not of its origin task) when it checks the author's work or at its next reconcile.

## Comments

Ordinary issue comments. Every comment `LOOP.md` asks for goes on the task's issue. Author comments start with the owner ID in brackets, the parent's with `[loop]`, since the loop usually posts as the human's own account.

## Decisions

A decision is an issue:

- **Title:** the decision in a few words.
- **Labels:** `needs-human` and the goal's slug.
- **Assignee:** the decider.
- **Not a sub-issue** of the goal issue: GitHub counts sub-issues toward the goal's progress, and a decision isn't work.
- **Blocks:** each blocked task is marked blocked by the decision (below). A decision about one task's merge blocks that task. A decision that blocks only a **Done when** check blocks the goal issue.
- **Answer field:** "Reply in a comment, then close this issue."

**Reading the answer.** Closed as completed is answered. The answer is the newest comment whose body doesn't start with `[loop]` (or the human's words in an `[loop] Answered by the human in this session` comment, if that came later). Closed as not planned, or closed with no such comment, is closed with no answer: reopen it, as `DECISIONS.md` says.

Assignment sends a GitHub notification to the assignee, if their notification settings allow it. These tools don't notify people of their own actions, so when the loop writes as the decider's own account (the usual case), the assignment goes out silently: notify as `GOAL.md` says, and at intake ask the human how they want to hear about decisions.

### Example

`ky1ejs/pr-bar` issue 16, a choose decision, as the loop raised it before this format had Kind and Meanwhile fields (Background shortened):

```
Question: how should the app's Keychain item behave, given the app is ad hoc signed?
Blocks: no task. It affects how v0.1.0 behaves after each update.
Background (from the review of #14, <link to the review thread>): ... macOS may ask "PR Bar wants to use your confidential information" after every update or rebuild ...
Options: A: accept this for v1, and document it in the README. B: sign with a stable identity (a Developer ID or a self-signed certificate kept on the build machine and in CI secrets), which removes the prompts but needs a certificate from you and changes signing. C: store the token outside the Keychain, which breaks the goal's "Keychain only" constraint.
Recommend: A, because B needs credentials the loop must not create and C is less safe. The first run of v0.1.0 will show whether the prompt appears.
Answer: reply in a comment, then close this item.
```

The human replied "Lets go with A for now. Register a task to come back to this later." and closed it. The loop answered "Recorded: option A for v1. The README task (#9) now documents the behaviour, and #18 is registered to come back to signing later, outside the v1 goal." Issue 18 has no goal label, so it doesn't hold up done. Both comments came from the same account, which is why the loop's comments on a decision now start with `[loop]`.

## Dependencies and the open-blocker check

- **Link** (task blocked by blocker): `gh api repos/<owner>/<repo>/issues/<blocked-number>/dependencies/blocked_by -F issue_id=<blocker-id>`.
- **Unlink:** `gh api -X DELETE repos/<owner>/<repo>/issues/<blocked-number>/dependencies/blocked_by/<blocker-id>`.
- **Read:** `gh api repos/<owner>/<repo>/issues/<number>/dependencies/blocked_by --jq '.[] | {number, state, labels: [.labels[].name]}'`.
- **Open blocker:** a blocked-by issue whose state is open. A closed blocker stays in the list. The issue's `issue_dependencies_summary.blocked_by` counts only open blockers, and `total_blocked_by` counts all of them (seen on `ky1ejs/pr-bar` issue 32). A decision is the exception: it blocks until it carries `loop-read`, open or closed (`DECISIONS.md`).
- A blocker closed as not planned also stops blocking. For a decision, that is an unanswered close: reopen it, which blocks again.

## Statuses

With a Projects board, `github-projects.md` replaces this section. Without one, labels carry the stage, since an issue is only open or closed:

| Loop stage | GitHub |
|---|---|
| ready | open, `loop:ready` |
| blocked | open, `loop:blocked`, with a comment saying why |
| authoring | open, `loop:in-progress` |
| in review, actioning review | open, `loop:in-review` |
| merged | closed as completed, by the parent, with no `loop:` label |
| cancelled by a decision | closed as not planned |

Keep exactly one `loop:` label on an open task: remove the old one in the same `gh issue edit` call (`--remove-label loop:ready --add-label loop:in-progress`).

A PR whose description says `Closes #<n>` closes that issue when it merges. Leave that phrase out of task PRs: the parent closes the task after it checks the merge, and an issue that closes itself early can look merged to a fresh agent. Link the task with `Part of #<n>` instead.

## Loop state

The issue description's last line, `loop-state: {...}`, as `LOOP.md` shows. Read the body just before every edit (`gh issue view <n> --json body`) and write it back whole (`gh issue edit <n> --body-file <file>`). Organisation repos with issue fields enabled could hold it in fields instead **(unverified for this use)**.

## Assignment

Assignees must be users with access to the repo, and a GitHub App can't be assigned. So the default is the human's account with the `loop-owned` label, as `LOOP.md` says. A repo with a separate machine user for the loop can assign tasks to it. GitHub's own coding agent can be assigned issues, but it is a different agent, not the loop's author: never assign it a loop task.

## The STATUS block

```
gh issue list -R <owner>/<repo> --label <goal-slug> --state all --limit 200 --json number,title,state,stateReason,labels,assignees
```

`stateReason` tells a merged task (`COMPLETED`) from a cancelled one (`NOT_PLANNED`). Open decisions are the open issues with `needs-human` and the goal's label. `harness/loop-status.sh` adds the PRs and main's CI. With a board, add its listing from `github-projects.md`.

## Sources

Read on 2026-12-10:

- [Sub-issues REST API](https://docs.github.com/en/rest/issues/sub-issues)
- [Issue dependencies REST API](https://docs.github.com/en/rest/issues/issue-dependencies)
- [Adding sub-issues](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/adding-sub-issues) and [creating issue dependencies](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/creating-issue-dependencies)
- [GitHub MCP server](https://github.com/github/github-mcp-server)
- `ky1ejs/pr-bar`: `.loop/settings.md`, issues 16, 18, 29, 31, 32 and 33
