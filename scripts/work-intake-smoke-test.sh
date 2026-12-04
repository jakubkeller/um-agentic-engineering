#!/usr/bin/env bash
# Repeatable smoke test for
# toolkit/skills/work-intake/work-intake.sh (PBI 297921).
#
# Fully offline and deterministic: the real `az` CLI is never used.
# Instead, every scenario runs against a small fake `az` written to a
# throwaway PATH, backed by flat-file fixtures under a throwaway
# directory tree ($FAKE_AZ_FIXTURES/<id>/header.tsv, keys.txt,
# relations.tsv, fields/<Field>.txt), enough to drive work-intake.sh's
# real JMESPath --query strings and -o tsv parsing exactly as the real
# `az boards work-item show` would, without a live Azure DevOps
# connection. This is the same technique
# scripts/repo-context-smoke-test.sh uses for Universal Ctags
# (install_fake_ctags): a deterministic stand-in for the one genuinely
# external dependency, not a mock of work-intake.sh's own logic.
#
# Usage: ./scripts/work-intake-smoke-test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_INTAKE="$REPO_DIR/toolkit/skills/work-intake/work-intake.sh"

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

# install_fake_az <tooldir>: a fake `az` understanding only the
# invocations work-intake.sh actually makes (extension list/add,
# boards work-item show --query ... -o tsv), reading fixtures from
# $FAKE_AZ_FIXTURES/<id>/.
install_fake_az() {
  local tooldir="$1"
  cat > "$tooldir/az" <<'FAKEAZ'
#!/usr/bin/env bash
set -uo pipefail
if [ "${1:-}" = "extension" ] && [ "${2:-}" = "list" ]; then
  if [ -n "${FAKE_AZ_EXT_STATE:-}" ] && [ -f "$FAKE_AZ_EXT_STATE/added" ]; then
    echo "azure-devops"
  elif [ "${FAKE_AZ_EXT_PRESENT:-0}" = "1" ]; then
    echo "azure-devops"
  fi
  exit 0
fi
if [ "${1:-}" = "extension" ] && [ "${2:-}" = "add" ]; then
  if [ "${FAKE_AZ_EXT_ADD_FAILS:-0}" = "1" ]; then
    echo "fake-az: extension add failed" >&2
    exit 1
  fi
  [ -n "${FAKE_AZ_EXT_STATE:-}" ] && : > "$FAKE_AZ_EXT_STATE/added"
  exit 0
fi
if [ "${1:-}" = "boards" ] && [ "${2:-}" = "work-item" ] && [ "${3:-}" = "show" ]; then
  if [ "${FAKE_AZ_NOT_LOGGED_IN:-0}" = "1" ]; then
    echo "ERROR: Please run 'az login' to setup account." >&2
    exit 1
  fi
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
    *System.WorkItemType*)
      awk -F'\t' '{print $2"\t"$3"\t"$4}' "$dir/header.tsv"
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

# run <fixtures-dir> <args...> -- always returns 0, sets $RUN_OUT/$RUN_EXIT.
run() {
  local fixtures="$1"
  shift
  RUN_OUT="$(FAKE_AZ_FIXTURES="$fixtures" bash "$WORK_INTAKE" "$@" 2>&1)"
  RUN_EXIT=$?
  return 0
}

item_field() {
  printf '%s' "$RUN_OUT" | grep "^item:${1}=" | head -n1 | sed "s/^item:${1}=//"
}

TOOLDIR="$(new_tmp_dir)"
install_fake_az "$TOOLDIR"
export PATH="$TOOLDIR:$PATH"
export FAKE_AZ_EXT_PRESENT=1

FIXTURES="$(new_tmp_dir)"

