# 0003: Dependency updates are reviewed, not auto-merged

Date: 2026-12-12

## Context

Some repos following these rules auto-approve and auto-merge Dependabot's minor and patch updates once CI passes. A minor update to a web framework once merged that way and broke a site in production, with CI green.

## Choice

The rules (`github.md`, Dependencies; `any-tech.md`, Dependencies) have Dependabot propose updates weekly, grouped, after a seven-day cooldown, and a person or agent reviews each one: read the release notes and adopt what the new version makes possible. No auto-merge template ships.

## Reason

- CI shows the code still builds, not that the release is sound. A week's cooldown and a reader catch more of what CI misses.
- An update that only moves the version leaves the reason to upgrade unused. Reading the notes is where the new feature gets adopted.
- Dependabot isn't an admin, so under the review gate its pull requests need an admin's approval anyway.

## What would reopen it

A dependency whose updates are frequent and never change behavior, such as a type-definitions package, where reading every release costs more than it finds. That would be an exception for that dependency, not the default.
