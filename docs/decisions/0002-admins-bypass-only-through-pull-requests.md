# 0002: Admins bypass the default branch's rules only through a pull request

Date: 2026-12-12

## Context

A ruleset's bypass list can let admins bypass "always", which includes pushing straight to the branch, or only for pull requests. Agents often work with an admin's token, so whatever an admin can do, an agent with that token can do too.

## Choice

`templates/github/ruleset-default-branch.json` lets the repository admin role bypass with `bypass_mode: pull_request`, and no one else.

## Reason

A direct push skips CI and review, and an agent holding an admin's token would get the same bypass. Bypassing through a pull request keeps the emergency route (merge a pull request that fails a rule) and leaves a pull request as the record. The review gate already merges admins' own pull requests without a second person, so the direct push saves little.

## What would reopen it

A repo where admins must push to the default branch without a pull request, for example a release process that commits there, if that process can't run as GitHub Actions with its own bypass.
