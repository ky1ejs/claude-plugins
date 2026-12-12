# engineering

Engineering defaults for starting or extending a project, each with the reason behind it: shipping, the repository, dependencies, designing so an agent can verify its own work, security, GitHub repository setup, and iOS and macOS setup.

The rules are plain text in one skill. They reach a session in three ways, and none of them needs hooks or the agent loop's harness:

1. **One line in the repo's `AGENTS.md`**, which every supported agent can load at the start of every session; the table below says where that needs a setting or an extra step. It names when to read the rules and where they are. This is the only way that reaches every session.
2. **The skill itself**, where the plugin is installed. Every supported agent lists installed skills by name and description and loads one when the task matches, but that choice is the model's, so on its own it can miss.
3. **The agent loop and the cold reviewer.** The loop's authors read the areas their task touches, and the cold reviewer checks each pull request against them, so a broken rule becomes a review finding, not just advice.

## Files

```
engineering/
  plugin.json                       Agent Plugins manifest
  .claude-plugin/plugin.json        Claude Code manifest
  skills/engineering/
    SKILL.md                        the index: which area to read, how to apply and review the rules
    any-tech.md                     shipping, repository, dependencies, design for verification, security
    github.md                       GitHub: settings, rulesets, review gate and approver app, Actions, environments, Dependabot
    github-setup.md                 the commands that apply github.md to a repo, in order
    apple.md                        iOS and macOS: project, signing, release, platform services
  checks/                           optional scripts a repo copies in or a person runs (below)
    verify-release-artifacts.sh     every expected artifact exists; Apple ones signed, stapled, accepted
    check-apple-project.sh          no committed .xcodeproj, explicit deployment target, Xcode version pinned in CI
    check-actions-pinned.sh         every GitHub Actions reference pinned to a commit SHA
    check-github-repo.sh            a GitHub repo's settings against github.md; read-only, prints fixes with --plan
  templates/engineering-checks.yml  GitHub Actions workflow that runs the repo checks
  templates/github/                 rulesets, Dependabot config, release notes config, review gate workflows and script
  tests/run.sh                      tests for the checks, with stub Apple tools and a stub gh
```

To add an area, such as a web or backend stack, add a file beside `any-tech.md` and a row to the table in `SKILL.md`. An agent then loads only the areas its task touches.

## Reaching every session

Add this line to the repo's `AGENTS.md`, under a heading such as "Rules" or at the end. It is the only text it needs; the rules stay in this plugin, so a change here reaches every repo without copying.

```
- Engineering rules: before you start a project, write or change code, add or upgrade a dependency, change CI or the repo's settings, the build or a release, add or change a token or secret, add a platform service, or review a pull request, read the `engineering` skill's index and the areas your task touches. If that skill isn't installed, read https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/skills/engineering/SKILL.md and the area files beside it.
```

The line names the triggers, so it works even where the agent wouldn't have chosen the skill itself. The address is the fallback for a session without the plugin, such as a cloud session or a tool that doesn't install plugins. It follows `main`, so a repo always gets the current rules; it needs the session to have web access.

### Which agents it reaches

Checked against each vendor's docs on 2026-12-11.

| Agent | Reads the `AGENTS.md` line every session | Gets the skill | Watch for |
|---|---|---|---|
| Claude Code | Yes, from v2.1.277, when the repo has no `CLAUDE.md`, `.claude/CLAUDE.md` or `CLAUDE.local.md`. | Plugin install. For cloud sessions, enable it in the repo's `.claude/settings.json` (below). | A repo with a `CLAUDE.md` hides `AGENTS.md`. Add `@AGENTS.md` on its own line in the `CLAUDE.md`, which imports it. Subagents that start without project instructions don't get the line. |
| Codex | Yes: every `AGENTS.md` from the repo root down to the working folder. | Plugin install. | All `AGENTS.md` files together are capped at 32 KiB by default; past that, later files are dropped. |
| Cursor | Yes: the root `AGENTS.md`, and nested ones for files in their folder. | Plugin install (team marketplace or local plugin folder). | Cursor plugins can also ship always-on rules, but the `AGENTS.md` line already does that job, so this plugin ships none. |
| VS Code / Copilot | Yes in VS Code chat when `chat.useAgentsMdFile` is on; the Copilot coding agent reads `AGENTS.md` too. | Plugin install from the catalog, as the root README shows. | Nested `AGENTS.md` files are experimental and off by default in VS Code, so keep the line in the root file. |