#############################################################################
echo "--- fixture: 5001 Product Backlog Item, every criterion satisfied, accessible Parent ---"
#############################################################################
mkdir -p "$FIXTURES/5001/fields"
printf '5001\tProduct Backlog Item\tDo the thing\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5001/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n' > "$FIXTURES/5001/keys.txt"
printf '<p>Users need X &amp; Y so that Z.</p>' > "$FIXTURES/5001/fields/System.Description.txt"
printf 'Given/When/Then...' > "$FIXTURES/5001/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
printf 'System.LinkTypes.Hierarchy-Reverse\thttps://dev.azure.com/org/_apis/wit/workItems/4999\n' > "$FIXTURES/5001/relations.tsv"
mkdir -p "$FIXTURES/4999"
printf '4999\tFeature\tParent feature\tActive\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/4999/header.tsv"

#############################################################################
echo "--- fixture: 6001 Bug, Environment field missing from schema, inaccessible Predecessor ---"
#############################################################################
mkdir -p "$FIXTURES/6001/fields"
printf '6001\tBug\tCrash on save\tActive\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/6001/header.tsv"
printf 'System.Title\nMicrosoft.VSTS.TCM.ReproSteps\n' > "$FIXTURES/6001/keys.txt"
printf '1. Open doc 2. Click save 3. App crashes. Expected: saves. Actual: crash.' > "$FIXTURES/6001/fields/Microsoft.VSTS.TCM.ReproSteps.txt"
printf 'System.LinkTypes.Dependency-Reverse\thttps://dev.azure.com/org/_apis/wit/workItems/6000\n' > "$FIXTURES/6001/relations.tsv"
# 6000 has no fixture directory at all, so it's inaccessible

#############################################################################
echo "--- fixture: 7001 Task, empty Description, zero links ---"
#############################################################################
mkdir -p "$FIXTURES/7001/fields"
printf '7001\tTask\tWire up config\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/7001/header.tsv"
printf 'System.Title\nSystem.Description\n' > "$FIXTURES/7001/keys.txt"
printf '' > "$FIXTURES/7001/fields/System.Description.txt"

#############################################################################
echo "--- fixture: 8001 unsupported type ('Issue') ---"
#############################################################################
mkdir -p "$FIXTURES/8001"
printf '8001\tIssue\tSome issue\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/8001/header.tsv"
printf 'System.Title\n' > "$FIXTURES/8001/keys.txt"

#############################################################################
echo "--- fixtures: 5010-5014 PBI QA Effort states (PBI 297924) ---"
#############################################################################
QA_FIELD="Custom.QAEffort"
TEST_RUBRIC="$(new_tmp_dir)/rubric.conf"
sed "s#^QA_EFFORT_FIELD|Product Backlog Item|-\$#QA_EFFORT_FIELD|Product Backlog Item|$QA_FIELD#" \
  "$REPO_DIR/toolkit/skills/work-intake/rubric.conf" > "$TEST_RUBRIC"
grep -q "^QA_EFFORT_FIELD|Product Backlog Item|$QA_FIELD\$" "$TEST_RUBRIC" \
  || { echo "FATAL: could not build a test rubric with QA_EFFORT_FIELD overridden" >&2; exit 1; }

# 5010: QA Effort positive, Acceptance Criteria present but not Gherkin-shaped.
mkdir -p "$FIXTURES/5010/fields"
printf '5010\tProduct Backlog Item\tPositive QA Effort, prose AC\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5010/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n%s\n' "$QA_FIELD" > "$FIXTURES/5010/keys.txt"
printf 'Users need X so that Y.' > "$FIXTURES/5010/fields/System.Description.txt"
printf 'The report must be accurate and complete.' > "$FIXTURES/5010/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
printf '5' > "$FIXTURES/5010/fields/$QA_FIELD.txt"

# 5011: QA Effort positive, Acceptance Criteria already Gherkin-shaped.
mkdir -p "$FIXTURES/5011/fields"
printf '5011\tProduct Backlog Item\tPositive QA Effort, Gherkin AC\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5011/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n%s\n' "$QA_FIELD" > "$FIXTURES/5011/keys.txt"
printf 'Users need X so that Y.' > "$FIXTURES/5011/fields/System.Description.txt"
printf 'Given a saved report, When the user opens it, Then the totals match the source data.' > "$FIXTURES/5011/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
printf '3' > "$FIXTURES/5011/fields/$QA_FIELD.txt"

