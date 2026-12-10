---
name: cold-review
description: Cold adversarial review of one GitHub pull request, on github.com or GitHub Enterprise Server, by a reviewer with no knowledge of how the change was written. Reads the PR, its acceptance criteria and the repo's agent guidance, runs the tests, tries to break the change, scores each finding by confidence, and posts one comment-only review with labelled inline comments anchored to the exact diff lines and a machine-readable loop-review verdict. Records findings only, never fixes, approves, merges, pushes or resolves; pr-review-handler actions them afterwards. Use when asked to review, critique or leave comments on a PR, for a cold, fresh or adversarial review, or when an agent loop starts a reviewer.
argument-hint: "[pr-url]"
---

# Cold review

The review itself is `REVIEW.md`, beside this file. Who carries it out depends on how you were started.

## Started by an agent loop or another agent

You are the cold reviewer. Follow `REVIEW.md` from start to end, and read it before you open the PR. Post the review yourself unless you were asked for a draft.

You get the PR, the task's acceptance criteria and the repo's agent guidance. If anyone gives you the author's brief, report or reasoning, don't read it: the review is only worth having if it rests on what the PR shows.

## Asked by a person in a conversation

The conversation may hold how the change was written, or reasons already accepted for its weak spots. A reviewer who has read that inherits it. So don't review in this conversation: start a fresh agent that has never seen it, and pass on only:

- the PR's URL;
- the acceptance criteria, if the person gave any, in their words;
- where the repo's agent guidance is, if there is a checkout;
- the path of `REVIEW.md`, to follow from start to end;
- that this is a draft: it builds the review, returns the review file, its contents and the command that posts it, and posts nothing;
- whether drafts and nits are in scope, if the person said.

Nothing else: not the person's other messages, not your view of the change, not what was decided about it. Where your tool has a `cold-reviewer` agent, use it.

When the draft comes back, show the person the summary and each inline comment with its file, line and label. Once they say yes, post it with the command the fresh agent returned, the one `build-review.sh` printed. If it returned none, post with `gh api --hostname <host> -X POST repos/<owner>/<repo>/pulls/<n>/reviews --input <absolute path of the review JSON>`, taking the host from the PR's URL, so an Enterprise PR isn't posted to github.com. Then give them the review's URL. One yes is enough: don't ask again before posting.

If you can't start a fresh agent, say the review won't be cold, then follow `REVIEW.md` yourself.

If the person asked you to fix what the review finds, still post the review first and fix nothing. The fixes come next, with the `pr-review-handler` skill, which reads the posted comments and works through them. Tell them so.

## After posting

End with the review's URL, the verdict, the counts of blocking and non-blocking findings, and, when a person asked, that `pr-review-handler` is the next step for working through the comments. Stop there.
