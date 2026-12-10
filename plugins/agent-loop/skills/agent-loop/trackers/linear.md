# Linear

How to hold an agent loop in Linear. Read this once the settings name Linear, alongside "Tracker conventions" in `LOOP.md` and `DECISIONS.md`. Where this guide and a fallback in `LOOP.md` differ, this guide wins; the settings win over both.

Checked against Linear's GraphQL API and developer docs on 2026-12-10, but not run against a workspace. Anything marked **unverified** wasn't confirmed in the docs either. Confirm the status mapping with the human on the first goal.

## What Linear has, and what it lacks

| The loop needs | Linear has |
|---|---|
| a goal item | a parent issue with sub-issues, or a project. Both have a status and comments. |
| dependency links | issue relations of type `blocks` |
| statuses | per-team workflow states, each of a type: `triage`, `backlog`, `unstarted`, `started`, `completed`, `canceled`. No blocked type. |
| labels | yes, per team or workspace |
| custom fields | no |
| comments | yes. A comment made through an app's token shows the app as its author. |
| assignees | members, plus an agent app as the issue's **delegate**, with a human kept as assignee |

## Connecting

Linear's MCP server is `https://mcp.linear.app/mcp`. Its tools cover issues, comments, labels and relations, but their names and inputs weren't confirmed **(unverified)**: read its tool list before the first call. The GraphQL API (`https://api.linear.app/graphql`) is the fallback, and the mutations named below are its own.

## The goal

A parent issue labelled `goal` and the goal's slug, in the team that owns the repo. Its description holds the goal statement and the **Done when** checks, its comments are the round log, and its state is the run's state: a `started` state while the run works, `completed` once done. A team that plans in projects can also put the goal's issues in a project, for its progress view; the parent issue stays the goal item.

## Task items

`issueCreate` with `teamId`, `title`, `description`, `parentId` (the goal issue), `labelIds` (the goal's slug and the size) and `stateId` (the team's ready state). Follow-ups also get `follow-up` and a `blocks` relation from their origin task.

## Comments

`commentCreate` with `issueId` and `body` (Markdown). Every comment `LOOP.md` asks for goes on the task. Author comments start with the owner ID in brackets, the parent's with `[loop]`.

## Decisions

A decision is an issue in the same team:

- **Labels:** `needs-human` and the goal's slug.
- **Assignee:** the decider.
- **Not a sub-issue** of the goal issue, so it doesn't count as goal work.
- **Blocks:** a `blocks` relation to each blocked task (below). A decision that blocks only a **Done when** check blocks the goal issue.
- **Answer field:** "Reply in a comment, then move this issue to Done."

**Reading the answer.** Answered means a state of type `completed`. The answer is the newest comment that doesn't start with `[loop]` (or the human's words in an `[loop] Answered by the human in this session` comment, if that came later). A state of type `canceled`, or `completed` with no such comment, is closed with no answer: move it back to the ready state, as `DECISIONS.md` says.

Linear notifies the assignee of a new assignment and of comments on their issue. These tools don't notify people of their own actions, so when the loop writes as the decider's own account (the usual case), the assignment goes out silently: notify as `GOAL.md` says, and at intake ask the human how they want to hear about decisions.

Linear's agent apps can also ask a person a question inside an agent session, as an elicitation **(unverified shape)**. Keep decisions as issues: they outlive the session, and the next agent can read them.

## Dependencies and the open-blocker check

- **Link:** `issueRelationCreate(input: {issueId: <blocker>, relatedIssueId: <blocked>, type: blocks})`. The issue in `issueId` is the one that blocks. Getting this backwards blocks the wrong task, so read the blocked issue back after linking.
- **Read** a task's blockers from its `inverseRelations` of type `blocks`: each relation's `issue` is a blocker.
- **Open blocker:** a blocker whose state type isn't `completed` or `canceled`. Linear itself stops counting closed blockers. A decision is the exception: it blocks until it carries `loop-read`, whatever its status (`DECISIONS.md`).
- **Unlink:** `issueRelationDelete` with the relation's ID.

## Statuses

Map onto the team's own states by type, and confirm the names at intake:

| Loop stage | Linear |
|---|---|
| ready | the team's `unstarted` state, such as Todo |
| blocked | the same state, plus the `blocked` label and a comment |
| authoring | a `started` state, such as In Progress |
| in review, actioning review | the team's In Review state if it has one (type `started`), otherwise In Progress with the `in-review` label |
| merged | a `completed` state, such as Done, set by the parent |
| cancelled by a decision | a `canceled` state |

Set a state with `issueUpdate(id, input: {stateId})`, using the state IDs from the team's `states`, saved in the settings at intake.

Linear's GitHub integration links a PR whose branch name or title contains the issue's identifier, such as `abc-12`, and can move the issue's state when the PR opens and merges, per team. Put the identifier in every task branch (`loop/<goal>/abc-12`) and read any state it set as a claim: the repo host still wins. A merge can set an issue to a completed state before the loop's close-out, so reconcile lists done tasks whose stage isn't merged (`LOOP.md` step 5).

## Loop state

The description's last line, `loop-state: {...}`. Linear has no custom fields. Read the description just before every write and send it back whole.

## Assignment

- **With an agent app:** an app installed with the actor set to app and the `app:assignable` scope can be set as an issue's `delegate`, while the human stays the assignee. Name the app in the settings, set it as delegate while an author holds the task, and clear it on release.
- **Default:** the loop writes through the human's own token. Leave the assignee alone and add the `loop-owned` label.

## The STATUS block

The issues with the goal's label, with their state, labels and assignee, as returned:

```
query { issues(filter: {labels: {name: {eq: "<goal-slug>"}}}, first: 200) { nodes { identifier title state { name type } labels { nodes { name } } assignee { name } delegate { name } } } }
```

Open decisions are the ones with `needs-human` and a state type other than `completed` or `canceled`. The `delegate` field in this query is **unverified**: drop it if the query fails.

## Sources

Read on 2026-12-10:

- [Linear developers](https://linear.app/developers): GraphQL API, issue relations, workflow states, agents
- [Linear MCP server](https://linear.app/docs/mcp)
- [GitHub integration](https://linear.app/docs/github)
