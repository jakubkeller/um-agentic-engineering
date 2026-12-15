#!/usr/bin/env bash
# Repeatable smoke test for
# toolkit/skills/pbi-delivery/deliver-pbi.sh (PBI 298339).
#
# Fully offline and deterministic, and deliberately exercises the REAL
# solution-plan.sh (which itself exercises the REAL work-intake.sh and
# repo-context.sh, not a mock of deliver-pbi.sh's own glue code): a fake
# `az` CLI backed by flat-file fixtures and a fake Universal Ctags stand
# in for Azure DevOps and the one real indexer dependency, the same
# technique scripts/solution-planning-smoke-test.sh already uses. A mock
# of solution-plan.sh itself would only validate deliver-pbi.sh's glue
# against a fake of a fake, exactly the duplication PBI 298339 requires
# this skill to avoid.
#
# Usage: ./scripts/pbi-delivery-smoke-test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DELIVER="$REPO_DIR/toolkit/skills/pbi-delivery/deliver-pbi.sh"
SOLUTION_PLAN="$REPO_DIR/toolkit/skills/solution-planning/solution-plan.sh"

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

git_q() { git -c init.defaultBranch=main "$@" >/dev/null 2>&1; }

init_fixture_repo() {
  local repo="$1"
  mkdir -p "$repo"
  ( cd "$repo" && git_q init && git config user.email test@example.com && git config user.name "Smoke Test" )
}

# install_fake_az <tooldir>: same contract as
# scripts/solution-planning-smoke-test.sh's own install_fake_az, trimmed
# to what solution-plan.sh's calls into work-intake.sh actually exercise.
install_fake_az() {
  local tooldir="$1"
  cat > "$tooldir/az" <<'FAKEAZ'
#!/usr/bin/env bash
set -uo pipefail
if [ "${1:-}" = "extension" ] && [ "${2:-}" = "list" ]; then
  echo "azure-devops"
  exit 0
fi
if [ "${1:-}" = "extension" ] && [ "${2:-}" = "add" ]; then
  exit 0
fi
if [ "${1:-}" = "boards" ] && [ "${2:-}" = "work-item" ] && [ "${3:-}" = "show" ]; then
  shift 3
  id="" query="" fmt="tsv"
  while [ $# -gt 0 ]; do
    case "$1" in
      --id) id="$2"; shift 2 ;;
      --query) query="$2"; shift 2 ;;
      -o) fmt="$2"; shift 2 ;;
      --organization) shift 2 ;;
      --expand) shift 2 ;;
      *) shift ;;
    esac
  done
  dir="$FAKE_AZ_FIXTURES/$id"
  if [ ! -d "$dir" ]; then
    echo "ERROR: TF401232: Work item $id does not exist, or you do not have permissions to read it." >&2
    exit 1
  fi
  case "$query" in
    *System.TeamProject*)
      cat "$dir/header.tsv"
      ;;
    'keys(fields)')
      cat "$dir/keys.txt"
      ;;
    'relations[].{rel:rel,url:url}')
      [ -f "$dir/relations.tsv" ] && cat "$dir/relations.tsv"
      ;;
    fields.\"*\")
      field="$(printf '%s' "$query" | sed -E 's/^fields\.\"(.*)\"$/\1/')"
      [ -f "$dir/fields/$field.txt" ] && cat "$dir/fields/$field.txt"
      ;;
    *)
      echo "fake-az: unrecognized query: $query" >&2
      exit 1
      ;;
  esac
  exit 0
fi
echo "fake-az: unrecognized invocation: $*" >&2
exit 1
FAKEAZ
  chmod +x "$tooldir/az"
}

install_fake_ctags() {
  local tooldir="$1"
  cat > "$tooldir/ctags" <<'FAKECTAGS'
#!/usr/bin/env bash
if [ "$1" = "--version" ]; then echo "Universal Ctags 0.0.0 (fixture)"; exit 0; fi
filelist=""; outfile=""; prev=""
for a in "$@"; do
  [ "$prev" = "-L" ] && filelist="$a"
  [ "$prev" = "-f" ] && outfile="$a"
  prev="$a"
done
: > "$outfile"
while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -n "function" "$f" | while IFS=: read -r ln _rest; do
    name="$(sed -n "${ln}p" "$f" | sed -E 's/^function ([A-Za-z0-9_]+).*/\1/')"
    printf '%s function %s %s pattern\n' "$name" "$ln" "$f" >> "$outfile"
  done
done < "$filelist"
FAKECTAGS
  chmod +x "$tooldir/ctags"
}

