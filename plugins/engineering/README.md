# engineering

Engineering defaults for starting or extending a project, each with the reason behind it: shipping, the repository, dependencies, designing so an agent can verify its own work, security, and iOS and macOS setup.

The rules are plain text in one skill. They reach a session in four ways, and none of them needs the agent loop's harness:

1. **The plugin's session-start pointer**, where the plugin is installed. A hook, or a Cursor rule, adds a short pointer to every session: when to read the rules and where the skill's index is. It doesn't add the rules themselves, so it costs about 500 characters a session, depending on the install path. The table below says which agents run it and how each was checked.
2. **One line in the repo's `AGENTS.md`**, for sessions without the plugin, such as a cloud session or a tool that doesn't install plugins. It names the same triggers and falls back to the rules on GitHub.
3. **The skill itself.** Every supported agent lists installed skills by name and description and loads one when the task matches. The description names writing or changing code among its triggers, but the choice is the model's, so on its own it can miss.
4. **The agent loop and the cold reviewer.** The loop's authors read the areas their task touches, and the cold reviewer checks each pull request against them, so a broken rule becomes a review finding, not just advice.

## Files

```
engineering/
  plugin.json                       Agent Plugins manifest (Codex reads it; VS Code can)
  .claude-plugin/plugin.json        Claude Code manifest
  .cursor-plugin/plugin.json        Cursor manifest: the skill and the always-apply rule
  hooks/session-context.sh          prints the session-start pointer, in each agent's format
  hooks/hooks.json                  SessionStart and SubagentStart hooks (Claude Code, Codex)
  com.github.copilot/hooks/hooks.json  sessionStart hook (VS Code / Copilot, Agent Plugins format)
  cursor/rules/engineering.mdc      the same pointer as an always-apply Cursor rule
  cursor/hooks.json                 empty, so Cursor runs none of the other agents' hooks
  skills/engineering/
    SKILL.md                        the index: which area to read, how to apply and review the rules
    any-tech.md                     shipping, repository, dependencies, design for verification, security
    apple.md                        iOS and macOS: project, signing, release, platform services
  checks/                           optional CI scripts a repo copies in (below)
    verify-release-artifacts.sh     every expected artifact exists; Apple ones signed, stapled, accepted
    check-apple-project.sh          no committed .xcodeproj, explicit deployment target, Xcode version pinned in CI
    check-actions-pinned.sh         every GitHub Actions reference pinned to a commit SHA
  templates/engineering-checks.yml  GitHub Actions workflow that runs the repo checks
  tests/run.sh                      tests for the checks, with stub Apple tools, and for the pointer
```

To add an area, such as a web or backend stack, add a file beside `any-tech.md` and a row to the table in `SKILL.md`. An agent then loads only the areas its task touches.

## Reaching every session

### The plugin's pointer

Installed and enabled, the plugin adds this to the start of every session, with the path filled in:

> Engineering rules are installed. Before you start a project, write or change code, add or upgrade a dependency, change CI, the build or a release, add or change a token or secret, add a platform service, or review a pull request, read the `engineering` skill's index at `<plugin>/skills/engineering/SKILL.md` and the area files beside it that your task touches. Where the repo's own agent guidance or decision records differ, the repo wins.

`hooks/session-context.sh` prints it in each agent's hook format; `cursor/rules/engineering.mdc` holds the same text, and the tests keep the two the same. Change both together.

Checked on 2026-12-12. "Live" means run in that agent; "docs" means read from the vendor's current docs and not run.

