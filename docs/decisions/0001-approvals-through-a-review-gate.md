# 0001: Approvals go through a review gate and an approver app

Date: 2026-12-12

## Context

The engineering rules (`plugins/engineering/skills/engineering/github.md`) say how a GitHub repo gets pull requests approved. Repos following these rules had three ways of doing it: a workflow approving with GitHub Actions' own token when an admin opened the pull request, a GitHub App approving with a key stored as a repository secret, and a review gate that sets a commit status plus an app whose key sits in an environment limited to the default branch.

## Choice

The review gate (`templates/github/`): `pr-events.yml` starts `review-gate.yml` through `workflow_run`, the gate passes when admins made every push or an admin approved the latest commit, and only then does an approver app, with contents and pull requests access only, approve.

## Reason

- An approval from GitHub Actions' own token can be given by any workflow once "Allow GitHub Actions to create and approve pull requests" is on, including one changed on a pull request's branch.
- An app key stored as a repository secret is readable by a workflow on any branch.
- The gate reads pushes and reviews from GitHub itself and counts only admins, so neither the app's key nor a fork can pass it. The key lives in an environment limited to the default branch.
- `workflow_run` runs the default branch's copy of the gate. `pull_request_target` would too, but has no review event, and GitHub has blocked it by default on public repos since 2 December 2026.

## What would reopen it

GitHub offering a ruleset rule that requires approval by a role with a bypass for pull requests pushed only by that role, which would make the gate unnecessary.
