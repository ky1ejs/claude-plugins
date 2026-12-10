# Asana

How to hold an agent loop in Asana. Read this once the settings name Asana, alongside "Tracker conventions" in `LOOP.md` and `DECISIONS.md`. Where this guide and a fallback in `LOOP.md` differ, this guide wins; the settings win over both.

Checked against Asana's API reference and MCP docs on 2026-12-10, but not run against a workspace. Anything marked **unverified** wasn't confirmed. Several features depend on the workspace's plan, so check the plan at intake.

## What Asana has, and what it lacks

| The loop needs | Asana has |
|---|---|
| a goal item | a **project**, with a description, sections, status updates and comments on those updates |
| dependency links | task dependencies ("blocked by"), up to 30 dependencies and dependents combined per task |
| statuses | a task is complete or not. Stages come from **sections**, or from an enum custom field on paid plans. No blocked state. |
| labels | **tags** |
| custom fields | yes, on paid plans. Text fields hold up to 1,024 characters. |
| comments | yes, as **stories** on a task. No marker for a comment written by a bot. |
| assignees | workspace members. AI teammates can be assigned in an early-access API **(unverified)**. |

Search (`search_tasks`, or the REST search endpoint) needs a paid plan and can lag 10 to 60 seconds behind a write. After a write, read the task itself, never a search, to check it.

## Connecting

Asana's MCP server is `https://mcp.asana.com/v2/mcp`. Its tools include `get_task`, `get_tasks`, `create_tasks`, `update_tasks`, `add_comment`, `get_task_stories`, `search_tasks` and `create_project_status_update` **(names unverified)**: read its tool list first. The REST API (`https://app.asana.com/api/1.0`) is the fallback, and the endpoints named below are its own.

## The goal

A **project** per goal, named for the goal:

- Its description holds the goal statement and the **Done when** checks, and the human edits them there.
- Its **status updates** are the round log: one per round, with the round comment as its text. The update's status is the run's status: on track while the run works, complete once done, and on hold or off track with the stop reason when it stops.
- Its sections are the stages (below), plus one called Decisions.

## Task items

Tasks in the project, created in the Ready section, tagged with the goal's slug and size. Follow-ups are also tagged `follow-up`, and depend on their origin task. Work the human wants later but outside this goal goes in another project, never this one, since the STATUS listing reads the whole project.

## Comments

`POST /tasks/<gid>/stories` with `text`, or the MCP comment tool. Every comment `LOOP.md` asks for goes on the task. Author comments start with the owner ID in brackets, the parent's with `[loop]`: Asana doesn't mark which comments a bot wrote.

## Decisions

A decision is a task in the project's Decisions section:

- **Tags:** `needs-human` and the goal's slug.
- **Assignee:** the decider.
- **Blocks:** each blocked task gets the decision as a dependency (below).
- **Answer field:** "Reply in a comment, then mark this task complete."

**Reading the answer.** Answered means complete. The answer is the newest comment that doesn't start with `[loop]` (or the human's words in an `[loop] Answered by the human in this session` comment, if that came later). Complete with no such comment is closed with no answer: mark it incomplete, as `DECISIONS.md` says.

Asana assignment notifies the assignee in their inbox. These tools don't notify people of their own actions, so when the loop writes as the decider's own account (the usual case), the assignment goes out silently: notify as `GOAL.md` says, and at intake ask the human how they want to hear about decisions.

An approve decision can instead be an **approval task** (`resource_subtype: approval`), where the human picks Approve, Request changes or Reject. Approved is option A, rejected is option B, and changes requested reads as an answer that doesn't settle the question. Approval tasks need a paid plan, and whether the API reports `approval_status` reliably is **unverified**, so use them only after the first one reads back as expected.

## Dependencies and the open-blocker check

- **Link** (task blocked by blocker): `POST /tasks/<blocked-gid>/addDependencies` with `{"data": {"dependencies": ["<blocker-gid>"]}}`.
- **Unlink:** `POST /tasks/<blocked-gid>/removeDependencies` with the same body.
- **Read:** `GET /tasks/<gid>/dependencies?opt_fields=name,completed`.
- **Open blocker:** a dependency that isn't complete. A completed blocker stays listed but no longer blocks. A decision is the exception: it blocks until it carries `loop-read`, whatever its status (`DECISIONS.md`).
- A decision about one task's merge is a dependency of that task, like any other. A decision that blocks only a **Done when** check gets no dependency link: the run isn't done while any decision is open.
- Each task takes at most 30 dependencies and dependents combined. A task that would pass that is too big: split it.

## Statuses

Sections carry the stage. Move a task with `POST /sections/<section-gid>/addTask`.

| Loop stage | Asana |
|---|---|
| ready | section Ready, incomplete |
| blocked | section Blocked, with a comment saying why |
| authoring | section In progress |
| in review, actioning review | section In review |
| merged | section Done, marked complete by the parent |
| cancelled by a decision | section Done, marked complete, tagged `cancelled`, with a comment naming the decision |

On a paid plan, an enum custom field called Loop stage can hold the stage instead of sections. Name it in the settings if you use one.

## Loop state

A text custom field called `loop-state`, holding the JSON from `LOOP.md` (it fits in 1,024 characters), if the plan has custom fields and the human adds the field to the project. Otherwise the task description's last line, as `LOOP.md` says. Read it just before every write and keep the other side's fields.

## Assignment

The default is the human's account with the `loop-owned` tag, as `LOOP.md` says. Asana's AI teammates can be assigned through an early-access API header **(unverified)**, and Enterprise plans have service accounts. If the workspace has either for the loop, name it in the settings and assign tasks to it while an author holds them.

## The STATUS block

```
GET /projects/<project-gid>/tasks?opt_fields=name,completed,memberships.section.name,tags.name,assignee.name&limit=100
```

or the MCP server's task list for the project, as returned. Open decisions are the incomplete tasks in the Decisions section.

## Sources

Read on 2026-12-10:

- [Asana API reference](https://developers.asana.com/reference/rest-api-reference): tasks, stories, dependencies, sections, tags, custom fields, project status updates, approval tasks
- [Asana's MCP server](https://developers.asana.com/docs/using-asanas-mcp-server)
