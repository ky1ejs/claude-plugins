const test = require("node:test");
const assert = require("node:assert/strict");
const gate = require("./review-gate.cjs");

const permissions = { kyle: "admin", sam: "write" };

// A GitHub stub for one PR. state holds what the API reports, and statuses collects the statuses set.
function stubGitHub(state) {
  const statuses = [];
  const heads = [];
  const github = {
    // Lists every open PR into main, or the reviews of the PR being checked.
    paginate: Object.assign(async (method, args) => (args.pull_number ? state.reviews : state.open ?? [state.pull]), {
      iterator: async function* (route, { ref }) {
        assert.equal(ref, `refs/heads/${state.branch ?? state.pull.head.ref}`);
        // Two pages, to check the walk goes on past the first.
        yield { data: state.activity.slice(0, 1) };
        yield { data: state.activity.slice(1) };
      },
    }),
    rest: {
      repos: {
        getCollaboratorPermissionLevel: async ({ username }) => {
          if (state.failReads) throw new Error("Resource not accessible");
          if (!permissions[username]) throw Object.assign(new Error("Not Found"), { status: 404 });
          return { data: { permission: permissions[username] } };
        },
        createCommitStatus: async (args) => statuses.push([args.sha, args.state, args.context, args.description]),
      },
      pulls: {
        list: async (args) => {
          assert.equal(args.base, "main");
          assert.equal(args.state, "open");
          heads.push(args.head);
          return { data: [state.pull] };
        },
        get: async () => ({ data: state.pull }),
      },
    },
  };
  return { github, statuses, heads };
}

function contextFor(headOwner, headBranch) {
  return {
    repo: { owner: "example", repo: "repo" },
    serverUrl: "https://github.com",
    runId: 1,
    payload: {
      repository: { default_branch: "main" },
      workflow_run: { head_branch: headBranch, head_repository: { owner: { login: headOwner } } },
    },
  };
}

const core = { info() {}, notice() {}, warning() {} };
const push = (after, login, activity_type = "push") => ({ after, activity_type, actor: login ? { login } : null });
const review = (login, state, commit_id) => ({ user: { login }, state, commit_id });

test("passes and approves an admin's PR when admins made every push since the branch was created", async () => {
  const state = {
    pull: { number: 7, user: { login: "kyle" }, head: { ref: "feature", sha: "c", repo: { full_name: "example/repo" } } },
    reviews: [],
    activity: [],
  };
  const { github, statuses, heads } = stubGitHub(state);
  const run = () => gate.runGate({ github, context: contextFor("example", "feature"), core }, { attempts: 2, delayMs: 1 });
  const last = () => statuses.at(-1).slice(0, 3);

  // Admins made every push, the creating push carrying new commits as usual. Pushes before an earlier deletion
  // don't matter.
  state.activity = [push("c", "kyle"), push("b", "kyle", "branch_creation"), push("z", "sam")];
  assert.deepEqual(await run(), { number: 7, sha: "c" });
  assert.deepEqual(last(), ["c", "success", "review-gate"]);
  assert.deepEqual(heads, ["example:feature"]);

  // Each of these needs an admin's approval instead.
  const needsApproval = {
    "the log doesn't show the newest push yet": [push("b", "kyle"), push("a", "kyle", "branch_creation")],
    "a collaborator pushed before the admin's latest push": [push("c", "kyle"), push("b", "sam"), push("a", "kyle", "branch_creation")],
    "a collaborator created the branch": [push("c", "kyle"), push("a", "sam", "branch_creation")],
    "the log doesn't reach back to the branch's creation": [push("c", "kyle"), push("b", "kyle")],
    "an account with no access pushed": [push("c", null), push("a", "kyle", "branch_creation")],
  };
  for (const [reason, activity] of Object.entries(needsApproval)) {
    state.activity = activity;
    assert.equal(await run(), null, reason);
    assert.deepEqual(last(), ["c", "pending", "review-gate"], reason);
  }

  // A collaborator opened the PR.
  state.activity = [push("c", "kyle"), push("a", "kyle", "branch_creation")];
  state.pull.user.login = "sam";
  assert.equal(await run(), null);
  assert.deepEqual(last(), ["c", "pending", "review-gate"]);

  // An admin's approval of the latest commit passes the gate, though the approver app doesn't approve.
  state.reviews = [review("kyle", "APPROVED", "c")];
  assert.equal(await run(), null);
  assert.deepEqual(last(), ["c", "success", "review-gate"]);
});

