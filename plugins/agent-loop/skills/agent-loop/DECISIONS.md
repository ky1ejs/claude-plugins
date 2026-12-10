# DECISIONS.md

A **decision** is the loop's one way to get something from the human. Whatever the loop can't settle itself goes through one: a choice the goal leaves open, a yes for a step from "When to ask", access or a secret only the human can set up, a check only the human can run, a limit a task has reached. Each decision asks one thing, is written so the human can answer it without reading the run, and blocks exactly the work that needs the answer while everything else carries on.

This file defines a decision once, for any tracker. The tracker guide for your tool (`trackers/<tool>.md`, beside this file) says which item, field, link and status each part becomes. Without a guide, use the fallbacks under "Tracker conventions" in `LOOP.md`.

Only the parent raises, records and closes decisions. An author that needs something reports itself stuck (`LOOP.md` step 6) and the parent turns that into a decision. The one exception comes before intake, when there is no tracker to raise a decision in: a missing `cold-review` plugin (`LOOP.md`, "Starting a run") is asked of the human directly.

## What a decision holds

The item's title is the decision in a few words, such as "Keychain behaviour with ad hoc signing". Its description holds these fields, in this order:

```
Question: <one decision, phrased so a letter or a word answers it>
Kind: choose | approve | do | check
Blocks: <task IDs>, or <a Done when check>, or nothing: <what it affects instead>
Background: <why it came up and what is known, with a link to the evidence: a review thread, a CI run, a PR, a doc>
What to do: <only for do and check: the steps, exact enough to follow without the run>
Options:
- A: <the choice>. Sets off: <what the loop does next, what it costs, what it rules out>.
- B: <the choice>. Sets off: <...>.
Recommend: <a letter>, because <the reason>. Or: none, because <why only the human can judge>.
Meanwhile: <what the loop carries on with, and what waits for the answer>
Decides: <who answers: the decider named in GOAL.md>
Answer: <how to answer in this tracker, from the tracker guide>
```

### The four kinds

- **choose:** pick one of two to four options the goal doesn't settle. "How should the app's Keychain item behave, given the app is ad hoc signed? A: accept it for v1 and document it. B: sign with a stable identity. C: store the token outside the Keychain."
- **approve:** a yes or no on one step the loop may not take alone: a step from "When to ask", a merge that deploys, the intake draft ("Confirm goal setup"). Option A is yes and says what the loop then does; option B is no and says what it does instead.
- **do:** the human acts where the loop can't or mustn't: create an environment, set secrets, grant access, change a locked setting. "What to do" gives the steps. Options are A: done, and B: it didn't work, say what. Afterwards the loop checks what it can see for itself (that the environment exists, that a secret's name is set) and says what it couldn't check.
- **check:** the human verifies something only they can, such as the app on a real device or a real account. "What to do" lists what to look at. Options are A: it works, and B: something is wrong, describe it. Recommend is usually none.

### Writing one well

- **One decision per item.** Two questions are two items, each blocking only what needs its own answer.
- **Self-contained.** Someone who opens only this item answers it. Name tasks by ID and title, link the evidence, and quote the key line rather than "see the thread".
- **Consequences, not labels.** Every option says what it sets off: the tasks it adds, changes or drops, what it costs, and what it rules out. Include "defer" as an option when deferring is real, and say what it leaves undone.
- **Options the loop can't carry out still count.** List them, and say what the human would have to provide (a certificate, an account, a paid plan). Never pick one for them.
- **Recommend honestly.** Give a pick and one reason whenever the loop has a view, even when the human may disagree. Say none only when the answer is the human's own knowledge or judgment.
- **No secrets.** A decision never holds a secret or asks for one in a reply. "What to do" names where the human puts it (a secret store, an environment), and the loop checks only that it exists.
- **Blocks is exact.** List every task that can't go on without the answer, and nothing else. A decision about one task's merge blocks that task. When it blocks no task, say what it does block: a **Done when** check, or nothing but future behaviour.

## When to raise one

- **Intake** (`LOOP.md` step 1): outside an interactive session, the setup draft goes out as one approve decision, "Confirm goal setup".
- **The early scan** (step 3): one decision per thing a task will need from the human, all raised in the same round.
- **An author is stuck** (step 6, item 4), on something it can't do or a step from "When to ask".
- **Reconcile** (step 5) and "Watching main": a PR closed without merging, a task at a limit, the merge gate refusing for a reason no author or reviewer can fix, a `main-fix` PR held by main, main still red after a fix.
- **Before done:** a **Done when** check only the human can run becomes a check decision blocking that check.

Don't raise one for what the repo, the settings, a default or a rule in `LOOP.md` already settles, or for a step the loop may take itself.

Before raising, list the goal's open decisions. If one already asks the same thing, update it (add the new blocked task and any new evidence) instead of opening a second.

## Raising it

1. **Create the item** with the fields above, where the tracker guide puts decisions, assigned to the decider. With no guide, a decision is an item with the goal's label and `needs-human`, not a child of the goal item (it isn't goal work), and its Answer field reads "Reply in a comment, then close this item."
2. **Link it as blocking** each task in Blocks, with the tracker's blocks relation (the decision blocks the task). Then set each of those tasks to blocked and release it, as reconcile's "Waiting" case does. A task whose author is still running is left until that author reports back (`LOOP.md`: the parent never writes while an author it started is running); block and release it then. A decision that blocks a **Done when** check is linked as the tracker guide says, and the run isn't done while it is open.
3. **Say it once.** Note the new decisions in the round comment, and notify the decider as `GOAL.md` says, once for all the decisions raised in that round.
4. **Carry on** with everything the decision doesn't block.

