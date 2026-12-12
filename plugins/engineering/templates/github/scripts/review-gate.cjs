// The review gate, run by .github/workflows/review-gate.yml through actions/github-script. See github.md in the engineering rules (Review gate).
//
// The default branch's ruleset requires the review-gate commit status. It passes when an admin approved the PR's latest commit,
// or when an admin opened the PR from this repository and admins made every push to its branch. In that case the
// approver app also approves the PR, so it can auto-merge once its checks pass.
//
// Tested by review-gate.test.cjs (`node --test .github/scripts/review-gate.test.cjs`).

const STATUS_CONTEXT = "review-gate";
// Review states that change whether a reviewer approves. A comment-only review leaves their decision as it was.
const DECISIONS = ["APPROVED", "CHANGES_REQUESTED", "DISMISSED"];

function admins(github, context) {
  const known = new Map();
  return async (login) => {
    if (!login) return false;
    if (!known.has(login)) {
      try {
        const { data } = await github.rest.repos.getCollaboratorPermissionLevel({ ...context.repo, username: login });
        known.set(login, data.permission === "admin");
      } catch (error) {
        if (error.status !== 404) throw error;
        known.set(login, false);
      }
    }
    return known.get(login);
  };
}

// The open PR into the default branch that a PR events run was for, if any. The run's own list of PRs is empty for
// a fork, so this looks it up by its head branch, which only one open PR into a branch can have.
async function pullForRun({ github, context }) {
  const run = context.payload.workflow_run;
  const { data } = await github.rest.pulls.list({
    ...context.repo,
    state: "open",
    base: context.payload.repository.default_branch,
    head: `${run.head_repository.owner.login}:${run.head_branch}`,
  });
  return data[0] ?? null;
}

// Every push to a branch since it was last created, newest first, from the repository's activity log.
// Commit authors can be anyone, so the pushes show who changed the branch. Returns null if the log doesn't
// yet show the push that left the branch at sha, or doesn't reach back to the branch's creation.
async function pushesSinceCreation({ github, context, attempts, delayMs }, branch, sha) {
  for (let attempt = 1; attempt <= attempts; attempt++) {
    const entries = [];
    let created = false;
    const pages = github.paginate.iterator("GET /repos/{owner}/{repo}/activity", {
      ...context.repo,
      ref: `refs/heads/${branch}`,
      per_page: 100,
    });
    for await (const { data } of pages) {
      for (const entry of data) {
        entries.push(entry);
        if (entry.activity_type === "branch_creation") {
          created = true;
          break;
        }
      }
      if (created) break;
    }
    // GitHub can take a moment to log a push.
    if (entries[0]?.after === sha) return created ? entries : null;
    if (attempt < attempts) await new Promise((resolve) => setTimeout(resolve, delayMs));
  }
  return null;
}

// Whether admins made every push to the PR's branch since it was created, the creating push included, and an
// admin opened the PR from this repository. An admin who pushes commits vouches for them, whoever wrote them.
async function adminsMadeEveryPush(gate, pull) {
  const { context, isAdmin } = gate;
  if (pull.head.repo?.full_name !== `${context.repo.owner}/${context.repo.repo}`) return false;
  if (!(await isAdmin(pull.user.login))) return false;
  const pushes = await pushesSinceCreation(gate, pull.head.ref, pull.head.sha);
  if (!pushes) return false;
  for (const push of pushes) {
    if (!(await isAdmin(push.actor?.login))) return false;
  }
  return true;
}

