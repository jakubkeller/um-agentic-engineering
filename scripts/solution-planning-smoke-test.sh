#!/usr/bin/env bash
# Repeatable smoke test for
# toolkit/skills/solution-planning/solution-plan.sh (PBI 298236).
#
# Fully offline and deterministic, and deliberately exercises the REAL
# work-intake.sh and repo-context.sh (not a mock of solution-plan.sh's own
# glue code): a fake `az` CLI backed by flat-file fixtures (the same
# technique scripts/work-intake-smoke-test.sh uses) stands in for Azure
# DevOps, and a fake Universal Ctags (the same technique
# scripts/repo-context-smoke-test.sh uses) stands in for the one real
# indexer dependency. A second mock layer on top of solution-plan.sh's own
# subprocess calls would only validate glue against a fake of a fake --
# exactly the kind of duplication PBI 298236 requires this skill to avoid.
#
# Usage: ./scripts/solution-planning-smoke-test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SOLUTION_PLAN="$REPO_DIR/toolkit/skills/solution-planning/solution-plan.sh"
WORK_INTAKE="$REPO_DIR/toolkit/skills/work-intake/work-intake.sh"
REPO_CTX="$REPO_DIR/toolkit/skills/repository-context/repo-context.sh"
RUBRIC="$REPO_DIR/toolkit/skills/work-intake/rubric.conf"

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

# install_fake_az <tooldir>: trimmed to what solution-plan.sh's own calls
# into work-intake.sh actually exercise (extension list/add, boards
# work-item show --query ... -o tsv), reading fixtures from
# $FAKE_AZ_FIXTURES/<id>/. Same contract as
# scripts/work-intake-smoke-test.sh's own install_fake_az.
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

# install_fake_ctags <tooldir>: same contract and technique as
# scripts/repo-context-smoke-test.sh's own install_fake_ctags.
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
mk_pbi_fixture() {
  local id="$1" title="$2" state="$3" desc="$4" ac="$5"
  mkdir -p "$FIXTURES/$id/fields"
  printf '%s\tProduct Backlog Item\t%s\t%s\tNUCLEUS\tArea\\Team\tIteration 1\n' "$id" "$title" "$state" > "$FIXTURES/$id/header.tsv"
  printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n' > "$FIXTURES/$id/keys.txt"
  printf '%s' "$desc" > "$FIXTURES/$id/fields/System.Description.txt"
  printf '%s' "$ac" > "$FIXTURES/$id/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
}

# run <home-dir> <args...> -- always returns 0, sets $RUN_OUT/$RUN_EXIT.
run() {
  local home="$1"
  shift
  RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$home" bash "$SOLUTION_PLAN" "$@" 2>&1)"
  RUN_EXIT=$?
  return 0
}

plan_field() { printf '%s' "$RUN_OUT" | grep "^plan:${1}=" | head -n1 | sed "s/^plan:${1}=//"; }

ORG="https://dev.azure.com/fakeorg"

TOOLDIR="$(new_tmp_dir)"
install_fake_az "$TOOLDIR"
install_fake_ctags "$TOOLDIR"
export PATH="$TOOLDIR:$PATH"

FIXTURES="$(new_tmp_dir)"
export FAKE_AZ_FIXTURES="$FIXTURES"

HOME_MAIN="$(new_tmp_dir)"

REPO1="$(new_tmp_dir)/repo1"
init_fixture_repo "$REPO1"
cat > "$REPO1/lib.sh" <<'EOF'
#!/usr/bin/env bash
function calculate_total() {
  echo "total"
}
EOF
( cd "$REPO1" && git add -A && git_q commit -m "initial" )

