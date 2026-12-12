---
name: engineering
description: Engineering defaults, each with its reason, for starting or extending a software project. Covers shipping (update channel, release verification, release notes, crash reporting), the repository (pinned toolchain, one script each for setup, build and test, README screenshots, Git LFS, decision records in docs/decisions/), when to add a dependency and how, designing so an agent can verify the work (fake-data mode, services behind interfaces, logic out of views), least-privilege tokens and secrets, GitHub repo setup (settings, rulesets, a review gate, Actions permissions, Dependabot), and iOS and macOS project setup (generated Xcode project, signing, notarization, entitlements, strict concurrency). Use when starting a project or repo, changing a repo's settings, adding or upgrading a dependency, setting up or changing CI, the build or a release, adding a platform service such as the keychain or notifications, writing a repo's agent guidance, or reviewing a pull request against these rules.
---

# Engineering rules

Defaults for agents and people starting or extending a project. Each rule carries its reason, so you can tell when it doesn't apply.

Read only the area your task touches. Each file beside this one is one area:

| File | Read it when the task touches |
|---|---|
| `any-tech.md` | any project: shipping and releases, the repo's layout and scripts, CI, dependencies, testability, tokens and secrets |
| `github.md` | a repository on GitHub: its settings, rulesets, how pull requests get approved, Actions permissions, environments and secrets, Dependabot. `github-setup.md` has the commands that apply it |
| `apple.md` | an iOS or macOS app: the Xcode project, signing, notarization, distribution, entitlements, platform services. Read `any-tech.md` too |

## How to apply them

- **Follow the rule unless its reason doesn't hold here.** When you depart from one, say so in the pull request: which rule, and why its reason doesn't apply. If the choice will last, record it as a decision record in `docs/decisions/` (see `any-tech.md`, Repository), so the next agent doesn't undo it or ask again.
- **The repo's own guidance wins.** Where the repo's agent guidance or a decision record in it settles a point differently, follow the repo and don't raise it again.
- **Fix it when you are already there.** If your task touches something a rule covers and the repo breaks the rule, fix it in your change when the fix is small and inside your task's scope. Otherwise name it in the pull request as a follow-up, so it isn't lost.
- **Some rules can be checked in CI.** The plugin's `checks/` folder has optional scripts for the rules a script can see, such as release artifact verification and a committed Xcode project. A repo opts in by copying them; its README says how. When you set up CI or a release for a repo, offer them.
- **Some rules need a person first.** Signing identities, certificates, app registrations, storage buckets and protected CI environments are set up by a person with the right access. List what the work needs from a person before you start, not when you stall on it.

## Reviewing against them

A reviewer reads the areas a pull request touches and checks the change against them. A rule the change breaks with no stated reason is a finding: blocking when it breaks a Security rule or a rule the repo adopts, non-blocking otherwise. A repo adopts a rule when its agent guidance or a decision record names that rule as required; the one-line pointer to these rules adopts none. A stated reason that holds is not a finding.

## Where these rules live

These files are the one copy. A repo points at them with one line in its agent guidance rather than copying them, so a change here reaches every repo. The plugin's README shows the line.
