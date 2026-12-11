# GitHub Projects

How to put an agent loop's GitHub issues on a GitHub Projects board. Read this once the settings name a board, after `github-issues.md`. The board is a layer on the issues: the goal, tasks, sub-issues, dependencies, comments, decisions, loop state and assignment all stay as `github-issues.md` says. This guide changes only what the board holds better:

- **Status:** the board's Status field holds each item's stage, in place of the `loop:` labels.
- **Size:** a Size field holds each task's size, in place of the `size:` labels.
- **Priority:** a Priority field lets the human reorder the work from the board.
- **Dates:** Started and Finished fields give a roadmap of the work that ran in parallel.

Where this guide and `github-issues.md` differ, this guide wins; the settings win over both.

Checked against `gh` 2.89's `project` commands and GitHub's docs on 2026-12-11, but not run against a board: Projects is GraphQL-only through `gh`, and the session that wrote this couldn't reach it. Anything marked **unverified** wasn't confirmed in the docs either. Test the setup steps on the first goal.

## What a board adds, and what it can't do

| The loop needs | A Projects board has |
|---|---|
| statuses | the built-in **Status** single-select field. `gh` can't add options to it: the human adds them in the project's settings. |
| priority and size | custom **single-select** fields, which `gh project field-create` makes |
| dates for a roadmap | custom **date** fields. Iteration fields exist, but `gh` can't create them, and the loop doesn't use them. |
| views | board, table and roadmap views. `gh` can't create them, so the human sets them up once. |
| automation | built-in workflows. Two are on by default: an item that is closed, or a PR that is merged, gets Status **Done**. |
| the goal tree | the **Parent issue** and **Sub-issue progress** fields show `github-issues.md`'s sub-issues on the board **(unverified)** |

Assignees, labels and the issue's open or closed state are the issue's own, and the board shows them but can't change them. Set them on the issue, as `github-issues.md` says.

## Connecting

`gh` needs the `project` scope as well as the repo scopes: `gh auth status` lists the token's scopes. Adding a scope changes the human's credential, so they run `gh auth refresh -s project` themselves.

Every command takes the board's owner (`--owner <login>`, a user or an organisation) and its number. `item-edit` takes node IDs instead: the project's ID (`PVT_...`), the field's (`PVTSSF_...` or `PVTF_...`) and the option's. Setup writes them all into the settings, so no later step looks them up.

## Setup at intake

1. **Scope.** If `gh auth status` lacks `project`, put `gh auth refresh -s project` in the intake batch.
2. **The board.** Use the one the settings name. If the human said yes to a new one at intake (`GOAL.template.md`, Board), create it and link it to the repo:
   ```
   gh project create --owner <owner> --title "<repo> loop" --format json --jq '{number, id, url}'
   ```
   ```
   gh project link <number> --owner <owner> --repo <owner>/<repo>
   ```
   New projects start private **(unverified)**. Leave the visibility to the human.
3. **Fields.** List them:
   ```
   gh project field-list <number> --owner <owner> --format json
   ```
   Create the custom fields that are missing:
   ```
   gh project field-create <number> --owner <owner> --name Priority --data-type SINGLE_SELECT --single-select-options "P0,P1,P2"
   ```
   ```
   gh project field-create <number> --owner <owner> --name Size --data-type SINGLE_SELECT --single-select-options "Small,Large"
   ```
   ```
   gh project field-create <number> --owner <owner> --name Started --data-type DATE
   ```
   ```
   gh project field-create <number> --owner <owner> --name Finished --data-type DATE
   ```
   If a Priority or Size field already exists with other options, such as a template's `XS` to `XL`, keep it: write in the settings which options count as which, and confirm that in the batch.
4. **Status options.** The board needs one option for each row of the table under "Statuses" below. Map any that exist under another name, such as `Todo` for ready. Put the rest in the intake batch for the human to add in the project's settings. Nothing is authored until every option exists.
5. **Workflows.** In the batch, ask the human to check the project's Workflows page: leave "Item closed" and "Pull request merged" on, and turn off "Auto-close issue" if it is on. The parent closes a task only after it checks the merge, for the reason `github-issues.md` gives against `Closes #<n>`, and that workflow would close an issue the moment anyone sets Done.
6. **Views.** In the batch, suggest these to the human, who makes them in the UI:
   - **Board:** columns by Status, swimlanes by Parent issue, so each goal's tasks sit together.
   - **Table:** grouped by Parent issue, showing Status, Priority, Size, Assignees, Linked pull requests and Sub-issue progress.
   - **Roadmap:** Started to Finished, filtered to the goal's label, to see what ran at the same time.
7. **Settings.** Write into the settings the owner, number and project ID; each field's ID; each option's ID for Status, Priority and Size; and the keys `item-list` uses for the custom fields (see "The STATUS block"). Read the keys from one `item-list` call once an item is on the board **(unverified: `gh` lower-cases field names into keys)**.

With a board, skip the `loop:` and `size:` labels from `github-issues.md`'s setup. Create the others as it says.

## Putting items on the board

Add every issue the loop creates for the goal: the goal issue, each task, each follow-up and each decision. The parent adds each task, decision and the goal issue right after creating it, before anything else is written to it. An author creates follow-ups, but only the parent adds them: when it adds a follow-up as a sub-issue of the goal issue (`github-issues.md`), it adds it to the board and sets its fields in the same step. At setup, and whenever a goal starts using a board partway through, also add every open issue with the goal's label that isn't on the board yet, such as a goal issue or a "Confirm goal setup" decision made before the board existed, set its fields from its labels and stage, then remove its `loop:` and `size:` labels.