# REPO2: a consumer fixture for the cross-repo (PBI 298238) scenarios below.
# References calculate_total (defined in REPO1) so repo-context.sh relate
# reports rel:status=supported for that symbol, and never_called_anywhere
# isn't referenced anywhere so relate reports rel:status=unknown for it.
REPO2="$(new_tmp_dir)/repo2"
init_fixture_repo "$REPO2"
cat > "$REPO2/client.sh" <<'EOF'
#!/usr/bin/env bash
calculate_total
EOF
( cd "$REPO2" && git add -A && git_q commit -m "initial" )
# repo-context.sh resolves repo roots via `git rev-parse --show-toplevel`,
# which resolves symlinks (e.g. macOS's /var is a symlink to /private/var); solution-plan.sh
# then stores/prints that resolved form, not the raw $REPO2 path built above.
# Comparisons below must use this resolved form, same as $REPO1 implicitly
# already matches because the existing scenarios never string-compare it.
REPO2_RESOLVED="$(cd "$REPO2" && git rev-parse --show-toplevel)"

#############################################################################
echo "--- scenario 1: happy path (gather, then record, then approve, then show executable=yes) ---"
#############################################################################
mk_pbi_fixture 9001 "Do the thing" "New" "Users need X so that Y." "The report must be accurate."

run "$HOME_MAIN" gather 9001 --repo "$REPO1" --org "$ORG"
if [ "$RUN_EXIT" -eq 0 ] && [ -n "$(plan_field requirement_hash)" ]; then
  ok "scenario 1: gather reports a requirement_hash"
else
  bad "scenario 1: gather failed: $RUN_OUT"
fi

CONTENT1="$(new_tmp_dir)/plan.md"
printf '# Plan for 9001\n\nAffected components: lib.sh.\nSteps: 1. do it.\nRisks: none known.\nValidation: run the smoke test.\n' > "$CONTENT1"
run "$HOME_MAIN" record 9001 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT1"
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field status)" = "recorded" ] && [ "$(plan_field approval_status)" = "pending" ]; then
  ok "scenario 1: record reports recorded/pending"
else
  bad "scenario 1: record did not report recorded/pending: $RUN_OUT"
fi

run "$HOME_MAIN" approve 9001 --repo "$REPO1" --org "$ORG"
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "approved" ]; then
  ok "scenario 1: approve reports approved"
else
  bad "scenario 1: approve did not report approved: $RUN_OUT"
fi

run "$HOME_MAIN" show 9001 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field comparison)" = "unchanged" ] && [ "$(plan_field executable)" = "yes" ]; then
  ok "scenario 1: show reports unchanged/executable=yes"
else
  bad "scenario 1: show did not report unchanged/executable=yes: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 2: gather --symbol returns a confirmed repository-context result ---"
#############################################################################
mk_pbi_fixture 9002 "Needs calculate_total" "New" "Fix calculate_total." "It must return the right total."

run "$HOME_MAIN" gather 9002 --repo "$REPO1" --org "$ORG" --symbol calculate_total
if printf '%s\n' "$RUN_OUT" | grep -q '^>>>REPO-CONTEXT symbol=calculate_total>>>$' \
   && printf '%s\n' "$RUN_OUT" | grep -q '^RESULT symbol=calculate_total .*confidence=confirmed$'; then
  ok "scenario 2: gather --symbol reports a confirmed RESULT"
else
  bad "scenario 2: gather --symbol did not report a confirmed RESULT: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 3: reject leaves executable=no even though nothing changed ---"
#############################################################################
mk_pbi_fixture 9003 "Rejected plan" "New" "Users need X." "AC text."
CONTENT3="$(new_tmp_dir)/plan.md"
printf 'Plan for 9003.\n' > "$CONTENT3"
run "$HOME_MAIN" record 9003 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT3"
run "$HOME_MAIN" reject 9003 --repo "$REPO1" --org "$ORG"
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "rejected" ]; then
  ok "scenario 3: reject reports rejected"
else
  bad "scenario 3: reject did not report rejected: $RUN_OUT"
fi
run "$HOME_MAIN" show 9003 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field comparison)" = "unchanged" ] && [ "$(plan_field executable)" = "no" ]; then
  ok "scenario 3: show on a rejected plan reports executable=no"
else
  bad "scenario 3: show on a rejected plan did not report executable=no: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 4: show on a never-recorded ref/repo pair reports not_found ---"
#############################################################################
run "$HOME_MAIN" show 9004 --repo "$REPO1" --org "$ORG"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field status)" = "not_found" ]; then
  ok "scenario 4: show on a never-recorded plan reports not_found"