# 5012: QA Effort zero, Acceptance Criteria present but not Gherkin-shaped (must not be flagged).
mkdir -p "$FIXTURES/5012/fields"
printf '5012\tProduct Backlog Item\tZero QA Effort, prose AC\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5012/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n%s\n' "$QA_FIELD" > "$FIXTURES/5012/keys.txt"
printf 'Users need X so that Y.' > "$FIXTURES/5012/fields/System.Description.txt"
printf 'The report must be accurate and complete.' > "$FIXTURES/5012/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
printf '0' > "$FIXTURES/5012/fields/$QA_FIELD.txt"

# 5013: QA Effort field present but not a plain number ("TBD").
mkdir -p "$FIXTURES/5013/fields"
printf '5013\tProduct Backlog Item\tInvalid QA Effort\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5013/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n%s\n' "$QA_FIELD" > "$FIXTURES/5013/keys.txt"
printf 'Users need X so that Y.' > "$FIXTURES/5013/fields/System.Description.txt"
printf 'Given/When/Then...' > "$FIXTURES/5013/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"
printf 'TBD' > "$FIXTURES/5013/fields/$QA_FIELD.txt"

# 5014: QA Effort field not present on the item at all (missing).
mkdir -p "$FIXTURES/5014/fields"
printf '5014\tProduct Backlog Item\tMissing QA Effort\tNew\tNUCLEUS\tArea\\Team\tIteration 1\n' > "$FIXTURES/5014/header.tsv"
printf 'System.Title\nSystem.Description\nMicrosoft.VSTS.Common.AcceptanceCriteria\n' > "$FIXTURES/5014/keys.txt"
printf 'Users need X so that Y.' > "$FIXTURES/5014/fields/System.Description.txt"
printf 'Given/When/Then...' > "$FIXTURES/5014/fields/Microsoft.VSTS.Common.AcceptanceCriteria.txt"

#############################################################################
echo "--- scenario: unrecognized reference reported as unavailable, no az call needed ---"
#############################################################################
run "$FIXTURES" show "not-a-valid-ref"
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "unrecognized-reference" ] \
  && ok "an unparseable reference is reported as unavailable/unrecognized-reference rather than guessed at" \
  || bad "unrecognized reference should have reported unavailable/unrecognized-reference: $RUN_OUT"

#############################################################################
echo "--- scenario: bare id with no --org and no \$AGENTIC_WORK_INTAKE_ORG reported as unavailable ---"
#############################################################################
run "$FIXTURES" show 5001
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "no-organization-given" ] \
  && ok "a bare id with no organization given is reported as unavailable/no-organization-given rather than guessed at" \
  || bad "bare id with no org should have reported unavailable/no-organization-given: $RUN_OUT"

#############################################################################
echo "--- scenario: az CLI missing from PATH entirely ---"
#############################################################################
MINIMALPATH="$(new_tmp_dir)"
for b in bash grep sed awk cat printf head tail mktemp tr basename dirname; do
  p="$(command -v "$b" 2>/dev/null)"
  [ -n "$p" ] && ln -sf "$p" "$MINIMALPATH/$b" 2>/dev/null
done
RUN_OUT="$(PATH="$MINIMALPATH" FAKE_AZ_FIXTURES="$FIXTURES" bash "$WORK_INTAKE" show 5001 --org "https://dev.azure.com/org" 2>&1)"
RUN_EXIT=$?
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "az-cli-missing" ] \
  && ok "az CLI missing from PATH is reported as unavailable/az-cli-missing" \
  || bad "missing az should have reported unavailable/az-cli-missing: $RUN_OUT"

#############################################################################
echo "--- scenario: azure-devops extension missing and not addable ---"
#############################################################################
RUN_OUT="$(FAKE_AZ_EXT_PRESENT=0 FAKE_AZ_EXT_ADD_FAILS=1 FAKE_AZ_FIXTURES="$FIXTURES" bash "$WORK_INTAKE" show 5001 --org "https://dev.azure.com/org" 2>&1)"
RUN_EXIT=$?
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "azure-devops-extension-unavailable" ] \
  && ok "an azure-devops extension that can't be added is reported as unavailable/azure-devops-extension-unavailable" \
  || bad "unaddable extension should have reported unavailable/azure-devops-extension-unavailable: $RUN_OUT"

