# GitHub

Rules for a repository on GitHub: its settings, the rules on its default branch and tags, how pull requests get approved, GitHub Actions, and Dependabot. Read `any-tech.md` too. `github-setup.md` beside this file has the commands that apply these rules to a repo, in order.

The plugin's `checks/check-github-repo.sh` reads a repo's settings and prints each rule below as ok, missing or unknown. It changes nothing. With `--plan` it also prints the command that would fix each missing rule.

## Repository settings

- **Delete branches when their pull request merges, and allow auto-merge.** Stale branches pile up and hide the live ones. Auto-merge lets a pull request merge itself once its review and checks pass, so nobody waits on CI to press the button.
- **Turn on Dependabot alerts and security updates, secret scanning and push protection.** Alerts and security updates bring a fix for a known hole without waiting for the weekly schedule. Push protection stops a token before it reaches the repo's history, where removing it means rotating it. On a private repo, secret scanning needs GitHub Secret Protection, a paid product; go without it there unless the repo holds credentials worth paying to guard.
- **On a public repo, turn on private vulnerability reporting.** Otherwise a reporter's only way in is a public issue that describes the hole.
- **On a repo that publishes releases, make releases immutable.** A published release's tag and files can't then be changed, so what a user downloaded once is what the next user gets. Upload a release's files while it is a draft, then publish it: once published, nothing can be added.
- **Only admins can push.** The review gate (below) trusts pushes made by admins, and a workflow on any branch someone can push to can ask for write access and set the gate's status. Give everyone else triage or read.

## The default branch

One ruleset on the default branch, from `templates/github/ruleset-default-branch.json`:

- **Changes arrive by pull request with one approval, given after the most recent push.** A push dismisses earlier approvals. An approval given before the last push approves code nobody reviewed.
- **Review threads must be resolved before a merge.** Review comments, a cold reviewer's included, are actioned or answered, never left open.
- **No force-pushes, no deletion.**
- **Required checks: every CI job that must pass, and `review-gate` from the GitHub Actions app.** Auto-merge waits only for required checks, so a job that isn't required lets an approved pull request merge before it finishes. Requiring `review-gate` from the GitHub Actions app (integration 15368) stops anyone setting it from outside Actions.
- **Admins bypass only through a pull request.** They can merge a pull request that fails a rule, in an emergency, but nobody pushes straight to the default branch. A direct push skips CI and review, and an agent working with an admin's token would get the same bypass.
- **Don't require branches to be up to date before merging.** With approval after the last push required, every update from the default branch would need a new approval. CI on the merged result catches the rare clash.
- **Use a ruleset, not classic branch protection.** Rulesets can require a check from a given app, set bypass by role, and be read by anyone with read access, which lets agents check them.

## Approvals: the review gate and the approver app

Pull requests opened and pushed only by admins merge without waiting for a second person; every other pull request needs an admin's approval. Two workflows and one GitHub App do this. The templates are in `templates/github/`.

- **`pr-events.yml` runs on every pull request and review and does nothing.** Its completion starts `review-gate.yml` through `workflow_run`, which runs the copy on the default branch with its secrets, never the pull request's copy. `pull_request_target` would too, but it has no event for a review.
- **`review-gate.yml` sets the `review-gate` commit status.** It passes when an admin opened the pull request from a branch of this repo and admins made every push to that branch, read from the repo's activity log; or when an admin's latest review approves the latest commit. Anyone else's pull request, a fork's, and a branch older than the log reaches need the admin's approval. A new push sets it back to pending.
- **When admins made every push, an approver GitHub App approves the pull request,** so it can auto-merge once its checks pass. The approval counts toward the one required approval because the app isn't the pusher.
- **The approver app has read and write access to contents and pull requests, and nothing else.** Without contents write, its approval doesn't count toward the required review. Without access to commit statuses and workflows, its key can't pass the gate or change it: anyone holding the key could approve a fork's pull request, but the gate still waits for an admin.
- **The app's key is a secret in an environment limited to the default branch** (`approver-app` in the template), and its client ID is a repository variable (`APPROVER_APP_CLIENT_ID`). No workflow on another branch can then read the key.
- **Install a shared approver app only on repos that follow every rule in this file.** The key reaches every repo the app is installed on, so one weak repo's leak reaches the others.
- **Don't approve with GitHub Actions' own token, and keep "Allow GitHub Actions to create and approve pull requests" off.** With it on, any workflow can approve any pull request.
- **If a fork's pull request deletes or breaks `pr-events.yml`, the gate never runs for it and it can't merge.** That is the safe failure.