else
  bad "scenario 4: show on a never-recorded plan did not report not_found: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 5: drift in requirement text only ---"
#############################################################################
mk_pbi_fixture 9005 "Drift on requirements" "New" "Original description text." "Original AC text."
CONTENT5="$(new_tmp_dir)/plan.md"
printf 'Plan for 9005.\n' > "$CONTENT5"
run "$HOME_MAIN" record 9005 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT5"
run "$HOME_MAIN" approve 9005 --repo "$REPO1" --org "$ORG"
printf 'Changed description text.' > "$FIXTURES/9005/fields/System.Description.txt"
run "$HOME_MAIN" show 9005 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field changed_requirement_text)" = "yes" ] \
   && [ "$(plan_field changed_item_state)" = "no" ] \
   && [ "$(plan_field changed_repo_head)" = "no" ] \
   && [ "$(plan_field executable)" = "no" ]; then
  ok "scenario 5: show reports requirement-text-only drift"
else
  bad "scenario 5: show did not report requirement-text-only drift: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 6: drift in item state only ---"
#############################################################################
mk_pbi_fixture 9006 "Drift on state" "New" "Some description." "Some AC."
CONTENT6="$(new_tmp_dir)/plan.md"
printf 'Plan for 9006.\n' > "$CONTENT6"
run "$HOME_MAIN" record 9006 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT6"
run "$HOME_MAIN" approve 9006 --repo "$REPO1" --org "$ORG"
sed -i.bak 's/^9006\tProduct Backlog Item\tDrift on state\tNew\t/9006\tProduct Backlog Item\tDrift on state\tActive\t/' "$FIXTURES/9006/header.tsv"
rm -f "$FIXTURES/9006/header.tsv.bak"
run "$HOME_MAIN" show 9006 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field changed_item_state)" = "yes" ] \
   && [ "$(plan_field changed_requirement_text)" = "no" ] \
   && [ "$(plan_field changed_repo_head)" = "no" ] \
   && [ "$(plan_field current_item_state)" = "Active" ]; then
  ok "scenario 6: show reports item-state-only drift"
else
  bad "scenario 6: show did not report item-state-only drift: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 7+8: drift in repo head, then reapproval via record+approve again ---"
#############################################################################
mk_pbi_fixture 9007 "Drift on repo head" "New" "Some description." "Some AC."
CONTENT7="$(new_tmp_dir)/plan.md"
printf 'Plan for 9007.\n' > "$CONTENT7"
run "$HOME_MAIN" record 9007 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT7"
run "$HOME_MAIN" approve 9007 --repo "$REPO1" --org "$ORG"
( cd "$REPO1" && echo "# bump for drift test" >> lib.sh && git add -A && git_q commit -m "bump for drift test" )
run "$HOME_MAIN" show 9007 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field changed_repo_head)" = "yes" ] \
   && [ "$(plan_field changed_requirement_text)" = "no" ] \
   && [ "$(plan_field changed_item_state)" = "no" ] \
   && [ "$(plan_field executable)" = "no" ]; then
  ok "scenario 7: show reports repo-head-only drift"
else
  bad "scenario 7: show did not report repo-head-only drift: $RUN_OUT"
fi

run "$HOME_MAIN" record 9007 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT7"
run "$HOME_MAIN" approve 9007 --repo "$REPO1" --org "$ORG"
run "$HOME_MAIN" show 9007 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field comparison)" = "unchanged" ] && [ "$(plan_field executable)" = "yes" ]; then
  ok "scenario 8: re-record + re-approve recovers executable=yes after drift"
else
  bad "scenario 8: re-record + re-approve did not recover executable=yes: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 9: recording again always resets status to pending ---"
#############################################################################
mk_pbi_fixture 9009 "Reset to pending" "New" "Some description." "Some AC."
CONTENT9="$(new_tmp_dir)/plan.md"
printf 'Plan for 9009, version 1.\n' > "$CONTENT9"
run "$HOME_MAIN" record 9009 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT9"
run "$HOME_MAIN" approve 9009 --repo "$REPO1" --org "$ORG"
printf 'Plan for 9009, version 2.\n' > "$CONTENT9"
run "$HOME_MAIN" record 9009 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT9"
if [ "$(plan_field approval_status)" = "pending" ]; then
  ok "scenario 9: record after a prior approval resets status to pending"