#############################################################################
echo "--- scenario: azure-devops extension missing but auto-added successfully ---"
#############################################################################
EXTSTATE="$(new_tmp_dir)"
RUN_OUT="$(FAKE_AZ_EXT_PRESENT=0 FAKE_AZ_EXT_STATE="$EXTSTATE" FAKE_AZ_FIXTURES="$FIXTURES" bash "$WORK_INTAKE" show 5001 --org "https://dev.azure.com/org" 2>&1)"
RUN_EXIT=$?
[ "$RUN_EXIT" -eq 0 ] && [ -f "$EXTSTATE/added" ] && [ "$(item_field status)" = "ok" ] \
  && ok "a missing azure-devops extension is added automatically (az extension add), then the request proceeds" \
  || bad "work-intake.sh should have auto-added the missing extension and proceeded: $RUN_OUT"

#############################################################################
echo "--- scenario: az CLI present but not signed in to Azure DevOps ---"
#############################################################################
RUN_OUT="$(FAKE_AZ_NOT_LOGGED_IN=1 FAKE_AZ_FIXTURES="$FIXTURES" bash "$WORK_INTAKE" show 5001 --org "https://dev.azure.com/org" 2>&1)"
RUN_EXIT=$?
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "azure-cli-not-logged-in" ] \
  && printf '%s' "$RUN_OUT" | grep -q "az login" \
  && ok "az present but not signed in is reported as unavailable/azure-cli-not-logged-in with the fix spelled out" \
  || bad "not-signed-in az should have reported unavailable/azure-cli-not-logged-in: $RUN_OUT"

#############################################################################
echo "--- scenario: nonexistent/inaccessible work item id reported with az's real error text ---"
#############################################################################
run "$FIXTURES" assess 9999 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -ne 0 ] && [ "$(item_field status)" = "unavailable" ] && [ "$(item_field reason)" = "ado-request-failed" ] \
  && printf '%s' "$RUN_OUT" | grep -q "TF401232" \
  && ok "a nonexistent/inaccessible work item reports unavailable/ado-request-failed with az's own error text, not a fabricated reason" \
  || bad "nonexistent work item should have surfaced az's real error: $RUN_OUT"

#############################################################################
echo "--- scenario: PBI 5001 assessed end to end -- type_supported, all 4 criteria present, zero findings, accessible Parent ---"
#############################################################################
run "$FIXTURES" assess 5001 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -eq 0 ] \
  && [ "$(item_field type_supported)" = "yes" ] \
  && [ "$(item_field canonical_type)" = "Product Backlog Item" ] \
  && ok "a real PBI is assessed through the shared skill/integration and recognized as a supported type" \
  || bad "PBI 5001 assess should have succeeded with type_supported=yes: $RUN_OUT"
CRIT_COUNT="$(printf '%s' "$RUN_OUT" | grep -c '^CRITERION .*status=present')"
[ "$CRIT_COUNT" -eq 4 ] \
  && ok "all 4 PBI criteria (Objective/Scope/Expected Behavior/Acceptance Criteria) report status=present" \
  || bad "expected 4 present PBI criteria, got $CRIT_COUNT: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^FINDING' \
  && bad "a fully-populated PBI should report zero findings: $RUN_OUT" \
  || ok "a fully-populated PBI reports zero findings"
printf '%s' "$RUN_OUT" | grep -q '^LINK relation=Parent target=4999 accessible=yes type=Feature title=Parent feature state=Active$' \
  && ok "the accessible Parent link is reported with real evidence (type/title/state from the linked item itself)" \
  || bad "expected an accessible Parent LINK line with Feature/Parent feature/Active: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^Users need X & Y so that Z\.$' \
  && ok "Description HTML (<p>, &amp;) is sanitized to plain text in the printed field text" \
  || bad "expected sanitized Description text 'Users need X & Y so that Z.': $RUN_OUT"

