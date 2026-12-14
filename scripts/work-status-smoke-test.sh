#!/usr/bin/env bash
# Repeatable smoke test for toolkit/skills/work-status/work-status.sh and
# `agentic-eng whereis`.
#
# Fully offline and deterministic: the real `az` CLI is never used.
# Every scenario runs against a small fake `az` (a python3 script on a
# throwaway PATH) that answers only the invocations work-status makes,
# from a JSON fixture ($FAKE_AZ_FIXTURE). Same technique as
# scripts/work-intake-smoke-test.sh: a stand-in for the one external
# dependency, not a mock of work-status's own logic.
#
# Usage: ./scripts/work-status-smoke-test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILL_DIR="$REPO_DIR/toolkit/skills/work-status"
WORK_STATUS="$SKILL_DIR/work-status.sh"
AGENTIC_ENG="$REPO_DIR/agentic-eng"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$*"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*" >&2; }

CLEANUP_DIRS=()
cleanup() {
  local d
  for d in "${CLEANUP_DIRS[@]:-}"; do
    [ -n "$d" ] && rm -rf "$d"
  done
}
trap cleanup EXIT

new_tmp_dir() {
  local d
  d="$(mktemp -d)"
  CLEANUP_DIRS+=("$d")
  printf '%s' "$d"
}

WORK="$(new_tmp_dir)"
TOOLDIR="$WORK/bin"
mkdir -p "$TOOLDIR"

# A fake `az` that serves $FAKE_AZ_FIXTURE and logs every call to
# $FAKE_AZ_LOG. Fails `account show` unless $FAKE_AZ_LOGGED_IN != 0.
cat > "$TOOLDIR/az" <<'FAKEAZ'
#!/usr/bin/env python3
import json, os, sys, urllib.parse
argv = sys.argv[1:]
with open(os.environ["FAKE_AZ_LOG"], "a") as f:
    f.write(" ".join(argv) + "\n")
fx = json.load(open(os.environ["FAKE_AZ_FIXTURE"]))
def opt(name):
    return argv[argv.index(name) + 1] if name in argv else None
def out(o): print(json.dumps(o)); sys.exit(0)
def fail(m): sys.stderr.write("ERROR: %s\n" % m); sys.exit(1)

if argv[:2] == ["account", "show"]:
    sys.exit(0 if os.environ.get("FAKE_AZ_LOGGED_IN", "1") != "0" else 1)
if argv[:2] == ["extension", "list"]:
    print("azure-devops"); sys.exit(0)
if argv[:3] == ["devops", "configure", "-l"]:
    print("[defaults]\norganization = https://dev.azure.com/fakeorg\nproject = FAKEPROJ"); sys.exit(0)
if argv[:3] == ["boards", "work-item", "show"]:
    wi = fx["workitems"].get(opt("--id"))
    if not wi: fail("work item does not exist")
    out(wi)
if argv[:3] == ["repos", "pr", "show"]:
    out(fx["prs"][opt("--id")])
if argv[:2] == ["pipelines", "list"]:
    name = opt("--name")
    out([fx["pipelines"][name]] if name in fx["pipelines"] else [])
if argv[:3] == ["pipelines", "runs", "list"]:
    rs = fx["runs"].get(opt("--pipeline-ids"), [])
    b = opt("--branch")
    if b: rs = [r for r in rs if r["sourceBranch"] == b]
    out(rs[: int(opt("--top") or 100)])
if argv[0] == "rest":
    if opt("--method") != "get": fail("fake az: non-GET rest call")
    url = opt("--url")
    path, _, q = url.partition("?")
    if "/diffs/commits" in path:
        qs = urllib.parse.parse_qs(q)
        base, tgt = qs["baseVersion"][0], qs["targetVersion"][0]
        yes = "%s|%s" % (base, tgt) in fx["contains"]
        out({"commonCommit": base if yes else "0" * 40})
    if "/timeline" in path:
        rid = path.split("/builds/")[1].split("/")[0]
        out({"records": fx["timelines"].get(rid, [])})
fail("fake az: unhandled: %s" % " ".join(argv))
FAKEAZ
chmod +x "$TOOLDIR/az"

M1="1111111111111111111111111111111111111111"   # PR 100 merge commit
M2="2222222222222222222222222222222222222222"   # PR 200 merge commit
DEVTIP="3333333333333333333333333333333333333333"
RELNEW="4444444444444444444444444444444444444444"
RELOLD="5555555555555555555555555555555555555555"
CLOSED="2026-12-07T15:00:00Z"
AFTER="2026-12-07T16:00:00Z"
BEFORE="2026-11-01T10:00:00Z"