else
  bad "scenario 9: record after a prior approval did not reset status to pending: $RUN_OUT"
fi
run "$HOME_MAIN" show 9009 --repo "$REPO1" --org "$ORG"
if printf '%s\n' "$RUN_OUT" | grep -q 'Plan for 9009, version 2.' && [ "$(plan_field approval_status)" = "pending" ]; then
  ok "scenario 9: show reflects the revised narrative and pending status"
else
  bad "scenario 9: show did not reflect the revised narrative/pending status: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 10: list enumerates stored records ---"
#############################################################################
run "$HOME_MAIN" list --repo "$REPO1"
if printf '%s\n' "$RUN_OUT" | grep -q 'work_item_id=9001 .*status=approved' \
   && printf '%s\n' "$RUN_OUT" | grep -q 'work_item_id=9003 .*status=rejected' \
   && printf '%s\n' "$RUN_OUT" | grep -qE '^plan:count=[0-9]+$'; then
  ok "scenario 10: list reports known records with correct status and a count"
else
  bad "scenario 10: list did not report expected records: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 14: item:status=unavailable is relayed and the store stays untouched ---"
#############################################################################
CONTENT14="$(new_tmp_dir)/plan.md"
printf 'Plan for a non-existent item.\n' > "$CONTENT14"
run "$HOME_MAIN" record 9099 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT14"
if [ "$RUN_EXIT" -ne 0 ] && printf '%s\n' "$RUN_OUT" | grep -q '^item:status=unavailable$'; then
  ok "scenario 14: record relays item:status=unavailable for a non-existent work item"
else
  bad "scenario 14: record did not relay item:status=unavailable: $RUN_OUT"
fi
run "$HOME_MAIN" show 9099 --repo "$REPO1" --org "$ORG"
if [ "$(plan_field status)" = "not_found" ]; then
  ok "scenario 14: store was never created for the failed record attempt"
else
  bad "scenario 14: store was unexpectedly created despite the failed record attempt: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 15: a missing or empty --content-file is refused ---"
#############################################################################
run "$HOME_MAIN" record 9015 --repo "$REPO1" --org "$ORG" --content-file "$(new_tmp_dir)/does-not-exist.md"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field status)" = "rejected-input" ] && [ "$(plan_field reason)" = "content-file-missing-or-empty" ]; then
  ok "scenario 15: record refuses a missing --content-file"
else
  bad "scenario 15: record did not refuse a missing --content-file: $RUN_OUT"
fi
EMPTY15="$(new_tmp_dir)/empty.md"
: > "$EMPTY15"
run "$HOME_MAIN" record 9015 --repo "$REPO1" --org "$ORG" --content-file "$EMPTY15"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field reason)" = "content-file-missing-or-empty" ]; then
  ok "scenario 15: record refuses an empty --content-file"
else
  bad "scenario 15: record did not refuse an empty --content-file: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 16: approve/reject need neither az nor an indexer on PATH ---"
#############################################################################
mk_pbi_fixture 9016 "Offline approve" "New" "Some description." "Some AC."
CONTENT16="$(new_tmp_dir)/plan.md"
printf 'Plan for 9016.\n' > "$CONTENT16"
run "$HOME_MAIN" record 9016 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT16"
REAL_GIT_DIR="$(dirname "$(command -v git)")"
REAL_BASH_DIR="$(dirname "$(command -v bash)")"
NO_FAKE_PATH="$REAL_GIT_DIR:$REAL_BASH_DIR"
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME_MAIN" PATH="$NO_FAKE_PATH" bash "$SOLUTION_PLAN" approve 9016 --repo "$REPO1" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "approved" ]; then
  ok "scenario 16: approve works with no fake az/ctags on PATH"
else
  bad "scenario 16: approve failed without fake az/ctags on PATH: $RUN_OUT"
fi
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME_MAIN" PATH="$NO_FAKE_PATH" bash "$SOLUTION_PLAN" reject 9016 --repo "$REPO1" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "rejected" ]; then
  ok "scenario 16: reject works with no fake az/ctags on PATH"