#############################################################################
echo "--- scenario: Bug 6001 assessed -- Environment missing (finding), Evidence/Repro present, inaccessible Predecessor flagged ---"
#############################################################################
run "$FIXTURES" assess 6001 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -eq 0 ] && [ "$(item_field canonical_type)" = "Bug" ] \
  && ok "a real Bug is assessed through the same shared skill/integration as the PBI" \
  || bad "Bug 6001 assess should have succeeded: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Environment .*status=missing$' \
  && printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=Environment reason=field-missing field=Microsoft.VSTS.TCM.SystemInfo$' \
  && ok "Bug's missing Environment field is reported as a type-specific finding" \
  || bad "expected a missing-Environment finding for the Bug: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Reproduction Steps .*status=present$' \
  && ok "Bug's Reproduction Steps criterion is reported as present from real Repro Steps content" \
  || bad "expected Reproduction Steps present: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^LINK relation=Predecessor target=6000 accessible=no reason=.*TF401232' \
  && ok "the inaccessible Predecessor link is flagged accessible=no with az's real error, not silently dropped" \
  || bad "expected an inaccessible Predecessor LINK line: $RUN_OUT"

#############################################################################
echo "--- scenario: Task 7001 assessed -- empty Description findings, zero-link Prerequisites reported without a fabricated finding ---"
#############################################################################
run "$FIXTURES" assess 7001 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -eq 0 ] && [ "$(item_field canonical_type)" = "Task" ] \
  && ok "a real Task is assessed through the same shared skill/integration as the PBI and Bug" \
  || bad "Task 7001 assess should have succeeded: $RUN_OUT"
FINDING_COUNT="$(printf '%s' "$RUN_OUT" | grep -c '^FINDING')"
[ "$FINDING_COUNT" -eq 2 ] \
  && printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=Technical Objective reason=field-empty' \
  && printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=Completion reason=field-empty' \
  && ok "Task's empty Description produces exactly the two field-backed findings (Technical Objective, Completion)" \
  || bad "expected exactly 2 field findings for the Task, got $FINDING_COUNT: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Prerequisites .*basis=relation.*status=missing matched_links=0$' \
  && ok "Task's zero-link Prerequisites criterion is reported as status=missing"
printf '%s' "$RUN_OUT" | grep -q 'criterion=Prerequisites' \
  && bad "a relation-backed criterion should never produce an auto-FINDING (absence of links can be legitimate): $RUN_OUT" \
  || ok "no FINDING is fabricated for the relation-backed Prerequisites criterion, by design"

#############################################################################
echo "--- scenario: QA Effort not configured in the bundled default rubric reports not_configured, no FINDING ---"
#############################################################################
run "$FIXTURES" assess 5001 --org "https://dev.azure.com/org"
[ "$(item_field qa_effort_status)" = "not_configured" ] \
  && ok "with the bundled default rubric (QA_EFFORT_FIELD '-'), QA Effort reports not_configured rather than a guessed value" \
  || bad "expected item:qa_effort_status=not_configured with the bundled default rubric: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'criterion=QA Effort' \
  && bad "not_configured must never produce a FINDING of its own, it's a rubric gap, not an item-specific one: $RUN_OUT" \
  || ok "not_configured produces no FINDING of its own"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Acceptance Criteria .*gherkin=yes$' \
  && ok "the gherkin=yes/no fact is still reported on the Acceptance Criteria CRITERION line even when QA Effort isn't configured"

#############################################################################
echo "--- scenario: PBI 5010, QA Effort positive, prose Acceptance Criteria flagged untestable with a suggested Gherkin example ---"
#############################################################################
run "$FIXTURES" assess 5010 --org "https://dev.azure.com/org" --rubric "$TEST_RUBRIC"
[ "$(item_field qa_effort_status)" = "positive" ] && [ "$(item_field qa_effort_value)" = "5" ] \
  && ok "QA Effort 5 is classified as positive with the real value reported" \
  || bad "expected qa_effort_status=positive qa_effort_value=5: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Acceptance Criteria .*gherkin=no$' \
  && ok "prose Acceptance Criteria text is reported as gherkin=no" \
  || bad "expected gherkin=no for prose Acceptance Criteria: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=Acceptance Criteria reason=untestable-gherkin field=Microsoft.VSTS.Common.AcceptanceCriteria$' \
  && printf '%s' "$RUN_OUT" | grep -q '^Given <the starting state or precondition>$' \
  && ok "a positive QA Effort with non-Gherkin Acceptance Criteria is flagged untestable-gherkin with a suggested Given/When/Then example" \
  || bad "expected an untestable-gherkin FINDING with a suggested example: $RUN_OUT"