It doesn't reach:

- an agent that reads neither `AGENTS.md` nor installed skills
- a session that has neither the plugin nor web access: it sees the line but can't open the rules
- a repo that hasn't added the line, unless the agent happens to pick the skill from its description
- Claude Code in a repo with a `CLAUDE.md` that doesn't import `@AGENTS.md`
- VS Code chat with `chat.useAgentsMdFile` off
- a subagent started without the project's instructions, unless whoever starts it passes the line on

### Installing the skill for every session in a repo

A cloud or shared session only has plugins its repo or account configures. For Claude Code, commit this to the repo's `.claude/settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "ky1ejs-plugins": {
      "source": { "source": "github", "repo": "ky1ejs/kstack" }
    }
  },
  "enabledPlugins": { "engineering@ky1ejs-plugins": true }
}
```

Other agents install it from the catalog as the root [README](../../README.md#installing) shows.

## Optional CI checks

The rules work without these. A repo that wants the rules a script can see enforced on every pull request opts in:

1. Copy the scripts it wants from `checks/` into the repo's `scripts/engineering/`.
2. Copy `templates/engineering-checks.yml` to `.github/workflows/engineering-checks.yml`, delete the jobs it doesn't want, and pin each action to a commit SHA as its comments say.
3. Add `bash scripts/engineering/verify-release-artifacts.sh` with every shipped artifact to the release job, after the build and before upload.

The repo keeps its own copy, so the checks change only when someone copies them again, the same as any pinned dependency. Nothing here needs the agent loop or its harness. The scripts need bash, git, grep and awk, and artifact verification also needs unzip. Apple artifacts need a macOS runner; elsewhere the check fails rather than skips. A `.zip` with no app inside is a plain artifact and passes on any runner.

| Rule | Check |
|---|---|
| A release is complete only when every expected artifact exists and passes verification | `verify-release-artifacts.sh` in the release job |
| Verify the shipped artifact in the release job (Apple) | `verify-release-artifacts.sh`: `codesign`, `stapler`, `spctl` for `.app`, `.dmg`, `.pkg` and apps in a `.zip` |
| Generate the Xcode project; don't commit `.xcodeproj` | `check-apple-project.sh` |
| Set the deployment target explicitly | `check-apple-project.sh`: `deploymentTarget(s)` or an `*_DEPLOYMENT_TARGET` setting in the spec, a YAML file it includes, or a Tuist helper |
| Pin the Xcode version in CI | `check-apple-project.sh`: every job on a macOS runner, including a matrix that lists one, selects a versioned Xcode (not bare `Xcode.app` or `latest-stable`) |
| Pin each dependency to an exact version or revision | `check-actions-pinned.sh` for GitHub Actions (commit SHA) and `docker://` images (`@sha256:` digest); package managers' own lockfile checks for the rest |

These scripts don't cover the other rules yet, though some could be scripted later, such as strict concurrency and pinning the project generator and toolchain versions. Until then the cold reviewer checks them on every pull request. Two Security rules sit in the repo host's settings rather than in CI: restricting the signing environment to the default branch, and withholding pull request credentials from forks. On GitHub, `check-github-repo.sh` checks both.

## Checking a GitHub repo's settings

`checks/check-github-repo.sh` reads a repo's settings, rulesets, environments, Dependabot config and workflows, and prints each rule in `github.md` as `ok`, `missing` or `unknown`. It only reads. With `--plan` it prints the `gh` command that would fix each missing rule, for a person to read and run; `skills/engineering/github-setup.md` walks through them in order. Most settings can be read only by an admin, so run it signed in as one; it doesn't belong in CI, whose token can't read them. It needs `gh` and `jq`.

```
checks/check-github-repo.sh --repo OWNER/REPO --check build --plan
```

Each `--check` names a CI job the default branch must require besides `review-gate`.
