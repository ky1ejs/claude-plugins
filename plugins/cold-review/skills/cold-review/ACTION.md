# ACTION.md

How to work through a cold review once it is posted. Every finding gets an outcome, a reply on its own thread, and a resolved thread once it is fixed or handed on.

Two callers use this file:

- the conversation where a person ran `cold-review` (SKILL.md, "After posting");
- an agent loop's author (the agent loop's `LOOP.md` step 8), which adds the loop's tracker steps around these.

The reviewer never follows this file. It only comments, and its findings are only worth having if someone else judges them.

The scripts named here sit beside this file.

## 1. Read the threads

Run `bash review-threads.sh <pr-url>`. It lists the threads of every review with a `loop-review` line on the PR, from every round, because a re-review judges earlier findings on their own threads rather than opening new ones. For each thread it prints the comment ID, the review that opened it, file, line, label, text, replies oldest first, and whether the thread is resolved. Pass a review ID as a second argument to list only that review's threads.

Go by the thread's newest reply. Tell the reviewer's replies from the author's by what they say, not by their account: both often post as the same one.

- **Resolved thread:** skip it.
- **An outcome (fixed, handed on, disputed), with nothing newer:** skip it; the next review judges it.
- **The reviewer confirms a fix or accepts a follow-up:** resolve the thread (step 6), or list it as still to resolve if that fails. Don't work it again.
- **The reviewer withdraws the finding:** resolve the thread (step 6).
- **The reviewer says the finding still stands:** the finding is open again. Pick a new outcome, and fix it if it is blocking.
- **No reply yet:** work through it.

A point in the newest review's summary that has no thread of its own is a finding too (step 5).

## 2. Check you can change the PR

Before the first edit, confirm that:

- the checkout is the PR's repo, on the PR's host;
- it is on the PR's head branch;
- it has no uncommitted changes that aren't yours;
- you can push to that branch (a fork's branch may not be yours).

If any of these fails, change nothing and reply on no thread. Tell whoever started you which findings are left and why.

## 3. Pick each finding's outcome

Each finding gets exactly one:

- **Fix it** in this PR.
- **Hand it to a follow-up.** Only for a non-blocking finding whose fix is out of the PR's scope or would change more than a few lines. Create the follow-up with the finding, its evidence, the file and lines, and a link to the PR. In an agent loop it is a tracker task, as `LOOP.md` step 8 says. Outside one, it is an issue in the tracker the repo's agent guidance names, or in the PR's own repo if the guidance names none.
- **Dispute it** with evidence: a test, a command and its output, or the line that shows the finding is wrong.

A blocking finding is always fixed in this PR, never handed on.

Check a finding's claims against the code before you act on it. A fix for a finding that is wrong is a regression, and a dispute is the right outcome for it.

## 4. Fix, test and push

Make the fixes, run the repo's tests and build, then commit and push the branch. Push before you reply, so each reply can name its commit. Don't rewrite history the replies point at.

## 5. Reply on each thread

Reply on each finding's own thread. One summary comment for all of them doesn't count: a thread with no reply reads as ignored.

Write each reply to a file, then post it as its own command:

```
gh api --hostname <host> -X POST repos/<owner>/<repo>/pulls/<n>/comments/<comment-id>/replies -F body=@<file>
```

- **Fixed:** what changed, and the commit.
- **Handed on:** the follow-up's link or ID, and why it isn't fixed here.
- **Disputed:** the evidence.

Answer summary points that have no thread in one PR comment (`repos/<owner>/<repo>/issues/<n>/comments`), quoting each point with its outcome.

Never write a `loop-review` line, and never edit, dismiss or approve a review.

## 6. Resolve fixed and handed-on threads

For each thread you fixed or handed on, and each one where the reviewer confirmed the outcome or withdrew the finding, run `bash resolve-thread.sh <pr-url> <comment-id>`.

Leave disputed threads open. The next cold review judges each dispute. If it withdraws the finding on its thread, whoever actions that review resolves the thread. If not, the finding stands and must be fixed or handed on.

Resolving needs the host's GraphQL API. If the script exits 3, the host or a proxy refused the call and nothing was resolved. Use another route to resolve the thread if your environment offers one, such as one the refusal names. Otherwise leave the thread, and list it in your report as still to resolve.

## 7. Report

Report:

- how many findings you fixed, handed on and disputed;
- the fix commits and each follow-up's link;
- each thread still open, and why;
- that a fresh cold review is due before merging when any finding was blocking or disputed, since it checks the fixes and judges the disputes.