#############################################################################
echo "--- scenario: PBI 5011, QA Effort positive, Gherkin-shaped Acceptance Criteria is not flagged ---"
#############################################################################
run "$FIXTURES" assess 5011 --org "https://dev.azure.com/org" --rubric "$TEST_RUBRIC"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Acceptance Criteria .*gherkin=yes$' \
  && ok "Given/When/Then Acceptance Criteria text is reported as gherkin=yes" \
  || bad "expected gherkin=yes for Given/When/Then Acceptance Criteria: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'untestable-gherkin' \
  && bad "already-Gherkin-shaped Acceptance Criteria must never be flagged untestable-gherkin: $RUN_OUT" \
  || ok "no untestable-gherkin FINDING when Acceptance Criteria is already Gherkin-shaped"

#############################################################################
echo "--- scenario: PBI 5012, QA Effort zero does not impose the Gherkin check on prose Acceptance Criteria ---"
#############################################################################
run "$FIXTURES" assess 5012 --org "https://dev.azure.com/org" --rubric "$TEST_RUBRIC"
[ "$(item_field qa_effort_status)" = "zero" ] && [ "$(item_field qa_effort_value)" = "0" ] \
  && ok "QA Effort 0 is classified as zero, distinctly from missing/invalid" \
  || bad "expected qa_effort_status=zero qa_effort_value=0: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q 'untestable-gherkin' \
  && bad "QA Effort=0 must not impose the Gherkin check solely on that basis: $RUN_OUT" \
  || ok "QA Effort=0 does not impose a Gherkin-specific finding on prose Acceptance Criteria"
printf '%s' "$RUN_OUT" | grep -q 'criterion=QA Effort' \
  && bad "QA Effort=0 is a legitimate, confirmed value and must not itself be a FINDING: $RUN_OUT" \
  || ok "QA Effort=0 produces no FINDING of its own"

#############################################################################
echo "--- scenario: PBI 5013, QA Effort present but not a number is invalid, never treated as zero ---"
#############################################################################
run "$FIXTURES" assess 5013 --org "https://dev.azure.com/org" --rubric "$TEST_RUBRIC"
[ "$(item_field qa_effort_status)" = "invalid" ] \
  && ok "a non-numeric QA Effort value ('TBD') is classified as invalid, not zero" \
  || bad "expected qa_effort_status=invalid: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=QA Effort reason=qa-effort-invalid field=Custom.QAEffort$' \
  && ok "invalid QA Effort is reported as an actionable finding naming the real field" \
  || bad "expected a qa-effort-invalid FINDING: $RUN_OUT"

#############################################################################
echo "--- scenario: PBI 5014, QA Effort field absent from the item is missing, never treated as zero ---"
#############################################################################
run "$FIXTURES" assess 5014 --org "https://dev.azure.com/org" --rubric "$TEST_RUBRIC"
[ "$(item_field qa_effort_status)" = "missing" ] \
  && ok "a QA Effort field absent from the item is classified as missing, not zero" \
  || bad "expected qa_effort_status=missing: $RUN_OUT"
printf '%s' "$RUN_OUT" | grep -q '^FINDING severity=blocking criterion=QA Effort reason=qa-effort-missing field=Custom.QAEffort$' \
  && ok "missing QA Effort is reported as an actionable finding naming the real field" \
  || bad "expected a qa-effort-missing FINDING: $RUN_OUT"