# make_fixture <path>: one repo "demo" with
#   PR 100  completed, in a develop build and in release/1.5.0 (Test ok,
#           Stage in progress, Prod pending)
#   PR 200  completed, in a develop build only (older release lacks it)
#   PR 300  still active
#   PBI 1 -> PR 100; PBI 2 -> PR 200; PBI 3 -> no PR; PBI 4 -> PR 300;
#   PBI 5 -> PRs 100 and 200
make_fixture() {
  python3 - "$1" "$M1" "$M2" "$DEVTIP" "$RELNEW" "$RELOLD" "$CLOSED" "$AFTER" "$BEFORE" <<'PY'
import json, sys
path, M1, M2, DEV, RN, RO, CLOSED, AFTER, BEFORE = sys.argv[1:]
def wi(id_, prs):
    rel = [{"rel": "ArtifactLink", "attributes": {"name": "Pull Request"},
            "url": "vstfs:///Git/PullRequestId/p%%2Fr%%2F%s" % p} for p in prs]
    return {"fields": {"System.WorkItemType": "Product Backlog Item", "System.Title": "Item %s" % id_,
                       "System.State": "Active"}, "relations": rel}
def pr(id_, merge, status):
    return {"status": status, "title": "PR %s" % id_, "sourceRefName": "refs/heads/feat/x",
            "targetRefName": "refs/heads/develop", "closedDate": CLOSED if status == "completed" else None,
            "repository": {"name": "demo"}, "lastMergeCommit": {"commitId": merge} if merge else None}
def run(id_, branch, sha, result, queued, reason="individualCI", status="completed", finish=None):
    return {"id": id_, "buildNumber": "b%s" % id_, "sourceBranch": branch, "sourceVersion": sha,
            "reason": reason, "status": status, "result": result, "queueTime": queued,
            "finishTime": finish or queued}
def stage(name, state, result, finish):
    return {"type": "Stage", "name": name, "identifier": "Deploy_" + name, "state": state,
            "result": result, "finishTime": finish}
fx = {
  "workitems": {"1": wi(1, [100]), "2": wi(2, [200]), "3": wi(3, []), "4": wi(4, [300]), "5": wi(5, [100, 200])},
  "prs": {"100": pr(100, M1, "completed"), "200": pr(200, M2, "completed"), "300": pr(300, None, "active")},
  "pipelines": {"demo-build": "10", "demo-release": "20"},
  "runs": {
    "10": [run(901, "refs/heads/develop", DEV, "succeeded", AFTER),
           run(900, "refs/heads/develop", RO, "succeeded", BEFORE)],
    "20": [run(951, "refs/heads/release/1.5.0", RN, "succeeded", AFTER, status="inProgress", finish="2026-12-11T18:00:00Z"),
           run(950, "refs/heads/release/1.4.0", RO, "succeeded", BEFORE, finish="2026-11-02T10:00:00Z")],
  },
  "timelines": {
    "951": [stage("test", "completed", "succeeded", "2026-12-11T18:10:00Z"),
            stage("stage", "inProgress", None, None), stage("prod", "pending", None, None)],
    "950": [stage("test", "completed", "succeeded", "2026-11-02T10:10:00Z"),
            stage("stage", "completed", "succeeded", "2026-11-03T10:10:00Z"),
            stage("prod", "completed", "succeeded", "2026-11-08T10:10:00Z")],
  },
  # "<commit>|<tip>" present = commit is an ancestor of tip
  "contains": ["%s|%s" % (M1, DEV), "%s|%s" % (M1, RN), "%s|%s" % (M2, DEV), "%s|%s" % (M2, M2)],
}
json.dump(fx, open(path, "w"))
PY
}

FIXTURE="$WORK/fixture.json"
make_fixture "$FIXTURE"
export FAKE_AZ_FIXTURE="$FIXTURE" FAKE_AZ_LOG="$WORK/az.log"
: > "$FAKE_AZ_LOG"

run_ws() { PATH="$TOOLDIR:$PATH" bash "$WORK_STATUS" status "$@" 2>&1; }

echo "--- scenario: --help and bad usage ---"
HELP_OUT="$(bash "$WORK_STATUS" --help)"
printf '%s' "$HELP_OUT" | grep -q 'work-status.sh status' \
  && ok "--help prints usage" || bad "--help did not print usage: $HELP_OUT"

echo "--- scenario: PBI in Dev and in a release (raw output) ---"
OUT="$(run_ws 1 --raw)"
printf '%s' "$OUT" | grep -q '^item:linked_prs=100$' \
  && ok "finds the linked PR through the work item's ArtifactLink" || bad "linked PR not found: $OUT"
printf '%s' "$OUT" | grep -q '^env:dev status=deployed run=901' \
  && ok "Dev is deployed by the first develop build containing the merge commit" || bad "Dev wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:test status=deployed run=951 branch=release/1.5.0' \
  && ok "Test is deployed from the release run containing the merge commit" || bad "Test wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:stage status=in-progress run=951' \
  && ok "Stage in progress is reported as in-progress, not deployed" || bad "Stage wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:prod status=pending run=951' \
  && ok "Prod pending is reported as pending" || bad "Prod wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:sandbox status=unknown' \
  && ok "Sandbox is unknown when no PR build is retained" || bad "Sandbox wrong: $OUT"