Every comment the parent posts on a decision starts with `[loop]`, so the human's answer can be told from the loop's notes even when both write as the same account.

In an interactive session the parent can ask the human directly. It still raises the decision, so a later agent can see what was asked and answered. When the human answers in the session, the parent posts their words on the decision as `[loop] Answered by the human in this session (<date>): "<their words>"`, closes the decision itself, and then records it as below.

## Reading the answer

A decision is answered when the human has closed it (the tracker's done state). Each round's reconcile reads every closed decision of the goal that lacks the `loop-read` label:

1. **Find the answer:** the newest comment, or the field the tracker guide names, that the loop didn't write, or the human's words quoted in an `[loop] Answered by the human in this session` comment, whichever came last.
2. **Map it to an option.** A letter, an option's words or a plain yes or no to an approve decision is an answer. So is an answer in the human's own words that clearly settles the question. Do anything it adds that the loop may do itself, such as registering a task to come back to later.
3. **If it doesn't settle the question,** because it is unclear, picks two options, asks something back, or picks a step the loop's rules forbid, don't guess. Reopen the decision, post a `[loop]` comment that asks the one thing still open, and leave its blocks in place.
4. **If it was closed with no answer,** or closed as cancelled or won't do, reopen it. The first time, ask in a `[loop]` comment for an answer, or for which option means dropping the work if that is what they meant. After that, reopen it without a new comment and say so in the round comment. A decision closed without an answer is always reopened, so it keeps blocking: the loop never treats a close as a choice.

A reply on a decision the human hasn't closed isn't an answer yet: it may be news or a question. If it reads as an answer, post a `[loop]` comment asking them to close the decision to confirm, and act once they do.

The loop never takes the recommended option because time has passed.

## Recording it

Once an answer settles the decision, in this order:

0. **Say what you'll do.** Post a `[loop] Applying:` comment listing each change: the tasks to add (by title), change or drop (by ID). If the decision already has one from a stop partway, do only what it lists that isn't done yet: look up each task to add by its title among the goal's items before creating it.
1. **Act on it.** Change what it changes: edit a task's acceptance criteria, add tasks (through step 3's scan and step 4's graph like any other), or drop tasks the answer makes unnecessary (below). Work the human wants later but outside this goal, such as "come back to signing later", becomes a new item without the goal's label, so it doesn't hold up done. A limit answer resets its count as reconcile in `LOOP.md` says. An answer that needs a locked setting changed, in `GOAL.md` or `.loop/settings.md`, needs the human to change it: raise a do decision with the exact line.
2. **Record it on the decision:** a `[loop] Recorded:` comment with the option, what it means, and what the loop did, naming every task it added, changed or dropped by ID.
3. **Record it in the round comment**, on the Decisions line.
4. **Add the `loop-read` label**, so no later round acts on it again.

A stop between these steps repeats at most the step it stopped in: the label goes last, so the next reconcile reads the decision again, sees its `Applying:` or `Recorded:` comment and finishes the steps that remain.

### Dropping a task

When an answer makes a task unnecessary, drop it in this order, so a stop partway leaves nothing a later round would pick up again:

1. **Stop its work.** If it has an owner, stop its author if it may still be running, and release it.
2. **Settle its other decisions.** Unlink the dropped task from every other open decision that blocks it. A decision that blocked nothing else is no longer needed: post `[loop] No longer needed: <task> was dropped by <decision>.`, add `loop-read`, and close it as cancelled, in that order, so the reader never takes the close for an unanswered one.
3. **Close its PR** if it has an open one, with a comment naming the decision. Keep the branch, so the work can be picked up again.
4. **Remove its worktree**, as "Worktrees" in `LOOP.md` says.
5. **Check what depended on it.** A dropped task's code never lands, so each task linked as blocked by it either still makes sense without it, needs its acceptance criteria changed, or is dropped too. Settle each under the same decision if the answer covers it; otherwise raise a new decision, linked as blocking that task.
6. **Close it** as cancelled, the tracker's won't-do state, with a comment naming the decision. It then counts as finished for done.

## How it unblocks the graph

A decision blocks until it carries `loop-read`, whatever its status: a decision the human closed blocks until its answer has been read and recorded, and one closed without an answer is reopened (above), so it never stops blocking without a choice. A task is ready again when every task linked as blocking it is closed and every decision linked as blocking it has `loop-read`, and reconcile's "Blocked" case moves it on: back through the PR cases if it has an open PR, to ready if not. A decision that only blocked a **Done when** check clears that check once it is recorded.

Where a tracker keeps a closed item counted as a blocker, its guide says how to tell an open blocker from a closed one. Reopening a decision (an unclear answer) blocks its tasks again.

## In the STATUS block

The tracker's listing in the STATUS block shows the open decisions, raw. The round comment's Decisions line lists each open one with its ID, kind, what it blocks and the date it was raised, since the raw listing may not show those. A run whose only remaining work is blocked by open decisions stops with status waiting (`LOOP.md`, "When to stop").