# mk_pbi_fixture <id> <title> <state> <description> <acceptance-criteria>
#                [<type>]
# acceptance-criteria is one line per criterion; deliver-pbi.sh tracks
# one criterion per non-blank line of that field, same as solution-plan.sh
# gather prints it. <type> defaults to "Product Backlog Item"; pass "Bug"
# to exercise deliver-pbi.sh's fix/ branch-prefix convention.
mk_pbi_fixture() {
  local id="$1" title="$2" state="$3" desc="$4" ac="$5" type="${6:-Product Backlog Item}"
  mkdir -p "$FIXTURES/$id/fields"
  printf '%s\t%s\t%s\t%s\tNUCLEUS\tArea\\Team\tIteration 1\n' "$id" "$type" "$title" "$state" > "$FIXTURES/$id/header.tsv"
  printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n' > "$FIXTURES/$id/keys.txt"
  printf '%s' "$desc" > "$FIXTURES/$id/fields/System.Description.txt"
  printf '%s' "$ac" > "$FIXTURES/$id/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
}

# run_sp <home-dir> <args...>: the real solution-plan.sh, used to get a
# fixture item to approved/executable before deliver-pbi.sh scenarios
# begin; never deliver-pbi.sh's job to re-derive this itself.
run_sp() {
  local home="$1"; shift
  AGENTIC_TOOLKIT_HOME="$home" bash "$SOLUTION_PLAN" "$@" >/dev/null 2>&1
}

# run <home-dir> <args...>: always returns 0, sets $RUN_OUT/$RUN_EXIT.
run() {
  local home="$1"
  shift
  RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$home" bash "$DELIVER" "$@" 2>&1)"
  RUN_EXIT=$?
  return 0
}

field() { printf '%s' "$RUN_OUT" | grep "^${1}=" | head -n1 | sed "s/^${1}=//"; }
stage_field() { printf '%s' "$RUN_OUT" | grep "^stage:${1}:status=" | head -n1 | sed "s/^stage:${1}:status=//"; }
criterion_field() { printf '%s' "$RUN_OUT" | grep "^criterion:${1}:status=" | head -n1 | sed "s/^criterion:${1}:status=//"; }

# approve_plan <home> <id> <repo> <desc> <ac>: drive the real
# solution-planning happy path (gather, record, approve) so a deliver-pbi
# scenario can start from an approved, executable plan, same sequence
# SKILL.md tells an agent to follow.
approve_plan() {
  local home="$1" id="$2" repo="$3" desc="$4" ac="$5"
  mk_pbi_fixture "$id" "Delivery smoke item $id" "New" "$desc" "$ac"
  run_sp "$home" gather "$id" --repo "$repo" --org "$ORG"
  local content
  content="$(new_tmp_dir)/plan.md"
  printf '# Plan for %s\n\nAffected components: file.txt.\nSteps: 1. do it.\nRisks: none known.\nValidation: see acceptance criteria.\n' "$id" > "$content"
  run_sp "$home" record "$id" --repo "$repo" --org "$ORG" --content-file "$content"
  run_sp "$home" approve "$id" --repo "$repo" --org "$ORG"
}

ORG="https://dev.azure.com/fakeorg"

TOOLDIR="$(new_tmp_dir)"
install_fake_az "$TOOLDIR"
install_fake_ctags "$TOOLDIR"
export PATH="$TOOLDIR:$PATH"

FIXTURES="$(new_tmp_dir)"
export FAKE_AZ_FIXTURES="$FIXTURES"

AC_THREE_LINES='Given a ready ADO PBI, the workflow invokes existing capabilities.
The workflow records actual outcomes and evidence for each stage.
After a simulated interruption, it resumes safely.'