else
  bad "scenario 16: reject failed without fake az/ctags on PATH: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 11: sibling auto-discovery from a copied ~/.kiro/skills/-shaped tree ---"
#############################################################################
KIRO_SIM="$(new_tmp_dir)/.kiro/skills"
mkdir -p "$KIRO_SIM/solution-planning" "$KIRO_SIM/work-intake" "$KIRO_SIM/repository-context"
cp "$SOLUTION_PLAN" "$KIRO_SIM/solution-planning/solution-plan.sh"
cp "$WORK_INTAKE" "$KIRO_SIM/work-intake/work-intake.sh"
cp "$RUBRIC" "$KIRO_SIM/work-intake/rubric.conf"
cp "$REPO_CTX" "$KIRO_SIM/repository-context/repo-context.sh"
mk_pbi_fixture 9011 "Sibling discovery" "New" "Some description." "Some AC."
HOME11="$(new_tmp_dir)"
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME11" bash "$KIRO_SIM/solution-planning/solution-plan.sh" gather 9011 --repo "$REPO1" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ -n "$(plan_field requirement_hash)" ]; then
  ok "scenario 11: sibling auto-discovery works from a copied ~/.kiro/skills/ tree"
else
  bad "scenario 11: sibling auto-discovery failed from a copied ~/.kiro/skills/ tree: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 12: a missing sibling script with no override is reported specifically ---"
#############################################################################
ISOLATED="$(new_tmp_dir)/isolated"
mkdir -p "$ISOLATED"
cp "$SOLUTION_PLAN" "$ISOLATED/solution-plan.sh"
HOME12="$(new_tmp_dir)"
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME12" bash "$ISOLATED/solution-plan.sh" gather 9011 --repo "$REPO1" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field reason)" = "work-intake-script-not-found" ]; then
  ok "scenario 12: missing work-intake.sh sibling reported as work-intake-script-not-found"
else
  bad "scenario 12: missing work-intake.sh sibling not reported correctly: $RUN_OUT"
fi

HOME12B="$(new_tmp_dir)"
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME12B" bash "$ISOLATED/solution-plan.sh" gather 9011 --repo "$REPO1" --org "$ORG" --work-intake-script "$WORK_INTAKE" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field reason)" = "repo-context-script-not-found" ]; then
  ok "scenario 12: missing repo-context.sh sibling reported as repo-context-script-not-found"
else
  bad "scenario 12: missing repo-context.sh sibling not reported correctly: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 13: explicit script overrides work with no sibling present at all ---"
#############################################################################
HOME13="$(new_tmp_dir)"
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME13" bash "$ISOLATED/solution-plan.sh" gather 9011 --repo "$REPO1" --org "$ORG" \
  --work-intake-script "$WORK_INTAKE" --repo-context-script "$REPO_CTX" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ -n "$(plan_field requirement_hash)" ]; then
  ok "scenario 13: explicit script overrides work with no sibling present"
else
  bad "scenario 13: explicit script overrides failed with no sibling present: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 17: static check -- no direct az/ctags invocation anywhere ---"
#############################################################################
if grep -q 'az boards' "$SOLUTION_PLAN" || grep -q 'az extension' "$SOLUTION_PLAN"; then
  bad "scenario 17: solution-plan.sh contains a literal az boards/az extension invocation"
else
  ok "scenario 17: solution-plan.sh contains no literal az boards/az extension invocation"
fi
if grep -qi 'ctags' "$SOLUTION_PLAN"; then
  bad "scenario 17: solution-plan.sh contains a direct ctags reference"
else
  ok "scenario 17: solution-plan.sh contains no direct ctags reference"
fi