#############################################################################
echo "--- scenario: unsupported work item type reports facts but no fabricated rubric ---"
#############################################################################
run "$FIXTURES" assess 8001 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -eq 0 ] && [ "$(item_field type_supported)" = "no" ] \
  && ok "an unsupported work item type is reported as type_supported=no rather than evaluated against a guessed rubric"
printf '%s' "$RUN_OUT" | grep -q '^CRITERION' \
  && bad "an unsupported type should never print CRITERION lines: $RUN_OUT" \
  || ok "an unsupported type correctly prints zero CRITERION lines"
[ "$(item_field title)" = "Some issue" ] \
  && ok "an unsupported type's real header facts (title/state/etc.) are still reported" \
  || bad "expected the unsupported item's real title to still be reported: $RUN_OUT"

#############################################################################
echo "--- scenario: show never emits a FINDING even for the same missing/empty fields assess flags ---"
#############################################################################
run "$FIXTURES" show 7001 --org "https://dev.azure.com/org"
[ "$RUN_EXIT" -eq 0 ] \
  && printf '%s' "$RUN_OUT" | grep -q '^CRITERION name=Technical Objective .*status=empty$' \
  && ! printf '%s' "$RUN_OUT" | grep -q '^FINDING' \
  && ok "show reports the same CRITERION presence facts as assess but never a FINDING judgment" \
  || bad "show should report CRITERION facts with zero FINDING lines: $RUN_OUT"

#############################################################################
echo "--- scenario: a full work item URL (on-prem TFS form) resolves org and id with zero --org flag ---"
#############################################################################
run "$FIXTURES" show "https://ado.navitus.local/tfs/Navitus%20Applications/NUCLEUS/_workitems/edit/5001"
[ "$RUN_EXIT" -eq 0 ] && [ "$(item_field id)" = "5001" ] && [ "$(item_field org)" = "https://ado.navitus.local/tfs/Navitus%20Applications" ] \
  && ok "a pasted on-prem Azure DevOps Server work item URL resolves both the id and the collection URL with no --org flag" \
  || bad "expected the TFS URL to resolve org=https://ado.navitus.local/tfs/Navitus%20Applications: $RUN_OUT"

#############################################################################
echo "--- scenario: a full work item URL (dev.azure.com cloud form) resolves org and id with zero --org flag ---"
#############################################################################
run "$FIXTURES" show "https://dev.azure.com/org/NUCLEUS/_workitems/edit/6001"
[ "$RUN_EXIT" -eq 0 ] && [ "$(item_field id)" = "6001" ] && [ "$(item_field org)" = "https://dev.azure.com/org" ] \
  && ok "a pasted dev.azure.com work item URL resolves both the id and the organization URL with no --org flag" \
  || bad "expected the cloud URL to resolve org=https://dev.azure.com/org: $RUN_OUT"

#############################################################################
echo "--- scenario: rubric command reports the bundled default rubric, read-only, no az call ---"
#############################################################################
RUN_OUT="$(bash "$WORK_INTAKE" rubric 2>&1)"
RUN_EXIT=$?
[ "$RUN_EXIT" -eq 0 ] \
  && printf '%s' "$RUN_OUT" | grep -q 'ALIAS raw="Product Backlog Item" canonical="Product Backlog Item"' \
  && printf '%s' "$RUN_OUT" | grep -q 'CRITERION type="Bug" name="Environment" field="Microsoft.VSTS.TCM.SystemInfo"' \
  && printf '%s' "$RUN_OUT" | grep -q 'QA_EFFORT_FIELD type="Product Backlog Item" field="-"' \
  && ok "rubric reports the bundled default ALIAS/CRITERION/QA_EFFORT_FIELD rows" \
  || bad "rubric command did not report the expected default rows: $RUN_OUT"

#############################################################################
echo "--- scenario: this script never calls any az write/update verb ---"
#############################################################################
if grep -qE 'az (boards work-item (update|create|delete))' "$WORK_INTAKE"; then
  bad "work-intake.sh must never call a write/update verb -- found one"
else
  ok "work-intake.sh contains no az boards work-item update/create/delete call anywhere (read-only by construction)"
fi

echo "----------------------------------------"
echo "smoke test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
