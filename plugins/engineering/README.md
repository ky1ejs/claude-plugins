# engineering

Engineering defaults for starting or extending a project, each with the reason behind it: shipping, the repository, dependencies, designing so an agent can verify its own work, security, and iOS and macOS setup.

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
    apple.md                        iOS and macOS: project, signing, release, platform services
```

To add an area, such as a web or backend stack, add a file beside `any-tech.md` and a row to the table in `SKILL.md`. An agent then loads only the areas its task touches.

## Reaching every session

Add this line to the repo's `AGENTS.md`, under a heading such as "Rules" or at the end. It is the only text it needs; the rules stay in this plugin, so a change here reaches every repo without copying.

```
- Engineering rules: before you start a project, write or change code, add or upgrade a dependency, change CI, the build or a release, add or change a token or secret, add a platform service, or review a pull request, read the `engineering` skill's index and the areas your task touches. If that skill isn't installed, read https://raw.githubusercontent.com/ky1ejs/kstack/main/plugins/engineering/skills/engineering/SKILL.md and the area files beside it.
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

## Rules the harness should enforce

None. These are defaults a model judges with their reasons. Some can also be checked mechanically by a repo that wants it, such as the release job's artifact verification or a pinned toolchain version, and the rules themselves say so. The cold reviewer is the check every pull request gets.