#############################################################################
echo "--- scenario 18: gather --consumer-repo reports a verified cross-repo relationship (PBI 298238) ---"
#############################################################################
mk_pbi_fixture 9018 "Cross-repo change" "New" "Provider change used by a consumer." "Both sides must agree."
run "$HOME_MAIN" gather 9018 --repo "$REPO1" --consumer-repo "$REPO2" --symbol calculate_total --org "$ORG"
if [ "$RUN_EXIT" -eq 0 ] \
   && printf '%s\n' "$RUN_OUT" | grep -q '^>>>CONSUMER-REPO-STATUS>>>$' \
   && printf '%s\n' "$RUN_OUT" | grep -q "^ctx:repo_root=$REPO2_RESOLVED\$" \
   && printf '%s\n' "$RUN_OUT" | grep -q '^>>>REPO-RELATION symbol=calculate_total>>>$' \
   && printf '%s\n' "$RUN_OUT" | grep -q '^rel:status=supported$' \
   && printf '%s\n' "$RUN_OUT" | grep -q '^PROVIDER symbol=calculate_total .*confidence=confirmed$' \
   && printf '%s\n' "$RUN_OUT" | grep -q '^CONSUMER symbol=calculate_total .*confidence=inferred$'; then
  ok "scenario 18: gather --consumer-repo reports rel:status=supported with both sides' evidence"
else
  bad "scenario 18: gather --consumer-repo did not report a verified relationship: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 19: gather --consumer-repo on an absent symbol reports unknown, not a failure ---"
#############################################################################
run "$HOME_MAIN" gather 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG" \
  --symbol calculate_total --symbol never_called_anywhere
if [ "$RUN_EXIT" -eq 0 ] && printf '%s\n' "$RUN_OUT" | grep -q '^rel:status=unknown$'; then
  ok "scenario 19: gather --consumer-repo reports rel:status=unknown for an absent symbol without failing"
else
  bad "scenario 19: gather --consumer-repo did not report unknown/exit 0 for an absent symbol: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 20: gather --consumer-repo pointing nowhere is reported distinctly ---"
#############################################################################
run "$HOME_MAIN" gather 9018 --repo "$REPO1" --consumer-repo "$(new_tmp_dir)/does-not-exist" --org "$ORG"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field reason)" = "consumer-repo-unavailable" ]; then
  ok "scenario 20: gather reports consumer-repo-unavailable for a bad --consumer-repo"
else
  bad "scenario 20: gather did not report consumer-repo-unavailable: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 21: --consumer-repo same as --repo is rejected before any relate call ---"
#############################################################################
run "$HOME_MAIN" gather 9018 --repo "$REPO1" --consumer-repo "$REPO1" --org "$ORG"
if [ "$RUN_EXIT" -ne 0 ] && [ "$(plan_field reason)" = "consumer-repo-same-as-provider-repo" ]; then
  ok "scenario 21: gather rejects a --consumer-repo identical to --repo"
else
  bad "scenario 21: gather did not reject a self-referential consumer repo: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 22: record/show --consumer-repo stores and reports the consumer repo root ---"
#############################################################################
CONTENT22="$(new_tmp_dir)/plan.md"
printf '# Cross-repo plan for 9018\n\nProvider: lib.sh. Consumer: client.sh.\n' > "$CONTENT22"
run "$HOME_MAIN" record 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG" --content-file "$CONTENT22"
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field consumer_repo_root)" = "$REPO2_RESOLVED" ]; then
  ok "scenario 22: record --consumer-repo reports plan:consumer_repo_root"
else
  bad "scenario 22: record --consumer-repo did not report plan:consumer_repo_root: $RUN_OUT"
fi
run "$HOME_MAIN" show 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"
if [ "$(plan_field consumer_repo_root)" = "$REPO2_RESOLVED" ] && [ -n "$(plan_field current_consumer_repo_head)" ]; then
  ok "scenario 22: show --consumer-repo reports the stored and current consumer repo head"
else
  bad "scenario 22: show --consumer-repo did not report consumer repo facts: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 23: single-repo and cross-repo plans for the same item+provider are separate records ---"
#############################################################################
CONTENT23="$(new_tmp_dir)/plan.md"
printf 'Single-repo plan for 9018.\n' > "$CONTENT23"
run "$HOME_MAIN" record 9018 --repo "$REPO1" --org "$ORG" --content-file "$CONTENT23"
run "$HOME_MAIN" list --repo "$REPO1"
if printf '%s\n' "$RUN_OUT" | grep -q 'work_item_id=9018 .*consumer_repo_root=none' \
   && printf '%s\n' "$RUN_OUT" | grep -q "work_item_id=9018 .*consumer_repo_root=$REPO2_RESOLVED"; then
  ok "scenario 23: list shows distinct single-repo and cross-repo records for the same item+provider"
