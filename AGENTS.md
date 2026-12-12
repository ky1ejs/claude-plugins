# Working in this repo

This repo holds plugins for coding agents. Each plugin works in several agents, so keep the shared parts agent-neutral.

## Where things go

- Instructions go in `plugins/<plugin>/skills/<skill>/`: `SKILL.md` with `name` and `description`, plus any files it reads beside it. Write them for any agent: no product names, model names or vendor-only commands.
- Parts only one agent understands go in that agent's folder (`claude/`, `cursor/`) or manifest (`.claude-plugin/`, `.cursor-plugin/`). Vendor wording is fine there.
- Rules that must hold even when the model gets them wrong go in a plugin's `harness/` scripts, and are also stated in its skills as a plain instruction. See "Harness rules" in `README.md`.
- Settled choices are decision records in `docs/decisions/`. Read its `README.md` and open the records that touch your task.

## Changing a plugin

1. Bump the plugin's version in `plugin.json`, every other manifest it has, and its entry in each catalog: `.claude-plugin/marketplace.json`, `.agents/plugins/marketplace.json`, `.cursor-plugin/marketplace.json`.
2. If a catalog's own fields change, bump its `metadata.version` too.
3. Run `scripts/validate.sh`.
4. If you changed a plugin's `harness/`, run its tests and `shellcheck -x` on the scripts. Keep scripts working on bash 3.2: no `mapfile`, no associative arrays, and guard empty arrays under `set -u`.
5. In `concise`, `skills/concise/rules.md` and the body of `claude/output-styles/concise.md` are the same text. Change both together.

CI runs the version check, `scripts/validate.sh`, shellcheck, the harness, cold-review and engineering tests, and the action pin check on every pull request.

## Reviewing a harness change

`plugins/agent-loop/harness/hard-stops.sh` is a best-effort text matcher, not a sandbox. The repo host's rules on main are the guard. A command that gets past the hook is non-blocking unless it would reach main or a credential with the host's rules in place, or it breaks a case the tests on the PR's own branch cover. Record the rest as follow-ups.
