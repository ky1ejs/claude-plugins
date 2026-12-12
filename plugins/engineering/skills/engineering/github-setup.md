# Setting up a GitHub repository

The steps that apply `github.md` to a repo, in order. Each needs an admin of the repo, signed in to `gh`. Run the commands from `plugins/engineering` in a checkout of this plugin, with `OWNER/REPO` replaced, and `DEFAULT_BRANCH` replaced with the repo's default branch. They change the repo's settings, so a person runs them, or says yes to each first.

Start with the audit. It changes nothing, and `--plan` prints the commands for what is missing, which are the ones below:

```
checks/check-github-repo.sh --repo OWNER/REPO --plan
```

## 1. Repository settings

```
gh api -X PATCH repos/OWNER/REPO -F delete_branch_on_merge=true -F allow_auto_merge=true
```

```
gh api -X PUT repos/OWNER/REPO/vulnerability-alerts
```

```
gh api -X PUT repos/OWNER/REPO/automated-security-fixes
```

On a public repo, or a private one with GitHub Secret Protection:

```
gh api -X PATCH repos/OWNER/REPO -f 'security_and_analysis[secret_scanning][status]=enabled' -f 'security_and_analysis[secret_scanning_push_protection][status]=enabled'
```

On a public repo:

```
gh api -X PUT repos/OWNER/REPO/private-vulnerability-reporting
```

On a repo that publishes releases, once its release job uploads files to a draft before publishing:

```
gh api -X PUT repos/OWNER/REPO/immutable-releases
```

Then check who can push, and lower anyone who isn't an admin to triage in Settings > Collaborators and teams:

```
gh api --paginate 'repos/OWNER/REPO/collaborators?affiliation=all&per_page=100' --jq '.[] | select(.permissions.push and (.permissions.admin | not)) | .login'
```

## 2. GitHub Actions settings

Read-only token by default, and Actions can't approve pull requests:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
```

On a public repo, every outside contributor's fork waits for approval:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors
```

On a private repo, fork pull requests don't run workflows:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions/fork-pr-workflows-private-repos -F run_workflows_from_fork_pull_requests=false
```

Require SHA pins only after every workflow on the default branch is pinned (step 5), or the next run fails. This keeps `allowed_actions` at `all`; use the repo's current value if it differs:

```
gh api -X PUT repos/OWNER/REPO/actions/permissions -F enabled=true -f allowed_actions=all -F sha_pinning_required=true
```

## 3. The approver app

Skip this step on a repo where only the people reviewing pull requests ever open them; the review gate works without the app, and every pull request then needs a person's approval.

1. Create a GitHub App, or reuse one only on repos that follow every rule in `github.md`. Give it read and write access to Contents and Pull requests and nothing else. Turn its webhook off. Generate a private key.
2. Install it on the repo.
3. Create the environment and limit it to the default branch before it holds anything:

```
gh api -X PUT repos/OWNER/REPO/environments/approver-app -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'
```

```
gh api -X POST repos/OWNER/REPO/environments/approver-app/deployment-branch-policies -f name=DEFAULT_BRANCH -f type=branch
```

4. Store the app's client ID as a variable and its key as the environment's secret:

```
gh variable set APPROVER_APP_CLIENT_ID --repo OWNER/REPO --body CLIENT_ID
```

```
gh secret set APPROVER_APP_PRIVATE_KEY --repo OWNER/REPO --env approver-app < PATH_TO_KEY.pem
```

Do the same, environment first, for every other environment that will hold a secret, such as one for signing or deploys.

## 4. Workflows and files

Copy into the repo:

| From `templates/github/` | To |
|---|---|
| `workflows/pr-events.yml` | `.github/workflows/pr-events.yml` |
| `workflows/review-gate.yml` | `.github/workflows/review-gate.yml` |
| `scripts/review-gate.cjs`, `scripts/review-gate.test.cjs` | `.github/scripts/` |
| `release.yml` | `.github/release.yml`, if the repo publishes releases |
| `dependabot.yml` | `.github/dependabot.yml`, with an entry per package manager |

In `pr-events.yml`, replace `main` with `DEFAULT_BRANCH`. Replace each `<commit sha>` with the full SHA of the release named in the comment beside it, run the gate's tests in CI (`node --test .github/scripts/review-gate.test.cjs`), and give every workflow top-level `permissions:`. Merge this as a pull request before step 6, since the ruleset requires the `review-gate` status these workflows set.

## 5. Pin actions

```
bash checks/check-actions-pinned.sh PATH_TO_REPO
```

When it passes, turn on the SHA-pin setting from step 2.

## 6. Rulesets

The default branch's ruleset, with a `--check` for every CI job that must pass, named as the pull request's checks list shows it:

```
checks/check-github-repo.sh --print-ruleset --check build --check test | gh api -X POST repos/OWNER/REPO/rulesets --input -
```

If the branch already has a ruleset, change that one instead, so two don't overlap. `--update-ruleset` merges the template's rules into it and keeps its branches, its other rules and the checks it already requires; it also limits its bypass list to admins through a pull request. Read what it prints before you pipe it. Find its ID:

```
gh api repos/OWNER/REPO/rulesets --jq '.[] | select(.target == "branch") | "\(.id) \(.name)"'
```

```
checks/check-github-repo.sh --repo OWNER/REPO --update-ruleset RULESET_ID | gh api -X PUT repos/OWNER/REPO/rulesets/RULESET_ID --input -
```

The tag ruleset:

```
gh api -X POST repos/OWNER/REPO/rulesets --input templates/github/ruleset-tags.json
```

If the branch also has classic branch protection, remove it once the ruleset is active:

```
gh api -X DELETE repos/OWNER/REPO/branches/DEFAULT_BRANCH/protection
```

## 7. Check

```
checks/check-github-repo.sh --repo OWNER/REPO --check build --check test
```

It exits 0 when every rule holds. A rule that still shows as unknown is one only an admin can read: run it signed in as one. Then open a small pull request as an admin and confirm the gate passes and the approver app approves it.