else
  bad "scenario 23: list did not show two distinct records for the same item+provider: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 24: approve/reject --consumer-repo stay fully offline and carry the field forward ---"
#############################################################################
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME_MAIN" PATH="$NO_FAKE_PATH" bash "$SOLUTION_PLAN" approve 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "approved" ] && [ -n "$(plan_field approved_consumer_repo_head)" ]; then
  ok "scenario 24: approve --consumer-repo works offline and reports approved_consumer_repo_head"
else
  bad "scenario 24: approve --consumer-repo failed offline or lost the consumer head: $RUN_OUT"
fi
RUN_OUT="$(AGENTIC_TOOLKIT_HOME="$HOME_MAIN" PATH="$NO_FAKE_PATH" bash "$SOLUTION_PLAN" reject 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG" 2>&1)"
RUN_EXIT=$?
if [ "$RUN_EXIT" -eq 0 ] && [ "$(plan_field approval_status)" = "rejected" ]; then
  ok "scenario 24: reject --consumer-repo works offline"
else
  bad "scenario 24: reject --consumer-repo failed offline: $RUN_OUT"
fi
run "$HOME_MAIN" show 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"
if [ -n "$(plan_field approved_at)" ]; then
  ok "scenario 24: a rejected cross-repo plan still carries its prior approved_* history forward"
else
  bad "scenario 24: a rejected cross-repo plan lost its prior approved_* history: $RUN_OUT"
fi
run "$HOME_MAIN" approve 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"

#############################################################################
echo "--- scenario 25: cross-repo drift isolated to the consumer repo ---"
#############################################################################
( cd "$REPO2" && echo "# bump for cross-repo drift test" >> client.sh && git add -A && git_q commit -m "bump consumer" )
run "$HOME_MAIN" show 9018 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"
if [ "$(plan_field changed_consumer_repo_head)" = "yes" ] \
   && [ "$(plan_field changed_repo_head)" = "no" ] \
   && [ "$(plan_field comparison)" = "changed" ] \
   && [ "$(plan_field executable)" = "no" ]; then
  ok "scenario 25: show reports consumer-repo-only drift"
else
  bad "scenario 25: show did not report consumer-repo-only drift: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 26: full cross-repo happy path reaches executable=yes ---"
#############################################################################
mk_pbi_fixture 9026 "Clean cross-repo change" "New" "Provider change used by a consumer." "Both sides must agree."
CONTENT26="$(new_tmp_dir)/plan.md"
printf '# Cross-repo plan for 9026\n' > "$CONTENT26"
run "$HOME_MAIN" record 9026 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG" --content-file "$CONTENT26"
run "$HOME_MAIN" approve 9026 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"
run "$HOME_MAIN" show 9026 --repo "$REPO1" --consumer-repo "$REPO2" --org "$ORG"
if [ "$(plan_field comparison)" = "unchanged" ] && [ "$(plan_field executable)" = "yes" ]; then
  ok "scenario 26: full cross-repo happy path reaches executable=yes"
else
  bad "scenario 26: full cross-repo happy path did not reach executable=yes: $RUN_OUT"
fi

#############################################################################
echo "--- scenario 27: static check still clean after the cross-repo diff ---"
#############################################################################
if grep -q 'az boards' "$SOLUTION_PLAN" || grep -q 'az extension' "$SOLUTION_PLAN"; then
  bad "scenario 27: solution-plan.sh contains a literal az boards/az extension invocation"
else
  ok "scenario 27: solution-plan.sh contains no literal az boards/az extension invocation"
fi
if grep -qi 'ctags' "$SOLUTION_PLAN"; then
  bad "scenario 27: solution-plan.sh contains a direct ctags reference"
else
  ok "scenario 27: solution-plan.sh contains no direct ctags reference"
fi

#############################################################################
printf 'solution-planning smoke test: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