// The gate's verdict on a PR at its latest commit: success, or pending until an admin approves that commit.
// approve says that the approver app should approve the PR too.
async function evaluate(gate, pull) {
  const { github, context, isAdmin } = gate;
  const sha = pull.head.sha;
  if (await adminsMadeEveryPush(gate, pull)) {
    return { state: "success", description: "Admins made every push to this branch.", approve: true };
  }

  // Reviews come oldest first, so each reviewer's last decision wins.
  const reviews = await github.paginate(github.rest.pulls.listReviews, { ...context.repo, pull_number: pull.number });
  const decisions = new Map();
  for (const review of reviews) {
    if (DECISIONS.includes(review.state)) decisions.set(review.user?.login, review);
  }
  let approver = null;
  for (const [login, review] of decisions) {
    if (!(await isAdmin(login))) continue;
    if (review.state === "CHANGES_REQUESTED") return { state: "pending", description: `${login} requested changes.` };
    if (review.state === "APPROVED" && review.commit_id === sha) approver ??= login;
  }
  if (approver) return { state: "success", description: `${approver} approved ${sha.slice(0, 7)}.` };
  return { state: "pending", description: `Waiting for an admin to approve ${sha.slice(0, 7)}.` };
}

// Sets the review-gate status on the PR the triggering run was for. Returns the PR's number and commit when
// the approver app should approve it, and null otherwise.
async function runGate({ github, context, core }, { attempts = 5, delayMs = 3000 } = {}) {
  const pull = await pullForRun({ github, context });
  if (!pull) {
    core.info("No open PR into the default branch matches this run.");
    return null;
  }
  const gate = { github, context, isAdmin: admins(github, context), attempts, delayMs };
  let verdict;
  try {
    verdict = await evaluate(gate, pull);
    // A status belongs to the commit, not the PR, so another open PR at the same commit, such as a fork's copy
    // of an admin's branch, must not undo that commit's pass. The commit passes if any of its PRs does.
    if (verdict.state !== "success") {
      const others = await github.paginate(github.rest.pulls.list, {
        ...context.repo,
        state: "open",
        base: context.payload.repository.default_branch,
        per_page: 100,
      });
      for (const other of others.filter((p) => p.head.sha === pull.head.sha && p.number !== pull.number)) {
        const passed = await evaluate(gate, other);
        if (passed.state === "success") {
          verdict = { state: "success", description: `Passed as #${other.number}: ${passed.description}` };
          break;
        }
      }
    }
  } catch (error) {
    core.warning(`Couldn't check #${pull.number}: ${error.message}`);
    verdict = { state: "error", description: "Couldn't check this PR. Re-run the Review gate workflow." };
  }
  await github.rest.repos.createCommitStatus({
    ...context.repo,
    sha: pull.head.sha,
    state: verdict.state,
    context: STATUS_CONTEXT,
    description: verdict.description,
    target_url: `${context.serverUrl}/${context.repo.owner}/${context.repo.repo}/actions/runs/${context.runId}`,
  });
  core.info(`#${pull.number} at ${pull.head.sha.slice(0, 7)}: ${verdict.state}. ${verdict.description}`);
  return verdict.approve ? { number: pull.number, sha: pull.head.sha } : null;
}

// Approves a PR at sha as the approver app, unless the PR has moved on or the app already approved that commit.
// github reads with the job's own token; approver is a client with the app's token and only approves.
async function approve({ github, context, core }, { approver, appLogin, number, sha }) {
  const { data: pull } = await github.rest.pulls.get({ ...context.repo, pull_number: number });
  if (pull.head.sha !== sha) return core.info(`#${number} moved on to ${pull.head.sha.slice(0, 7)}, so its own run approves it.`);
  const reviews = await github.paginate(github.rest.pulls.listReviews, { ...context.repo, pull_number: number });
  if (reviews.some((review) => review.state === "APPROVED" && review.commit_id === sha && review.user?.login === appLogin)) {
    return core.info(`#${number} is already approved at ${sha.slice(0, 7)}.`);
  }
  await approver.rest.pulls.createReview({ ...context.repo, pull_number: number, commit_id: sha, event: "APPROVE" });
  core.notice(`Approved #${number} at ${sha.slice(0, 7)}.`);
}

module.exports = { runGate, approve };
