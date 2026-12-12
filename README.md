# kstack

Plugins for coding agents, written once and installed into Claude Code, Codex, Cursor and any client that reads the [Agent Plugins](https://agent-plugins.org/specification) format.

Each plugin keeps its substance in plain-language skills that every tool reads. Tool-specific parts (manifests, hooks, commands, output styles) are thin wrappers around that shared core.

The repo is still named `claude-plugins` and its catalog `ky1ejs-plugins`. The commands below use those names until the rename to kstack.

## Plugins

| Plugin | What it does |
|---|---|
| [`agent-loop`](plugins/agent-loop/README.md) | Runs a long goal as a loop of tracker tasks, authored to PRs, cold-reviewed and merged, with a harness that enforces the hard stops and the merge gate. Install `cold-review` with it. |
| [`spec-workflow`](plugins/spec-workflow/README.md) | Spec-driven development: explore an idea, write a spec, review it with personas, execute it. |
| [`ios-engineer`](plugins/ios-engineer/README.md) | iOS development with SwiftUI guidance and an iOS Simulator MCP server for visual feedback. |
| [`cold-review`](plugins/cold-review/README.md) | A cold adversarial review of a PR by a reviewer that never saw how it was written: inline comments on the exact lines, on github.com or GitHub Enterprise, comments only. Run from a conversation, it then works through every finding: fix, follow-up or dispute, a reply on each thread, and fixed threads resolved. |
| `pr-review-handler` | Works through any reviewer's comments on a PR, with a plan you approve first: assess, fix, reply, resolve. |
| `rebase-main` | Rebases the current branch onto the default branch and resolves conflicts. |
| [`engineering`](plugins/engineering/README.md) | Engineering defaults with their reasons: shipping, repo layout, dependencies, designing for verification, security, iOS and macOS. Installed, it points every session at them; one line in a repo's `AGENTS.md` does the same without it. The loop's authors and the cold reviewer use them too. |
| [`concise`](plugins/concise/README.md) | Rules and a rewrite skill that lead with the answer and drop filler. |

## Layout

```
README.md
AGENTS.md                              agent-neutral guidance for working in this repo
.claude-plugin/marketplace.json        Claude Code catalog
.agents/plugins/marketplace.json       Codex catalog
.cursor-plugin/marketplace.json        Cursor catalog
scripts/validate.sh                    checks every plugin's manifests and catalog entries agree
plugins/
  <plugin>/
    README.md                          what it does, its files, its harness rules
    plugin.json                        Agent Plugins manifest: Codex, Cursor, VS Code / Copilot and other clients
    .claude-plugin/plugin.json         Claude Code manifest
    mcp.json                           MCP servers, if any
    skills/<skill>/SKILL.md            the shared core
    harness/                           optional: enforcement scripts the hooks call
    hooks/hooks.json                   optional: hook wiring for Claude Code and Codex
    .cursor-plugin/plugin.json         optional: only needed to ship Cursor hooks or rules
    com.github.copilot/hooks/hooks.json  optional: hooks for VS Code / Copilot in the Agent Plugins layout
    cursor/                            optional: Cursor-only parts
    claude/                            optional: Claude Code-only parts, such as commands and output styles
    templates/                         optional: files to copy into a target repo
```

A plugin with only skills needs just a README, the two manifests and `skills/`.

- **skills/** follows the [Agent Skills](https://agentskills.io/specification.md) format (`SKILL.md` with `name` and `description`), which Claude Code, Codex, Cursor and Copilot all read. Almost all the text lives here. Some skills also set `allowed-tools`, which the Agent Skills spec marks experimental: tools that don't know it ignore it.
- **The manifests** are a few lines each and point at the same `skills/` and `mcp.json`. The root `plugin.json` is the Agent Plugins manifest (`$schema` plus `name`). Claude Code isn't an Agent Plugins client, so it needs `.claude-plugin/plugin.json`, with `"mcpServers": "./mcp.json"` because its default file is `.mcp.json`. Codex reads the root `plugin.json` directly, so there's no `.codex-plugin/` folder. Cursor reads the root manifest for skills and MCP, but only `.cursor-plugin/plugin.json` can bundle hooks or rules.
- **harness/** scripts read the hook's JSON on stdin, decide with no model involved, and exit 2 with a reason to block. The hook files only wire events to them.
- **Tool folders** (`claude/`, `cursor/`) hold parts only one tool understands. Other tools ignore them.

## Installing

**Claude Code.** Add the catalog, then install a plugin from it:

```
/plugin marketplace add ky1ejs/claude-plugins
```

```
/plugin install <plugin>@ky1ejs-plugins
```

The shell equivalents are `claude plugin marketplace add` and `claude plugin install`.

A Claude Code session loads its plugins when it starts, and plugins synced to your account arrive at that same moment. So the first session after a plugin is published or updated downloads it but runs without it. Start a fresh session before relying on a new or changed plugin.

**Codex.** Add the catalog, then enable the plugin from Codex's plugin list. Codex runs a plugin's hooks only after you review and trust them, and its docs say plugins with hooks are supported only when installed manually in the Codex desktop app.

```
codex plugin marketplace add ky1ejs/claude-plugins
```

**Cursor.** Import the repo as a team marketplace from the dashboard, or clone a plugin folder into `~/.cursor/plugins/local/`.

**VS Code / Copilot and other Agent Plugins clients** read the root `plugin.json` and get the skills and MCP servers. VS Code's docs say it also runs hooks a plugin ships in `com.github.copilot/hooks/hooks.json` (agent hooks are in preview there); only `engineering` ships one, and it is untested.

## Adding a plugin

1. Create `plugins/<plugin>/` with `README.md`, `plugin.json`, `.claude-plugin/plugin.json` and `skills/`.
2. Write every instruction in `skills/`, so any agent can follow it: no tool names, model names or vendor commands. Vendor wording goes only in that vendor's folder or manifest. `AGENTS.md` stays agent-neutral too.
3. Add the plugin to all three catalogs and to the table above, and bump the catalogs' `metadata.version`.
4. Run `scripts/validate.sh`. Name and version must match across a plugin's manifests and catalog entries. Any change to a plugin needs a version bump in all of them; CI checks this.
5. If the plugin has rules that must hold even when the model gets them wrong, follow the harness convention below.

## Harness rules

Some rules can't be left to the model: a prompt can only ask, while a hook, a script or the repo host can refuse. The test is what happens if the model ignores the rule.

The convention here: **a rule that belongs in the harness is still written into the skills as a plain instruction**, because some tools can't enforce it and some setups won't have the hooks installed. Where a tool does enforce it, the instruction is a second layer, not dead text.

Each plugin that has such rules lists them in its own README under "Rules the harness should enforce", one entry per rule:

- what the rule is
- where the skills state it as the fallback
- how Claude Code, Codex, Cursor and the repo host can enforce it today, or that they can't
- what's unverified

[`agent-loop`](plugins/agent-loop/README.md#rules-the-harness-should-enforce) is the worked example.

### What applies to every plugin

- **Where enforcement can live.** Agent hooks (a script before or after a step that can block it), the repo host (branch rules, required checks, protected environments) and agent definitions (a subagent pinned to a model, a tool list or read-only mode).
- **Agent hooks.** Claude Code, Codex and Cursor all have pre-tool hooks that can deny a step, and stop hooks that can make the agent carry on. Claude Code's fire for subagents' tool calls too; that isn't confirmed for Codex or Cursor.
- **No hooks in Agent Plugins v1.** The standard defines only skills and MCP servers. Hooks live in client-specific folders, such as VS Code's `com.github.copilot/`, so a client that reads only the standard parts gets the instructions and none of the enforcement.
- **The repo host is the strongest layer** for anything about merging or deploying: required checks, resolved conversations, no force-pushes to main, and required reviewers on deploy environments. These hold whichever agent is running, with or without hooks installed.
- **Fail closed.** Cursor lets a step through when a hook crashes, unless the hook sets `failClosed: true`. Codex calls its hooks "a guardrail, not a complete enforcement boundary", so back them with its rules files and sandbox where a rule matters.

## Open questions

- **One hooks file for Claude Code and Codex.** Both read a plugin's `hooks/hooks.json`, use the same event names and JSON decisions, and Codex passes `CLAUDE_PLUGIN_ROOT` to hooks. One shared file may serve both. If their tool matchers differ, Claude Code's manifest can point at a separate file. Test before relying on it.
- **Root and `.cursor-plugin` manifests together.** Not checked whether Cursor picks the right one when a plugin has both.
- **Codex install step** after adding the catalog: exact command not checked.
- **Cursor catalog format.** `.cursor-plugin/marketplace.json` follows the fields in Cursor's docs, but whether a plugin with no `.cursor-plugin/plugin.json` of its own installs from it isn't checked. Only `agent-loop` has one.
- **Codex catalog fields.** Codex's `.agents/plugins/marketplace.json` has its own fields (`policy`, `category`). Codex also reads `.claude-plugin/marketplace.json`, which may make the Codex file unnecessary.
- **Cursor's docs** at `cursor.com/docs` now redirect to Grok Build's docs at `docs.grok.com`, which still describe `.cursor/` paths. The Cursor facts here come from those pages.

## Sources

Read on 2026-12-09.

- Claude Code: [plugin manifest](https://code.claude.com/docs/en/plugins/manifest-reference), [marketplaces](https://code.claude.com/docs/en/plugins/create-marketplace), [hooks](https://code.claude.com/docs/en/hooks)
- Codex: [plugins](https://developers.openai.com/plugins/build/plugins), [hooks](https://learn.chatgpt.com/docs/hooks)
- Cursor: [plugins](https://docs.grok.com/build/agents-window/plugins), [hooks](https://docs.grok.com/build/agents-window/hooks)
- Standards: [Agent Plugins specification](https://agent-plugins.org/specification), [compatible clients](https://agent-plugins.org/compatible-clients), [Agent Skills](https://agentskills.io/specification.md)