test("passes a PR only when an admin's latest decision approves its latest commit", async () => {
  const state = {
    pull: { number: 9, user: { login: "mallory" }, head: { ref: "patch-1", sha: "f2", repo: { full_name: "mallory/repo" } } },
    reviews: [],
    activity: [],
  };
  const { github, statuses, heads } = stubGitHub(state);
  const verdict = async () => {
    // A fork's PR is never approved by the approver app.
    assert.equal(await gate.runGate({ github, context: contextFor("mallory", "patch-1"), core }), null);
    return statuses.at(-1)[1];
  };

  assert.equal(await verdict(), "pending");
  assert.deepEqual(heads, ["mallory:patch-1"]);

  const cases = [
    ["an admin approved an earlier commit", [review("kyle", "APPROVED", "f1")], "pending"],
    ["a collaborator approved", [review("sam", "APPROVED", "f2")], "pending"],
    ["approver approved", [review("approver-app[bot]", "APPROVED", "f2")], "pending"],
    ["an admin approved the latest commit", [review("kyle", "APPROVED", "f2")], "success"],
    ["then only commented", [review("kyle", "APPROVED", "f2"), review("kyle", "COMMENTED", "f2")], "success"],
    ["then the approval was dismissed", [review("kyle", "APPROVED", "f2"), review("kyle", "DISMISSED", "f2")], "pending"],
    ["an admin asked for changes after approving", [review("kyle", "APPROVED", "f1"), review("kyle", "CHANGES_REQUESTED", "f2")], "pending"],
  ];
  for (const [reason, reviews, expected] of cases) {
    state.reviews = reviews;
    assert.equal(await verdict(), expected, reason);
  }
});

test("a commit passes when any open PR at that commit passes", async () => {
  const admin = { number: 7, user: { login: "kyle" }, head: { ref: "feature", sha: "c", repo: { full_name: "example/repo" } } };
  const copy = { number: 9, user: { login: "mallory" }, head: { ref: "feature", sha: "c", repo: { full_name: "mallory/repo" } } };
  const state = {
    pull: copy,
    open: [admin, copy],
    branch: "feature",
    reviews: [],
    activity: [push("c", "kyle"), push("a", "kyle", "branch_creation")],
  };
  const { github, statuses } = stubGitHub(state);

  // A fork's copy of an admin's branch keeps the commit's pass, without approver approving the copy.
  assert.equal(await gate.runGate({ github, context: contextFor("mallory", "feature"), core }, { attempts: 1, delayMs: 1 }), null);
  assert.deepEqual(statuses.at(-1).slice(0, 3), ["c", "success", "review-gate"]);
  assert.match(statuses.at(-1)[3], /#7/);

  // Once the admin's branch moves on, the copy needs an approval of its own.
  admin.head = { ...admin.head, sha: "d" };
  assert.equal(await gate.runGate({ github, context: contextFor("mallory", "feature"), core }, { attempts: 1, delayMs: 1 }), null);
  assert.deepEqual(statuses.at(-1).slice(0, 3), ["c", "pending", "review-gate"]);
});

test("a failed read sets an error status, with a warning, rather than failing the job", async () => {
  const state = {
    pull: { number: 7, user: { login: "kyle" }, head: { ref: "feature", sha: "c", repo: { full_name: "example/repo" } } },
    reviews: [],
    activity: [],
    failReads: true,
  };
  const { github, statuses } = stubGitHub(state);
  const warnings = [];
  const approval = await gate.runGate(
    { github, context: contextFor("example", "feature"), core: { ...core, warning: (message) => warnings.push(message) } },
    { attempts: 1, delayMs: 1 },
  );
  assert.equal(approval, null);
  assert.deepEqual(statuses.at(-1).slice(0, 3), ["c", "error", "review-gate"]);
  assert.match(warnings.at(-1), /Resource not accessible/);
});

test("approver approves once, and only the commit the gate checked", async () => {
  const state = { pull: { number: 7, head: { sha: "c" } }, reviews: [], activity: [] };
  const { github } = stubGitHub(state);
  const created = [];
  const approver = { rest: { pulls: { createReview: async (args) => created.push([args.pull_number, args.commit_id, args.event]) } } };
  const approve = () =>
    gate.approve({ github, context: contextFor("example", "feature"), core }, { approver, appLogin: "approver-app[bot]", number: 7, sha: "c" });

  // The PR moved on while the gate ran, so the next run decides.
  state.pull.head.sha = "d";
  await approve();
  assert.deepEqual(created, []);

  state.pull.head.sha = "c";
  await approve();
  assert.deepEqual(created, [[7, "c", "APPROVE"]]);

  state.reviews = [review("approver-app[bot]", "APPROVED", "c")];
  await approve();
  assert.equal(created.length, 1);
});