| Agent | What the plugin ships | Checked | Watch for |
|---|---|---|---|
| Claude Code | `hooks/hooks.json`: a `SessionStart` hook (new session, resume, `/clear`, compaction) and a `SubagentStart` hook, so subagents get the pointer too. | Live on v2.1.346 with `claude --plugin-dir plugins/engineering --init-only`: the hook loads, runs, and its 467-character context is accepted. Not seen from inside a signed-in session; subagents from docs. | Docs: a plugin that finishes loading after the session starts can miss the first prompt. |
| Codex | The same `hooks/hooks.json`, which Codex reads by default. Codex sets `CLAUDE_PLUGIN_ROOT` for compatibility, and adds `SessionStart` and `SubagentStart` context as developer context. | Docs. | Codex's plugin docs say plugin hooks are supported only when the plugin is installed manually in the desktop app, as the root README's Installing section says; its hooks docs also describe trusting a plugin's hooks from the CLI. Untested which holds, so elsewhere use the `AGENTS.md` line. Codex skips a plugin's hooks until you trust them (`/hooks` in the CLI, **Settings > Hooks** in the desktop app), and again after any change to the hook or the script. |
| Cursor | `cursor/rules/engineering.mdc` with `alwaysApply: true`, named in `.cursor-plugin/plugin.json`. The manifest points Cursor at `cursor/hooks.json`, which is empty, so Cursor doesn't also run `hooks/hooks.json`. | Docs and Cursor's forum. | Cursor 3.6 dropped always-apply rules from plugins; staff reported a fix on 2026-06-15. Cursor's own `sessionStart` context is reported not to reach the Agents Window, which is why the plugin uses a rule there. |
| VS Code / Copilot | `com.github.copilot/hooks/hooks.json`: a `sessionStart` hook that returns `additionalContext`, the Agent Plugins layout. A plugin VS Code reads as Claude Code format runs `hooks/hooks.json` instead. | Docs. | Agent hooks are in preview in VS Code. If an agent reads both hook files, the session gets the pointer twice, about 470 characters each. The Copilot CLI reads `hooks/hooks.json`, which here is in Claude Code's format; untested there. |

### One line in `AGENTS.md`

For sessions without the plugin, add this line to the repo's `AGENTS.md`, under a heading such as "Rules" or at the end. It is the only text it needs; the rules stay in this plugin, so a change here reaches every repo without copying.

```
- Engineering rules: before you start a project, write or change code, add or upgrade a dependency, change CI, the build or a release, add or change a token or secret, add a platform service, or review a pull request, read the `engineering` skill's index and the areas your task touches. If that skill isn't installed, read https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/skills/engineering/SKILL.md and the area files beside it.
```

The address follows `main`, so a repo always gets the current rules; it needs the session to have web access. A session that has both the plugin and the line gets the pointer twice, which is harmless.

Where each agent reads the line, checked against each vendor's docs on 2026-12-11:

| Agent | Reads the `AGENTS.md` line every session | Watch for |
|---|---|---|
| Claude Code | Yes, from v2.1.277, when the repo has no `CLAUDE.md`, `.claude/CLAUDE.md` or `CLAUDE.local.md`. | A repo with a `CLAUDE.md` hides `AGENTS.md`. Add `@AGENTS.md` on its own line in the `CLAUDE.md`, which imports it. Subagents that start without project instructions don't get the line. |
| Codex | Yes: every `AGENTS.md` from the repo root down to the working folder. | All `AGENTS.md` files together are capped at 32 KiB by default; past that, later files are dropped. |
| Cursor | Yes: the root `AGENTS.md`, and nested ones for files in their folder. | |
| VS Code / Copilot | Yes in VS Code chat when `chat.useAgentsMdFile` is on; the Copilot coding agent reads `AGENTS.md` too. | Nested `AGENTS.md` files are experimental and off by default in VS Code, so keep the line in the root file. |

### What doesn't reach a session

- an agent that runs neither the plugin's hooks or rule nor reads `AGENTS.md`
- Codex wherever it doesn't run the plugin's hooks: per its plugin docs, any install but a manual one in the desktop app, and any hooks you haven't trusted since they last changed. Add the `AGENTS.md` line for those sessions
- a session without the plugin whose repo hasn't added the line, unless the agent picks the skill from its description
- a session without the plugin or web access: it sees the line but can't open the rules
- Claude Code without the plugin, in a repo with a `CLAUDE.md` that doesn't import `@AGENTS.md`
- VS Code chat without the plugin and with `chat.useAgentsMdFile` off
- a subagent in an agent with no subagent-start hook, unless whoever starts it passes the pointer on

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

Other agents install it from the catalog as the root [README](../../README.md#installing) shows. Codex then asks you to trust its hooks.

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

These scripts don't cover the other rules yet, though some could be scripted later, such as strict concurrency and pinning the project generator and toolchain versions. Until then the cold reviewer checks them on every pull request. Two Security rules sit in the repo host's settings rather than in CI: restricting the signing environment to the default branch, and withholding pull request credentials from forks. Set them there.
