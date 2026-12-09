---
name: cold-review
description: Cold adversarial review of one pull request, for an agent loop or anyone who wants a reviewer with no knowledge of how the change was written. Reads the PR, its acceptance criteria and the repo's agent guidance, runs the tests, tries to break the change, and posts one review with labelled inline findings and a machine-readable loop-review verdict. Comments only, never approves, merges, pushes or resolves. Use when asked for a cold, fresh or adversarial review, or when a loop starts a reviewer.
---

# Cold review

Follow `REVIEW.md`, beside this file, from start to end. Read it before you open the PR.

You get the PR, the task's acceptance criteria and the repo's agent guidance. If anyone gives you the author's brief, report or reasoning, don't read it: the review is only worth having if it rests on what the PR shows.

Post the summary as the body of your one review, and end it with the `loop-review` line exactly as `REVIEW.md` gives it. The loop reads only that line, and only from reviews, never from plain PR comments.