```
gh project item-add <number> --owner <owner> --url <issue-url> --format json --jq .id
```

That prints the item's ID (`PVTI_...`). Adding an issue that is already on the board returns its existing item, so the same command finds an item's ID again. Write the first values right after adding:

- **Task:** Status Ready, Size from step 2 of `LOOP.md`, and Priority P1. A `main-fix` task gets P0. Reconcile moves a task to Blocked once something blocks it, as `LOOP.md` says.
- **Follow-up:** the same, but Status Blocked, since it is always blocked by its origin task until that task merges.
- **Decision:** Status Needs human.
- **Goal issue:** Status In progress.

The parent puts the task's item ID in each author's brief, beside its issue number, with the project ID and the Status field's IDs from the settings, since the author sets its own task's Status.

## Setting a field

```
gh project item-edit --project-id <project-id> --id <item-id> --field-id <field-id> --single-select-option-id <option-id>
```

For a date field, pass `--date <YYYY-MM-DD>` in place of the option. Read the value back after writing it, as `LOOP.md` says for every tracker write: a built-in workflow can change Status at the same moment.

## Statuses

The Status field holds the stage, and nothing else does: an open task carries no `loop:` label. `LOOP.md`'s Statuses table says who sets each stage; this one says which option holds it.

| Loop stage | Status option | Issue |
|---|---|---|
| ready | Ready | open |
| blocked | Blocked, with a comment saying why | open |
| authoring | In progress | open |
| in review, actioning review | In review | open |
| merged | Done | closed as completed |
| cancelled by a decision | Cancelled | closed as not planned |
| open decision | Needs human | open |

- **Merged:** close the issue as completed, then set Done. The "Item closed" workflow sets it too.
- **Cancelled:** close the issue as not planned, then set Cancelled. "Item closed" sets Done on any close, so it can overwrite Cancelled. The issue's close reason decides: a closed task whose `stateReason` is `NOT_PLANNED` is cancelled whatever its Status says. Set it back to Cancelled when you see Done on one.
- **Decisions:** a decision still blocks until it carries `loop-read`, as `DECISIONS.md` says, whatever the board shows. Set Done when you add `loop-read`, and Needs human again if you reopen it.
- **The goal issue:** In progress while the run works, Done once it is closed.

## Priority

Priority is the human's way to steer the order from the board. The loop sets P1 when it creates a task, P0 on a `main-fix` task, and never changes a priority after that. Step 5 of `LOOP.md` reads it under "Fill free slots". P0 is first and P2 last, and a field with other options is ranked as the settings say.

## Size

The Size field holds the size step 2 of `LOOP.md` gives each task, and the parent reads the author's tier from it. Only the parent sets it, at creation. The tier changes only by `LOOP.md`'s escalation rule, so a later change to Size doesn't move a task to another tier.

## Started and Finished

The parent writes Started, today's date, at a task's first assignment, and Finished when it closes the task as merged or cancelled. Later assignments keep the first Started. The roadmap view draws each task from Started to Finished. If the settings leave these fields out, skip both writes.

## The STATUS block

Paste `github-issues.md`'s issue list, which gives each task's state and close reason, and below it the board's view of the same items:

```
gh project item-list <number> --owner <owner> --query "label:<goal-slug>" --limit 200 --format json --jq '.items[] | {number: .content.number, status, priority: .["<priority-key>"], size: .["<size-key>"]}'
```

Where the two disagree, the issue wins for open, merged and cancelled, and the board wins for the stage of an open task. Archived items may drop out of this list **(unverified)**, which is why the issue list stays the source for done and cancelled.

## Without GraphQL

Some hosted agent sessions block GitHub's GraphQL API, which every `gh project` command uses. GitHub also has a REST API for project fields and items **(unverified for this use)**:

- **Fields:** `gh api users/<owner>/projectsV2/<number>/fields` (or `orgs/<org>/...`).
- **Add an item:** `gh api -X POST users/<owner>/projectsV2/<number>/items -f type=Issue -F id=<issue-id>`.
- **Set a field:** `PATCH users/<owner>/projectsV2/<number>/items/<item-id>` with `{"fields": [{"id": <field-id>, "value": "<option-id>"}]}`.
- **List items:** `GET users/<owner>/projectsV2/<number>/items?q=label:<goal-slug>&fields=<field-ids>&per_page=100`.

Its field and item IDs are numbers, not the node IDs `gh project` uses, so a run that needs it writes both into the settings. GitHub says the user-project endpoints don't accept fine-grained tokens or GitHub App tokens. It can't create a project, a field's options or a view, so setup still needs `gh project` or the UI.

## Sources

Read on 2026-12-11:

- `gh project --help` and its subcommands, `gh` 2.89.0
- [Using the API to manage Projects](https://docs.github.com/en/issues/planning-and-tracking-with-projects/automating-your-project/using-the-api-to-manage-projects): the `project` scope, `addProjectV2ItemById` returning an existing item, and the fields only the issue can change
- [Using the built-in automations](https://docs.github.com/en/issues/planning-and-tracking-with-projects/automating-your-project/using-the-built-in-automations)
- [REST API for project fields](https://docs.github.com/en/rest/projects/fields) and [items](https://docs.github.com/en/enterprise-cloud@latest/rest/projects/items)
- [Projects GraphQL reference](https://docs.github.com/en/graphql/reference/projects)