The tests for the gate's logic are `scripts/review-gate.test.cjs` (`node --test`). Copy them with the script.

## Tags and releases

- **A tag ruleset on all tags blocks creating, updating and deleting them, with a bypass only for admins and the GitHub Actions app** (`templates/github/ruleset-tags.json`). A moved tag changes what every user of that version installs. Cover all tags, not just `v*`: some package managers read a tag with or without the `v` as a version.
- **The release workflow creates tags with GitHub Actions' own token, in a job that runs on the default branch.** Nobody tags by hand.
- **Release notes come from pull request titles and labels** (`templates/github/release.yml`). Label a breaking change `breaking-change` and a feature `enhancement`; `ignore-for-release` leaves a pull request out. A release pull request opened by the approver app can let the labels pick the version bump; its approval by an admin is the decision to release.
- **Release jobs use `concurrency` with `cancel-in-progress: false`,** so two merges close together queue rather than race for the same version.

## GitHub Actions

- **Workflows get a read-only token by default, and every workflow sets top-level `permissions:`** (`{}` or `contents: read`), granting more per job. A job that runs a pull request's code then can't push, tag or set the gate's status, even through GitHub Actions' bypass.
- **Pin every action to a commit SHA, and turn on "Require actions to be pinned to a full-length commit SHA".** A tag can be moved to other code. The plugin's `checks/check-actions-pinned.sh` finds unpinned references in CI; the setting makes GitHub refuse to run them. Run the script before turning the setting on.
- **Don't use `pull_request_target`.** It runs with the default branch's secrets on a pull request's event, and checking out the pull request's code in it hands that code the secrets. GitHub has blocked it by default on public repos since 2 December 2026, so it would also need a repo policy to allow it. Use `pull_request` plus `workflow_run`, as the review gate does.
- **Workflows from outside contributors' forks wait for approval: every outside contributor on a public repo; on a private repo, fork pull requests get no write token and no secrets.** A first-time contributor's workflow can otherwise spend the repo's minutes or probe its CI.

## Environments and secrets

- **Every environment that holds a secret is limited to the default branch.** A workflow on another branch can be changed by whoever pushes it, so it could read the secret.
- **Create the environment and limit it before adding a secret or naming it in a workflow.** GitHub creates a missing environment the first time a workflow names it, open to every branch.
- **Dependabot's runs see only Dependabot secrets.** A workflow that Dependabot's push or pull request starts gets a read-only token and none of the repo's Actions secrets. Add a secret to Dependabot's secrets only when a check on its pull requests can't run without it, such as a private registry token.

## Dependencies

- **Dependabot proposes updates weekly** (`templates/github/dependabot.yml`), one entry per package manager plus one for GitHub Actions, which keeps the pinned SHAs moving.
- **Group minor and patch updates into one pull request, and security updates into their own.** One review a week per package manager, and a security fix isn't held up by the rest. Majors arrive one pull request each.
- **Wait seven days before proposing a new release** (`cooldown`). A release that is pulled or found to be compromised in its first days never reaches a pull request. Security updates skip the wait.
- **When a major can't be taken yet, ignore it with the reason in a comment beside the entry,** so the next reader knows what would lift it.
- **Dependabot's pull requests are reviewed, not auto-merged.** Read the release notes and adopt what the new version makes possible, not only the version: a bump that only moves the number leaves the new feature, and the reason to upgrade, unused. A pull request that adopts one says so in its description. Dependabot isn't an admin, so the review gate waits for an admin's approval anyway.