#############################################################################
echo "--- scenario 1: begin derives intake/context/planning from an approved plan, and captures 3 criteria ---"
#############################################################################
HOME1="$(new_tmp_dir)"
REPO1="$(new_tmp_dir)/repo1"
init_fixture_repo "$REPO1"
echo hello > "$REPO1/file.txt"
( cd "$REPO1" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME1" 9101 "$REPO1" "Users need X so that Y." "$AC_THREE_LINES"

run "$HOME1" begin 9101 --repo "$REPO1" --org "$ORG"
BRANCH_9101="$(field delivery:branch_name)"
if [ "$(stage_field intake)" = "complete" ] && [ "$(stage_field context)" = "complete" ] && [ "$(stage_field planning)" = "complete" ] \
   && [ "$(field delivery:next_stage)" = "implementation" ] \
   && [ "$BRANCH_9101" = "feature/9101-delivery-smoke-item-9101" ] \
   && [ "$(criterion_field 1)" = "pending" ] && [ "$(criterion_field 2)" = "pending" ] && [ "$(criterion_field 3)" = "pending" ] \
   && ! printf '%s\n' "$RUN_OUT" | grep -q '^criterion:4:'; then
  ok "scenario 1: begin reports intake/context/planning complete, next_stage=implementation, branch_name=feature/9101-..., exactly 3 criteria"
else
  bad "scenario 1: begin did not report the expected stage table: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 1b: advance implementation refuses to start before planning is complete (engineer-approved), without --force ---"
#############################################################################
mk_pbi_fixture 9109 "Needs approval first" "New" "Users need X." "One criterion."
run_sp "$HOME1" gather 9109 --repo "$REPO1" --org "$ORG"
CONTENT1B="$(new_tmp_dir)/plan.md"
printf 'Plan for 9109.\n' > "$CONTENT1B"
run_sp "$HOME1" record 9109 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT1B"
run "$HOME1" begin 9109 --repo "$REPO1" --org "$ORG"
run "$HOME1" advance 9109 --repo "$REPO1" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "planning is not complete"; then
  ok "scenario 1b: implementation refuses to begin before planning (approval) is complete"
else
  bad "scenario 1b: implementation should have refused before approval: exit=$RUN_EXIT out=$RUN_OUT"
fi
run "$HOME1" advance 9109 --repo "$REPO1" --org "$ORG" --stage implementation --outcome success --force
if [ "$RUN_EXIT" -eq 0 ] && [ "$(stage_field implementation)" = "complete" ]; then
  ok "scenario 1b: --force allows a deliberate override"
else
  bad "scenario 1b: --force should have allowed the override: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 2: advance implementation success captures real repo HEAD/branch, never the agent's own claim ---"
#############################################################################
( cd "$REPO1" && git_q checkout -b "$BRANCH_9101" )
echo change1 >> "$REPO1/file.txt"
( cd "$REPO1" && git add -A && git_q commit -m "implement 9101" )
REAL_SHA="$(cd "$REPO1" && git rev-parse HEAD)"

run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage implementation --outcome success
run "$HOME1" status 9101 --repo "$REPO1" --org "$ORG" --raw
RECORDED_SHA="$(printf '%s' "$RUN_OUT" | grep '^stage:implementation:git_sha: ' | sed 's/^stage:implementation:git_sha: //')"
RECORDED_BRANCH="$(printf '%s' "$RUN_OUT" | grep '^stage:implementation:git_branch: ' | sed 's/^stage:implementation:git_branch: //')"
if [ "$RECORDED_SHA" = "$REAL_SHA" ] && [ "$RECORDED_BRANCH" = "$BRANCH_9101" ]; then
  ok "scenario 2: implementation success records the repository's actual HEAD and branch, on the delivery's own branch"
else
  bad "scenario 2: recorded sha/branch ($RECORDED_SHA/$RECORDED_BRANCH) does not match real HEAD/branch ($REAL_SHA/$BRANCH_9101): $RUN_OUT"
fi

#############################################################################
echo "--- scenario 3: pr-creation refuses before acceptance-verification is complete, without --force ---"
#############################################################################
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/1"
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "acceptance-verification is not complete"; then
  ok "scenario 3: pr-creation refuses to run ahead of acceptance-verification"
else
  bad "scenario 3: pr-creation did not refuse: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 4: acceptance-verification only reaches complete once every criterion is verified, and a failed criterion returns it to pending ---"
#############################################################################
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage acceptance-verification --outcome success --criterion "1=verified" --criterion "2=failed"
if [ "$(stage_field acceptance-verification)" = "pending" ]; then
  ok "scenario 4a: one failed criterion returns the stage to pending, not complete"
else
  bad "scenario 4a: expected pending after a failed criterion: $RUN_OUT"
fi
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage acceptance-verification --outcome success --criterion "2=verified" --criterion "3=verified"
if [ "$(stage_field acceptance-verification)" = "complete" ]; then
  ok "scenario 4b: acceptance-verification reaches complete once all criteria are verified"
else
  bad "scenario 4b: expected complete once every criterion verified: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 5: pr-creation records success, then refuses a different PR url without --force, and accepts it with --force ---"
#############################################################################
PR_EVIDENCE_9101="$(new_tmp_dir)/pr-body.md"
printf '## Description\nImplements the change.\n\n## Related Tickets & Documents\nPBI Link: fixes work item 9101\n' > "$PR_EVIDENCE_9101"
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/1" --evidence-file "$PR_EVIDENCE_9101"
if [ "$(stage_field pr-creation)" = "complete" ] && [ "$(field delivery:readiness)" = "delivered" ]; then
  ok "scenario 5a: pr-creation success reaches complete and overall readiness=delivered"
else
  bad "scenario 5a: expected complete/delivered: $RUN_OUT"
fi
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/2" --evidence-file "$PR_EVIDENCE_9101"
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "already recorded"; then
  ok "scenario 5b: a second, different PR url is refused without --force"
else
  bad "scenario 5b: duplicate PR was not refused: exit=$RUN_EXIT out=$RUN_OUT"
fi
run "$HOME1" advance 9101 --repo "$REPO1" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/2" --evidence-file "$PR_EVIDENCE_9101" --force
if [ "$RUN_EXIT" -eq 0 ]; then
  ok "scenario 5c: --force allows a deliberate second PR url"
else
  bad "scenario 5c: --force did not allow the override: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 6: resume with nothing changed trusts every already-complete stage ---"
#############################################################################
run "$HOME1" resume 9101 --repo "$REPO1" --org "$ORG"
if [ "$(field delivery:readiness)" = "delivered" ] && [ "$(stage_field implementation)" = "complete" ] && [ "$(stage_field pr-creation)" = "complete" ]; then
  ok "scenario 6: resume with no repo changes stays delivered"
else
  bad "scenario 6: resume with nothing changed should have stayed delivered: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 7: resume after an interruption that drops the recorded implementation commit cascades stale forward ---"
#############################################################################
( cd "$REPO1" && git reset -q --hard HEAD~1 )
run "$HOME1" resume 9101 --repo "$REPO1" --org "$ORG"
if [ "$(field delivery:readiness)" = "stale" ] \
   && [ "$(stage_field implementation)" = "stale" ] \
   && [ "$(stage_field acceptance-verification)" = "stale" ] \
   && [ "$(stage_field pr-creation)" = "stale" ] \
   && [ "$(field delivery:next_stage)" = "implementation" ]; then
  ok "scenario 7: a lost implementation commit cascades stale through acceptance-verification and pr-creation"
else
  bad "scenario 7: expected a stale cascade back to next_stage=implementation: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 8: a failed stage counts toward --max-retries, and the stage blocks once exhausted; reset-stage is the only way out ---"
#############################################################################
HOME2="$(new_tmp_dir)"
REPO2="$(new_tmp_dir)/repo2"
init_fixture_repo "$REPO2"
echo hello > "$REPO2/file.txt"
( cd "$REPO2" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME2" 9102 "$REPO2" "Users need X." "One criterion."
run "$HOME2" begin 9102 --repo "$REPO2" --org "$ORG" --max-retries 2
BRANCH_9102="$(field delivery:branch_name)"
( cd "$REPO2" && git_q checkout -b "$BRANCH_9102" )
run "$HOME2" advance 9102 --repo "$REPO2" --org "$ORG" --stage implementation --outcome failure --reason "attempt 1 failed"
run "$HOME2" advance 9102 --repo "$REPO2" --org "$ORG" --stage implementation --outcome failure --reason "attempt 2 failed"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(stage_field implementation)" = "blocked" ]; then
  ok "scenario 8a: implementation blocks once --max-retries (2) is exhausted"
else
  bad "scenario 8a: expected blocked after 2 failures with --max-retries 2: exit=$RUN_EXIT out=$RUN_OUT"
fi
run "$HOME2" advance 9102 --repo "$REPO2" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "blocked"; then
  ok "scenario 8b: a blocked stage refuses a further advance"
else
  bad "scenario 8b: blocked stage should have refused: exit=$RUN_EXIT out=$RUN_OUT"
fi
run "$HOME2" reset-stage 9102 --repo "$REPO2" --org "$ORG" --stage implementation
run "$HOME2" advance 9102 --repo "$REPO2" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -eq 0 ] && [ "$(stage_field implementation)" = "complete" ]; then
  ok "scenario 8c: reset-stage clears the retry count and lets the stage succeed"
else
  bad "scenario 8c: expected success after reset-stage: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 9: an unavailable downstream capability is recorded honestly, never as a faked success ---"
#############################################################################
run "$HOME2" advance 9102 --repo "$REPO2" --org "$ORG" --stage acceptance-verification --outcome unavailable --reason "no acceptance-verification skill installed yet"
if [ "$(stage_field acceptance-verification)" = "unavailable" ] && [ "$(field delivery:readiness)" = "unavailable" ]; then
  ok "scenario 9: acceptance-verification unavailable is recorded as unavailable, not success, and surfaces in overall readiness"
else
  bad "scenario 9: expected stage and overall readiness = unavailable: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 10: begin reports intake/context/planning unavailable when solution-plan.sh cannot be found, rather than guessing ---"
#############################################################################
HOME3="$(new_tmp_dir)"
REPO3="$(new_tmp_dir)/repo3"
init_fixture_repo "$REPO3"
echo hello > "$REPO3/file.txt"
( cd "$REPO3" && git add -A && git_q commit -m "initial" )
run "$HOME3" begin 9103 --repo "$REPO3" --org "$ORG" --solution-plan-script /nonexistent/solution-plan.sh
if [ "$(stage_field intake)" = "unavailable" ] && [ "$(stage_field context)" = "unavailable" ] && [ "$(stage_field planning)" = "unavailable" ]; then
  ok "scenario 10: a missing solution-plan.sh is reported as unavailable, not a crash or a guessed pass"
else
  bad "scenario 10: expected intake/context/planning=unavailable: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 11: begin before any plan is recorded reports pending, not complete ---"
#############################################################################
run "$HOME3" begin 9104 --repo "$REPO3" --org "$ORG"
if [ "$(stage_field intake)" = "pending" ] && [ "$(stage_field planning)" = "pending" ] && [ "$(field delivery:next_stage)" = "intake" ]; then
  ok "scenario 11: begin before any plan exists reports pending, next_stage=intake"
else
  bad "scenario 11: expected pending/intake before any plan record: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 12: begin with a recorded-but-not-yet-approved plan reports planning in-progress, never complete ---"
#############################################################################
mk_pbi_fixture 9105 "Needs approval" "New" "Users need X." "One criterion."
run_sp "$HOME3" gather 9105 --repo "$REPO3" --org "$ORG"
CONTENT12="$(new_tmp_dir)/plan.md"
printf 'Plan for 9105.\n' > "$CONTENT12"
run_sp "$HOME3" record 9105 --repo "$REPO3" --org "$ORG" --content-file "$CONTENT12"
run "$HOME3" begin 9105 --repo "$REPO3" --org "$ORG"
if [ "$(stage_field intake)" = "complete" ] && [ "$(stage_field planning)" = "in-progress" ] && [ "$(field delivery:next_stage)" = "planning" ]; then
  ok "scenario 12: a recorded-but-unapproved plan reports planning in-progress"
else
  bad "scenario 12: expected planning=in-progress before approval: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 13: an approved plan that has since drifted reports planning stale, never still complete ---"
#############################################################################
HOME4="$(new_tmp_dir)"
REPO4="$(new_tmp_dir)/repo4"
init_fixture_repo "$REPO4"
echo hello > "$REPO4/file.txt"
( cd "$REPO4" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME4" 9106 "$REPO4" "Original requirement text." "One criterion."
# Drift the live item's requirement text after approval, same technique
# scripts/solution-planning-smoke-test.sh uses for its own drift scenarios.
mk_pbi_fixture 9106 "Needs approval" "New" "Changed requirement text." "One criterion."
run "$HOME4" begin 9106 --repo "$REPO4" --org "$ORG"
if [ "$(stage_field planning)" = "stale" ]; then
  ok "scenario 13: a drifted approved plan reports planning stale, not complete"
else
  bad "scenario 13: expected planning=stale after the item's requirement text changed: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 14: list reports every delivery record, filterable by --repo ---"
#############################################################################
run "$HOME1" list --repo "$REPO1"
# $REPO1 has two delivery records by this point: 9101 (scenarios 1-9) and
# 9109 (scenario 1b).
if printf '%s\n' "$RUN_OUT" | grep -q '^delivery:count=2$' \
   && printf '%s\n' "$RUN_OUT" | grep -q 'work_item_id=9101' \
   && printf '%s\n' "$RUN_OUT" | grep -q 'work_item_id=9109'; then
  ok "scenario 14: list --repo reports both delivery records for that repository"
else
  bad "scenario 14: expected delivery:count=2 (9101, 9109) for --repo $REPO1: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 15: 'work' is the single auto-detecting entry point, same behavior as begin then resume, with no need to choose between them ---"
#############################################################################
HOME5="$(new_tmp_dir)"
REPO5="$(new_tmp_dir)/repo5"
init_fixture_repo "$REPO5"
echo hello > "$REPO5/file.txt"
( cd "$REPO5" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME5" 9107 "$REPO5" "Users need X." "One criterion."

# First call: no record exists yet, same as begin.
run "$HOME5" work 9107 --repo "$REPO5" --org "$ORG"
BRANCH_9107="$(field delivery:branch_name)"
if [ "$(stage_field intake)" = "complete" ] && [ "$(stage_field planning)" = "complete" ] && [ "$(field delivery:next_stage)" = "implementation" ]; then
  ok "scenario 15a: 'work' on a never-seen item creates the record, same as begin"
else
  bad "scenario 15a: expected begin-equivalent behavior on first 'work' call: $RUN_OUT"
fi

( cd "$REPO5" && git_q checkout -b "$BRANCH_9107" )
echo change1 >> "$REPO5/file.txt"
( cd "$REPO5" && git add -A && git_q commit -m "implement 9107" )
run "$HOME5" advance 9107 --repo "$REPO5" --org "$ORG" --stage implementation --outcome success
( cd "$REPO5" && git reset -q --hard HEAD~1 )

# Second call: a record exists AND the real repo has moved since, same as resume (cascades stale).
run "$HOME5" work 9107 --repo "$REPO5" --org "$ORG"
if [ "$(field delivery:readiness)" = "stale" ] && [ "$(stage_field implementation)" = "stale" ] && [ "$(field delivery:next_stage)" = "implementation" ]; then
  ok "scenario 15b: 'work' on an existing record re-checks real Git state, same as resume"
else
  bad "scenario 15b: expected resume-equivalent staleness detection on second 'work' call: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 16: static check, deliver-pbi.sh never calls az/ctags or work-intake.sh/repo-context.sh directly ---"
#############################################################################
if grep -q 'az boards' "$DELIVER" || grep -q 'az extension' "$DELIVER" || grep -qi 'ctags' "$DELIVER"; then
  bad "scenario 16a: deliver-pbi.sh contains a literal az/ctags invocation"
else
  ok "scenario 16a: deliver-pbi.sh contains no literal az/ctags invocation"
fi
# Comments are allowed to explain (and do explain) that this script never
# calls those two directly; only a real invocation outside a comment line
# would be a violation.
if grep -v '^[[:space:]]*#' "$DELIVER" | grep -q 'work-intake\.sh\|repo-context\.sh'; then
  bad "scenario 16b: deliver-pbi.sh invokes work-intake.sh/repo-context.sh directly (should go through solution-plan.sh only)"
else
  ok "scenario 16b: deliver-pbi.sh never invokes work-intake.sh/repo-context.sh directly"
fi

#############################################################################
echo "--- scenario 17: branch_name follows the feature/fix convention from the item's own type and title ---"
#############################################################################
HOME6="$(new_tmp_dir)"
REPO6="$(new_tmp_dir)/repo6"
init_fixture_repo "$REPO6"
echo hello > "$REPO6/file.txt"
( cd "$REPO6" && git add -A && git_q commit -m "initial" )
mk_pbi_fixture 9108 "Null pointer on checkout!!" "New" "Users need X." "One criterion." "Bug"
run_sp "$HOME6" gather 9108 --repo "$REPO6" --org "$ORG"
CONTENT17="$(new_tmp_dir)/plan.md"
printf 'Plan for 9108.\n' > "$CONTENT17"
run_sp "$HOME6" record 9108 --repo "$REPO6" --org "$ORG" --content-file "$CONTENT17"
run_sp "$HOME6" approve 9108 --repo "$REPO6" --org "$ORG"
run "$HOME6" begin 9108 --repo "$REPO6" --org "$ORG"
BRANCH_9108="$(field delivery:branch_name)"
if [ "$BRANCH_9108" = "bugfix/9108-null-pointer-on-checkout" ]; then
  ok "scenario 17: a Bug-typed item gets the bugfix/ prefix, with punctuation stripped from the slug"
else
  bad "scenario 17: expected bugfix/9108-null-pointer-on-checkout, got '$BRANCH_9108': $RUN_OUT"
fi

#############################################################################
echo "--- scenario 18: advance implementation success refuses from the wrong branch, without --force ---"
#############################################################################
run "$HOME6" advance 9108 --repo "$REPO6" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "is not this delivery's own branch"; then
  ok "scenario 18a: implementation refuses success from a branch other than delivery:branch_name"
else
  bad "scenario 18a: expected a branch-mismatch refusal: exit=$RUN_EXIT out=$RUN_OUT"
fi
run "$HOME6" advance 9108 --repo "$REPO6" --org "$ORG" --stage implementation --outcome success --force
if [ "$RUN_EXIT" -eq 0 ] && [ "$(stage_field implementation)" = "complete" ]; then
  ok "scenario 18b: --force allows a deliberate override from the wrong branch"
else
  bad "scenario 18b: --force should have allowed the override: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 19: advance implementation success refuses while the repository is dirty, without --force; succeeds once committed ---"
#############################################################################
HOME7="$(new_tmp_dir)"
REPO7="$(new_tmp_dir)/repo7"
init_fixture_repo "$REPO7"
echo hello > "$REPO7/file.txt"
( cd "$REPO7" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME7" 9110 "$REPO7" "Users need X." "One criterion."
run "$HOME7" begin 9110 --repo "$REPO7" --org "$ORG"
BRANCH_9110="$(field delivery:branch_name)"
( cd "$REPO7" && git_q checkout -b "$BRANCH_9110" )
echo change1 >> "$REPO7/file.txt"

run "$HOME7" advance 9110 --repo "$REPO7" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "uncommitted changes"; then
  ok "scenario 19a: implementation refuses success while the repository is dirty, without --force"
else
  bad "scenario 19a: expected a dirty-repository refusal: exit=$RUN_EXIT out=$RUN_OUT"
fi
( cd "$REPO7" && git add -A && git_q commit -m "implement 9110" )
run "$HOME7" advance 9110 --repo "$REPO7" --org "$ORG" --stage implementation --outcome success
if [ "$RUN_EXIT" -eq 0 ] && [ "$(stage_field implementation)" = "complete" ]; then
  ok "scenario 19b: success recorded once the change is actually committed"
else
  bad "scenario 19b: expected success after committing: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
echo "--- scenario 20: auto_commit defaults to no, and --commit ratchets it to yes for the rest of this delivery ---"
#############################################################################
run "$HOME7" status 9110 --repo "$REPO7" --org "$ORG"
if [ "$(field delivery:auto_commit)" = "no" ]; then
  ok "scenario 20a: auto_commit defaults to no"
else
  bad "scenario 20a: expected auto_commit=no by default: $RUN_OUT"
fi
run "$HOME7" work 9110 --repo "$REPO7" --org "$ORG" --commit
if [ "$(field delivery:auto_commit)" = "yes" ]; then
  ok "scenario 20b: --commit sets auto_commit to yes"
else
  bad "scenario 20b: expected auto_commit=yes after --commit: $RUN_OUT"
fi
run "$HOME7" status 9110 --repo "$REPO7" --org "$ORG"
if [ "$(field delivery:auto_commit)" = "yes" ]; then
  ok "scenario 20c: auto_commit stays yes on a later call that omits --commit"
else
  bad "scenario 20c: expected auto_commit to stay yes without repeating --commit: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 21: pr-creation needs --evidence-file, and refuses unless it actually references the originating work item ---"
#############################################################################
HOME8="$(new_tmp_dir)"
REPO8="$(new_tmp_dir)/repo8"
init_fixture_repo "$REPO8"
echo hello > "$REPO8/file.txt"
( cd "$REPO8" && git add -A && git_q commit -m "initial" )
approve_plan "$HOME8" 9111 "$REPO8" "Users need X." "One criterion."
run "$HOME8" begin 9111 --repo "$REPO8" --org "$ORG"
BRANCH_9111="$(field delivery:branch_name)"
( cd "$REPO8" && git_q checkout -b "$BRANCH_9111" )
echo change1 >> "$REPO8/file.txt"
( cd "$REPO8" && git add -A && git_q commit -m "implement 9111" )
run "$HOME8" advance 9111 --repo "$REPO8" --org "$ORG" --stage implementation --outcome success
run "$HOME8" advance 9111 --repo "$REPO8" --org "$ORG" --stage acceptance-verification --outcome success --criterion "1=verified"

run "$HOME8" advance 9111 --repo "$REPO8" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/9111"
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "needs --evidence-file"; then
  ok "scenario 21a: pr-creation refuses without --evidence-file"
else
  bad "scenario 21a: expected a missing-evidence-file refusal: exit=$RUN_EXIT out=$RUN_OUT"
fi

UNLINKED_EVIDENCE="$(new_tmp_dir)/pr-body-unlinked.md"
printf '## Description\nSome unrelated change.\n' > "$UNLINKED_EVIDENCE"
run "$HOME8" advance 9111 --repo "$REPO8" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/9111" --evidence-file "$UNLINKED_EVIDENCE"
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -qi "does not reference"; then
  ok "scenario 21b: pr-creation refuses when the evidence doesn't reference the work item"
else
  bad "scenario 21b: expected a not-linked refusal: exit=$RUN_EXIT out=$RUN_OUT"
fi

LINKED_EVIDENCE="$(new_tmp_dir)/pr-body-linked.md"
printf '## Description\nImplements 9111.\n' > "$LINKED_EVIDENCE"
run "$HOME8" advance 9111 --repo "$REPO8" --org "$ORG" --stage pr-creation --outcome success --pr-url "https://example.test/pr/9111" --evidence-file "$LINKED_EVIDENCE"
if [ "$RUN_EXIT" -eq 0 ] && [ "$(stage_field pr-creation)" = "complete" ]; then
  ok "scenario 21c: pr-creation succeeds once the evidence actually references the work item"
else
  bad "scenario 21c: expected success once linked: exit=$RUN_EXIT out=$RUN_OUT"
fi

#############################################################################
printf 'pbi-delivery smoke test: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
