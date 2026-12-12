# Decision records

One file per settled choice: the context, the choice, the reason, the date and what would reopen it. A changed decision gets a new record that supersedes the old one; the old one stays.

- [0001](0001-approvals-through-a-review-gate.md): pull requests are approved through a review gate and an approver app, never with GitHub Actions' own token
- [0002](0002-admins-bypass-only-through-pull-requests.md): on the default branch, admins bypass rules only through a pull request
- [0003](0003-dependency-updates-are-reviewed.md): Dependabot's pull requests are reviewed and used to adopt new features, not auto-merged