echo "--- scenario: PBI merged to develop but not in any release ---"
OUT="$(run_ws 2 --raw)"
printf '%s' "$OUT" | grep -q '^env:dev status=deployed' \
  && ok "Dev is deployed" || bad "Dev wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:test status=not-deployed latest_run=951 branch=release/1.5.0' \
  && ok "Test is not deployed and names the latest release run that lacks the commit" || bad "Test wrong: $OUT"
printf '%s' "$OUT" | grep -q '^env:prod status=not-deployed' \
  && ok "Prod is not deployed" || bad "Prod wrong: $OUT"

echo "--- scenario: human-readable report ---"
OUT="$(run_ws 1)"
printf '%s' "$OUT" | grep -Eq '^  Test +deployed +run 951 on release/1.5.0' \
  && ok "default output is a readable per-environment report" || bad "report wrong: $OUT"
printf '%s' "$OUT" | grep -q 'item:' \
  && bad "default output leaked key:value lines: $OUT" || ok "default output has no key:value lines"

echo "--- scenario: no linked PR ---"
OUT="$(run_ws 3)"
printf '%s' "$OUT" | grep -q 'No linked pull request' \
  && ok "reports there is no code to trace" || bad "no-PR case wrong: $OUT"

echo "--- scenario: PR still active ---"
OUT="$(run_ws 4 --raw)"
printf '%s' "$OUT" | grep -q '^env:test status=not-deployed.*PR_is_active' \
  && ok "an open PR is not deployed anywhere past Sandbox, with the PR status as the reason" || bad "open PR wrong: $OUT"

echo "--- scenario: several linked PRs ---"
OUT="$(run_ws 5 --raw)"
[ "$(printf '%s' "$OUT" | grep -c '^pr:id=')" -eq 2 ] \
  && ok "each linked PR is reported separately" || bad "multi-PR wrong: $OUT"

echo "--- scenario: work item that does not exist ---"
OUT="$(run_ws 999 --raw)"
printf '%s' "$OUT" | grep -q '^item:status=unavailable' && printf '%s' "$OUT" | grep -q 'ado-request-failed' \
  && ok "unknown work item is reported as unavailable with the az error" || bad "missing item wrong: $OUT"

echo "--- scenario: not signed in ---"
OUT="$(FAKE_AZ_LOGGED_IN=0 run_ws 1)"; CODE=$?
printf '%s' "$OUT" | grep -q 'az login' && [ "$CODE" -ne 0 ] \
  && ok "not signed in: human output names the fix and exits non-zero" || bad "not-signed-in (human) wrong ($CODE): $OUT"
OUT="$(FAKE_AZ_LOGGED_IN=0 run_ws 1 --raw)"; CODE=$?
printf '%s' "$OUT" | grep -q '^item:reason=azure-cli-not-logged-in' && [ "$CODE" -eq 0 ] \
  && ok "not signed in: --raw reports item:reason and exits 0" || bad "not-signed-in (raw) wrong ($CODE): $OUT"

echo "--- scenario: read-only ---"
if grep -E -q '(^| )(create|update|delete|add|remove|set|queue|run|approve) ' "$FAKE_AZ_LOG" \
   || grep -q -- '--method (post|put|patch|delete)' "$FAKE_AZ_LOG"; then
  bad "az was called with a write-looking verb: $(grep -E '(create|update|delete|add|remove|queue|approve)' "$FAKE_AZ_LOG" | head -3)"
else
  ok "every az call across all scenarios was a read"
fi

echo "--- scenario: agentic-eng whereis ---"
FAKE_HOME="$(new_tmp_dir)"
OUT="$(AGENTIC_TOOLKIT_HOME="$FAKE_HOME" bash "$AGENTIC_ENG" whereis 1 2>&1)"; CODE=$?
printf '%s' "$OUT" | grep -q 'agentic-eng init' && [ "$CODE" -ne 0 ] \
  && ok "whereis fails with an actionable message before work-status is installed" || bad "pre-install wrong ($CODE): $OUT"
OUT="$(AGENTIC_TOOLKIT_HOME="$FAKE_HOME" bash "$AGENTIC_ENG" whereis --help 2>&1)"
printf '%s' "$OUT" | grep -q 'whereis <work-item-id-or-url>' \
  && ok "whereis --help prints usage without needing the skill" || bad "whereis --help wrong: $OUT"
mkdir -p "$FAKE_HOME/.kiro/skills"
cp -R "$SKILL_DIR" "$FAKE_HOME/.kiro/skills/work-status"
OUT="$(PATH="$TOOLDIR:$PATH" AGENTIC_TOOLKIT_HOME="$FAKE_HOME" bash "$AGENTIC_ENG" whereis 1 2>&1)"; CODE=$?
printf '%s' "$OUT" | grep -Eq '^  Test +deployed' && [ "$CODE" -eq 0 ] \
  && ok "whereis runs the installed skill and prints its report" || bad "whereis wrong ($CODE): $OUT"
bash "$AGENTIC_ENG" --help | grep -q 'agentic-eng whereis' \
  && ok "agentic-eng --help lists whereis" || bad "--help does not list whereis"

echo
printf 'Passed: %d  Failed: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
