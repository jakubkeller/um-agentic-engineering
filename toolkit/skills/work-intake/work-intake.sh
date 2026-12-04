#!/usr/bin/env bash
# work-intake.sh: deterministic Azure DevOps work item retrieval and
# type-aware readiness reporting for the `work-intake` Kiro skill (see
# SKILL.md in this same directory). PBI 297921, extended by PBI 297924
# with QA Effort interpretation and Gherkin-testability checking for
# Product Backlog Item's Acceptance Criteria.
#
# Usage:
#   work-intake.sh show   <id-or-work-item-url> [--org <url>] [--rubric <path>]
#                                                   Fetch one work item (header
#                                                   fields, rubric-relevant field
#                                                   text, and links) and print it
#                                                   as structured facts. No
#                                                   type-specific judgment.
#   work-intake.sh assess <id-or-work-item-url> [--org <url>] [--rubric <path>]
#                                                   Same retrieval as `show`,
#                                                   plus a CRITERION/FINDING line
#                                                   per this item's type-specific
#                                                   rubric entry. Still only
#                                                   reports presence/absence,
#                                                   never a qualitative judgment
#                                                   about whether field content
#                                                   actually satisfies a
#                                                   criterion; that's the Kiro
#                                                   agent's job, done on top of
#                                                   this output (see SKILL.md).
#   work-intake.sh rubric [--rubric <path>]        Print the resolved rubric
#                                                   file's path and parsed
#                                                   contents (read-only).
#   work-intake.sh --help
#
# <id-or-work-item-url> is either a bare numeric work item id (requires
# --org, $AGENTIC_WORK_INTAKE_ORG, or a configured default) or a full work
# item URL (https://dev.azure.com/<org>/<project>/_workitems/edit/<id>,
# the equivalent *.visualstudio.com form, or an on-prem Azure DevOps
# Server .../tfs/<collection>/<project>/_workitems/edit/<id> form). The
# organization/collection URL and id are both parsed straight out of it,
# so a pasted work item link never needs --org at all.
#
# This script only ever calls `az boards work-item show` (a read verb).
# It has no update/write command of any kind and never will: PBI 297921
# requires that a readiness assessment never changes the ADO record it's
# reporting on.
#
# Retrieval and reporting are shared across every supported work item
# type (Product Backlog Item, Bug, Task): there is exactly one fetch path
# and one CRITERION-evaluation loop, driven entirely by the rubric file's
# per-type rows (rubric.conf next to this script, or a path supplied via
# --rubric / $AGENTIC_WORK_INTAKE_RUBRIC). A type with no ALIAS entry in
# the rubric is reported as unsupported (`item:type_supported=no`) rather
# than evaluated against a guessed-at rubric.
#
# Env vars:
#   AGENTIC_WORK_INTAKE_ORG      Default --org when neither flag nor a
#                                 full work item URL supplies one.
#   AGENTIC_WORK_INTAKE_RUBRIC   Default --rubric path (otherwise this
#                                 script's own bundled rubric.conf).
set -uo pipefail

info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

show_help() {
  cat <<'EOF'
Usage:
  work-intake.sh show   <id-or-work-item-url> [--org <url>] [--rubric <path>]
  work-intake.sh assess <id-or-work-item-url> [--org <url>] [--rubric <path>]
  work-intake.sh rubric [--rubric <path>]
  work-intake.sh --help

<id-or-work-item-url> may be a bare numeric id (needs --org or
$AGENTIC_WORK_INTAKE_ORG) or a full .../_workitems/edit/<id> URL, which
supplies the organization itself. Read-only: never writes to Azure DevOps.
EOF
}

default_rubric_path() {
  local here
  here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  printf '%s/rubric.conf' "$here"
}

resolve_rubric() {
  local explicit="$1"
  if [ -n "$explicit" ]; then
    printf '%s' "$explicit"
  elif [ -n "${AGENTIC_WORK_INTAKE_RUBRIC:-}" ]; then
    printf '%s' "$AGENTIC_WORK_INTAKE_RUBRIC"
  else
    default_rubric_path
  fi
}

# canonical_type_for <rubric_file> <raw_type>: prints the canonical type
# name and returns 0, or prints nothing and returns 1 if <raw_type> has no
# ALIAS entry in the rubric.
canonical_type_for() {
  local rubric="$1" raw="$2"
  awk -F'|' -v raw="$raw" '
    $1=="ALIAS" && $2==raw { print $3; found=1; exit }
    END { exit (found ? 0 : 1) }
  ' "$rubric"
}

# criteria_for_type <rubric_file> <canonical_type>: one "name|field|relation_kinds" line per criterion.
criteria_for_type() {
  local rubric="$1" ctype="$2"
  awk -F'|' -v t="$ctype" '$1=="CRITERION" && $2==t { print $3 "|" $4 "|" $5 }' "$rubric"
}

# qa_effort_field_for_type <rubric_file> <canonical_type>: prints the
# configured QA Effort field and returns 0, or returns 1 and prints
# nothing if <canonical_type> has no QA_EFFORT_FIELD row at all (PBI
# 297924 applies to Product Backlog Item only; a type with no row is
# simply never evaluated for QA Effort). A row whose field is the
# literal '-' is itself a real, intentional result ("configured as not
# yet mapped"), distinct from no row existing at all.
qa_effort_field_for_type() {
  local rubric="$1" ctype="$2"
  awk -F'|' -v t="$ctype" '
    $1=="QA_EFFORT_FIELD" && $2==t { print $3; found=1; exit }
    END { exit (found ? 0 : 1) }
  ' "$rubric"
}

valid_field_name() {
  case "$1" in
    '') return 1 ;;
    *[!A-Za-z0-9._]*) return 1 ;;
    *) return 0 ;;
  esac
}

# parse_work_item_ref <input>: sets PARSED_ID and PARSED_ORG (PARSED_ORG
# is left empty when <input> was a bare id, never guessed at). Recognizes
# the same three Azure DevOps organization URL shapes
# repository-context's detect_ado_organization_url does, applied to a
# work item edit URL instead of a git remote URL.
PARSED_ID=""
PARSED_ORG=""
parse_work_item_ref() {
  local input="$1"
  PARSED_ID=""
  PARSED_ORG=""
  if printf '%s' "$input" | grep -qE '_workitems/edit/[0-9]+'; then
    PARSED_ID="$(printf '%s' "$input" | sed -E 's#.*_workitems/edit/([0-9]+).*#\1#')"
    case "$input" in
      https://*dev.azure.com/*)
        local rest="${input#*dev.azure.com/}"
        rest="${rest#*@}"
        PARSED_ORG="https://dev.azure.com/${rest%%/*}"
        ;;
      https://*.visualstudio.com/*)
        local host="${input#https://}"
        host="${host#*@}"
        PARSED_ORG="https://${host%%/*}"
        ;;
      *)
        if printf '%s' "$input" | grep -qE '^https?://[^/]+/tfs/'; then
          PARSED_ORG="$(printf '%s' "$input" | sed -E 's#^(https?://[^/]+/tfs/[^/]+).*#\1#')"
        fi
        ;;
    esac
    [ -n "$PARSED_ID" ]
    return $?
  fi
  case "$input" in
    ''|*[!0-9]*) return 1 ;;
    *) PARSED_ID="$input"; return 0 ;;
  esac
}

# az_ready: checks the az CLI and its azure-devops extension are usable,
# adding the extension automatically if az exists but the extension
# doesn't (a local, user-space, non-destructive `az extension add`, not
# installing az itself, which this never attempts). Sets AZ_READY_REASON
# and returns 1 on any failure, never guessing at a fix beyond that.
AZ_READY_REASON=""
az_ready() {
  if ! command -v az >/dev/null 2>&1; then
    AZ_READY_REASON="az-cli-missing"
    return 1
  fi
  if ! az extension list -o tsv --query "[?name=='azure-devops'].name" 2>/dev/null | grep -q .; then
    az extension add --name azure-devops --only-show-errors >/dev/null 2>&1 || true
  fi
  if ! az extension list -o tsv --query "[?name=='azure-devops'].name" 2>/dev/null | grep -q .; then
    AZ_READY_REASON="azure-devops-extension-unavailable"
    return 1
  fi
  return 0
}

# az_last_err / set_az_last_err: the last az-related error message,
# readable across a command-substitution subshell boundary. run_az_show
# (below) is always invoked as `x="$(run_az_show ...)"`, which runs it in
# a subshell: a plain global variable assigned inside that subshell, or
# even a variable holding a lazily-mktemp'd file *path*, would vanish the
# moment the subshell exits, taking the path with it. So the path itself
# is fixed once, eagerly, here at the top level (never inside a function
# that might itself be subshelled), and only the file's on-disk contents,
# real I/O, which does survive a subshell, carry the message.
AZ_LAST_ERR_FILE="$(mktemp)"
trap 'rm -f "$AZ_LAST_ERR_FILE"' EXIT
set_az_last_err() { printf '%s' "$1" >"$AZ_LAST_ERR_FILE"; }
az_last_err() {
  local v
  v="$(cat "$AZ_LAST_ERR_FILE" 2>/dev/null)"
  if [ -n "$v" ]; then printf '%s' "$v"; else printf 'no further detail from az'; fi
}

# az_err_is_login_required: true when az's own last error text is the
# generic "not signed in" message it prints for any command needing
# credentials it doesn't have. Detected by matching az's own stable
# wording after a real call fails, not by a separate, speculative
# pre-check like `az account show`: a session authenticated only through
# a PAT (`az devops login`, or $AZURE_DEVOPS_EXT_PAT) can be perfectly
# valid for this command while never having run `az login` at all, so a
# pre-check keyed on general Azure CLI login would misreport it as
# logged out.
az_err_is_login_required() {
  printf '%s' "$(az_last_err)" | grep -qi "az login"
}

# run_az_show <org> <id> <jmespath-query> <output-format> [extra az args...]
# The one place this script ever calls `az boards work-item show` (a read
# verb): every retrieval function below goes through this, so the
# retrieval path is genuinely shared across header fields, field text,
# relations, and linked-item accessibility checks alike, and across every
# work item type. Prints the query result on success; on failure, prints
# nothing, records az's own last stderr line (readable via az_last_err),
# and returns 1.
run_az_show() {
  local org="$1" id="$2" query="$3" fmt="$4"
  shift 4
  local errlog out rc
  errlog="$(mktemp)" || { set_az_last_err "could not create a temp file for az's stderr"; return 1; }
  out="$(az boards work-item show --id "$id" --organization "$org" "$@" --query "$query" -o "$fmt" 2>"$errlog")"
  rc=$?
  set_az_last_err "$(tail -n1 "$errlog" 2>/dev/null | tr '\n' ' ')"
  rm -f "$errlog"
  [ "$rc" -eq 0 ] || return 1
  printf '%s' "$out"
}

HDR_ID="" HDR_TYPE="" HDR_TITLE="" HDR_STATE="" HDR_PROJECT="" HDR_AREA="" HDR_ITERATION="" HDR_URL=""
fetch_header() {
  local org="$1" id="$2" out
  out="$(run_az_show "$org" "$id" \
    '{id:id,type:fields."System.WorkItemType",title:fields."System.Title",state:fields."System.State",project:fields."System.TeamProject",area:fields."System.AreaPath",iteration:fields."System.IterationPath"}' \
    tsv)" || return 1
  IFS=$'\t' read -r HDR_ID HDR_TYPE HDR_TITLE HDR_STATE HDR_PROJECT HDR_AREA HDR_ITERATION <<<"$out"
  HDR_TITLE="$(printf '%s' "$HDR_TITLE" | tr '\n\t' '  ')"
  HDR_URL="${org%/}/${HDR_PROJECT}/_workitems/edit/${HDR_ID}"
  return 0
}

ITEM_FIELD_KEYS=""
fetch_keys() {
  local org="$1" id="$2"
  ITEM_FIELD_KEYS="$(run_az_show "$org" "$id" 'keys(fields)' tsv)"
}

has_field_key() {
  printf '%s\n' "$ITEM_FIELD_KEYS" | grep -qxF "$1"
}

FIELD_VALUE=""
fetch_field_value() {
  local org="$1" id="$2" field="$3"
  if ! valid_field_name "$field"; then
    set_az_last_err "rubric field name '$field' rejected (unexpected characters)"
    return 1
  fi
  FIELD_VALUE="$(run_az_show "$org" "$id" "fields.\"$field\"" tsv)"
}

fetch_relations() {
  local org="$1" id="$2"
  run_az_show "$org" "$id" 'relations[].{rel:rel,url:url}' tsv --expand relations
}

# sanitize_html_text <raw>: strips Azure DevOps rich-text HTML down to
# plain text for display/assessment: tags removed, block-level
# boundaries turned into newlines, the handful of entities ADO actually
# emits un-escaped, CRLF normalized, blank lines dropped. Lossy by
# design (this is for readability, not round-tripping); content is
# preserved even if exact formatting isn't.
sanitize_html_text() {
  local text
  text="$(printf '%s' "$1" | tr -d '\r')"
  text="$(printf '%s' "$text" | sed -E 's/<br[^>]*>/\n/g; s#</(p|div|li|h[1-6])>#\n#g; s/<[^>]+>//g')"
  text="$(printf '%s' "$text" | sed -E 's/&nbsp;/ /g; s/&amp;/\&/g; s/&lt;/</g; s/&gt;/>/g; s/&quot;/"/g')"
  text="$(printf '%s' "$text" | sed "s/&#39;/'/g; s/&apos;/'/g")"
  printf '%s\n' "$text" | sed -E '/^[[:space:]]*$/d'
}

truncate_text() {
  local text="$1" max="${2:-2000}"
  if [ "${#text}" -gt "$max" ]; then
    printf '%s\n...[truncated, %d characters total]' "${text:0:$max}" "${#text}"
  else
    printf '%s' "$text"
  fi
}

# classify_qa_effort_value <raw>: sets QA_EFFORT_STATUS to "zero",
# "positive", or "invalid", and QA_EFFORT_VALUE to the parsed number
# when there is one. Only a plain non-negative number (optionally
# decimal) is ever accepted; anything else, including blank text, a
# range, or a word like "TBD", is "invalid" rather than guessed at.
# PBI 297924 requires missing/invalid QA Effort to never be treated as
# zero, so this never collapses the two.
QA_EFFORT_STATUS=""
QA_EFFORT_VALUE=""
classify_qa_effort_value() {
  local raw
  raw="$(printf '%s' "$1" | tr -d '[:space:]')"
  if [[ "$raw" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    QA_EFFORT_VALUE="$raw"
    if awk -v n="$raw" 'BEGIN { exit !(n + 0 == 0) }'; then
      QA_EFFORT_STATUS="zero"
    else
      QA_EFFORT_STATUS="positive"
    fi
  else
    QA_EFFORT_STATUS="invalid"
    QA_EFFORT_VALUE=""
  fi
}

# looks_like_gherkin <text>: a deterministic, confirmed-fact check for
# the presence of Gherkin's own Given/When/Then structure keywords
# (case-insensitive, whole words), never a judgment about whether the
# scenario is actually well-formed, complete, or correct. That
# qualitative read is the work-intake skill's job on top of this fact
# (see SKILL.md), exactly as with every other criterion's field text.
looks_like_gherkin() {
  local text="$1"
  printf '%s' "$text" | grep -qiE '\bgiven\b' \
    && printf '%s' "$text" | grep -qiE '\bwhen\b' \
    && printf '%s' "$text" | grep -qiE '\bthen\b'
}

relation_kind_label() {
  case "$1" in
    System.LinkTypes.Hierarchy-Reverse) printf 'Parent' ;;
    System.LinkTypes.Hierarchy-Forward) printf 'Child' ;;
    System.LinkTypes.Dependency-Forward) printf 'Successor' ;;
    System.LinkTypes.Dependency-Reverse) printf 'Predecessor' ;;
    System.LinkTypes.Related) printf 'Related' ;;
    AttachedFile) printf 'Attachment' ;;
    Hyperlink) printf 'Hyperlink' ;;
    *) printf 'Other(%s)' "$1" ;;
  esac
}

# print_relations <org> <rel_lines>: prints one LINK line per relation and
# sets FOUND_REL_LABELS (newline-separated) as a side effect, so a
# relation-backed rubric criterion (e.g. Task's Prerequisites) can check
# which kinds were actually found without a second az call. A work-item
# relation's target is re-fetched (through the same run_az_show retrieval
# path) to report accessible=yes/no; an attachment or hyperlink relation
# isn't a work item, so it's reported as a reference instead, never
# force-fetched as one.
FOUND_REL_LABELS=""
print_relations() {
  local org="$1" rel_lines="$2" rel url label tid
  FOUND_REL_LABELS=""
  [ -n "$rel_lines" ] || return 0
  while IFS=$'\t' read -r rel url; do
    [ -n "$rel" ] || continue
    label="$(relation_kind_label "$rel")"
    FOUND_REL_LABELS="$FOUND_REL_LABELS
$label"
    case "$label" in
      Parent|Child|Successor|Predecessor|Related)
        tid="${url##*/}"
        case "$tid" in
          *[!0-9]*|'')
            printf 'LINK relation=%s target=%s accessible=unknown reason=unrecognized-url\n' "$label" "$url"
            ;;
          *)
            local out ttype ttitle tstate
            if out="$(run_az_show "$org" "$tid" '{type:fields."System.WorkItemType",title:fields."System.Title",state:fields."System.State"}' tsv)"; then
              IFS=$'\t' read -r ttype ttitle tstate <<<"$out"
              ttitle="$(printf '%s' "$ttitle" | tr '\n\t' '  ')"
              printf 'LINK relation=%s target=%s accessible=yes type=%s title=%s state=%s\n' "$label" "$tid" "$ttype" "$ttitle" "$tstate"
            else
              printf 'LINK relation=%s target=%s accessible=no reason=%s\n' "$label" "$tid" "$(az_last_err)"
            fi
            ;;
        esac
        ;;
      *)
        printf 'LINK relation=%s reference=%s\n' "$label" "$url"
        ;;
    esac
  done <<<"$rel_lines"
}

# resolve_target_and_org <ref> <org_flag>: parses <ref> (bare id or work
# item URL) and resolves the organization from, in order, the URL itself,
# the explicit flag, then $AGENTIC_WORK_INTAKE_ORG. Prints
# item:status=unavailable and a specific reason, never a guess, if either
# can't be resolved. Sets RESOLVED_ID / RESOLVED_ORG on success.
RESOLVED_ID=""
RESOLVED_ORG=""
resolve_target_and_org() {
  local ref="$1" org_flag="$2" org
  if ! parse_work_item_ref "$ref"; then
    printf 'item:status=unavailable\n'
    printf 'item:reason=unrecognized-reference\n'
    warn "Could not parse '$ref' as a work item id or a work item URL (expected .../_workitems/edit/<id>)."
    return 1
  fi
  org="$PARSED_ORG"
  [ -n "$org" ] || org="$org_flag"
  [ -n "$org" ] || org="${AGENTIC_WORK_INTAKE_ORG:-}"
  if [ -z "$org" ]; then
    printf 'item:status=unavailable\n'
    printf 'item:reason=no-organization-given\n'
    warn "No Azure DevOps organization given: pass --org <https://dev.azure.com/YourOrg>, set \$AGENTIC_WORK_INTAKE_ORG, or pass the full work item URL instead of a bare id."
    return 1
  fi
  RESOLVED_ID="$PARSED_ID"
  RESOLVED_ORG="$org"
  return 0
}

# run_report <ref> <org_flag> <rubric_flag> <mode: show|assess>: the one
# shared retrieval-and-reporting path for both commands and every
# supported work item type. `show` and `assess` differ only in whether a
# FINDING line is emitted for a field-backed criterion that's missing,
# empty, or unavailable; everything else (header, field text, links,
# CRITERION presence facts) is identical, deliberately, per PBI 297921's
# "share retrieval and reporting logic across types."
run_report() {
  local ref="$1" org_flag="$2" rubric_flag="$3" mode="$4"
  resolve_target_and_org "$ref" "$org_flag" || return 1
  local org="$RESOLVED_ORG" id="$RESOLVED_ID"

  if ! az_ready; then
    printf 'item:status=unavailable\n'
    printf 'item:reason=%s\n' "$AZ_READY_REASON"
    case "$AZ_READY_REASON" in
      az-cli-missing)
        warn "Azure CLI ('az') is not installed. Install it (https://learn.microsoft.com/cli/azure/), run 'az login', and retry." ;;
      azure-devops-extension-unavailable)
        warn "Could not add the 'azure-devops' az CLI extension automatically. Run 'az extension add --name azure-devops' and retry." ;;
    esac
    return 1
  fi

  if ! fetch_header "$org" "$id"; then
    printf 'item:status=unavailable\n'
    if az_err_is_login_required; then
      printf 'item:reason=azure-cli-not-logged-in\n'
      warn "Azure CLI is not signed in for Azure DevOps. Run 'az login' (or 'az devops login' if this organization uses a PAT instead) and retry."
    else
      printf 'item:reason=ado-request-failed\n'
      warn "Azure DevOps request failed for work item $id: $(az_last_err)"
    fi
    return 1
  fi

  printf 'item:status=ok\n'
  printf 'item:id=%s\n' "$HDR_ID"
  printf 'item:type=%s\n' "$HDR_TYPE"
  printf 'item:title=%s\n' "$HDR_TITLE"
  printf 'item:state=%s\n' "$HDR_STATE"
  printf 'item:project=%s\n' "$HDR_PROJECT"
  printf 'item:area=%s\n' "$HDR_AREA"
  printf 'item:iteration=%s\n' "$HDR_ITERATION"
  printf 'item:url=%s\n' "$HDR_URL"
  printf 'item:org=%s\n' "$org"

  local rubric
  rubric="$(resolve_rubric "$rubric_flag")"
  if [ ! -f "$rubric" ]; then
    printf 'item:rubric_status=unavailable\n'
    warn "Rubric file not found at $rubric."
    return 1
  fi

  local ctype=""
  if ctype="$(canonical_type_for "$rubric" "$HDR_TYPE")"; then
    printf 'item:type_supported=yes\n'
    printf 'item:canonical_type=%s\n' "$ctype"
  else
    printf 'item:type_supported=no\n'
    warn "Work item type '$HDR_TYPE' has no ALIAS entry in $rubric; reporting facts only, no type-specific criteria."
    ctype=""
  fi

  fetch_keys "$org" "$id" \
    || warn "Could not list field keys for work item $id; field presence checks may be incomplete."

  local rel_lines
  if ! rel_lines="$(fetch_relations "$org" "$id")"; then
    warn "Could not retrieve links for work item $id: $(az_last_err)"
    rel_lines=""
  fi
  print_relations "$org" "$rel_lines"

  [ -n "$ctype" ] || return 0

  # QA Effort (PBI 297924): computed once per item, ahead of the
  # criteria loop below, so the Acceptance Criteria criterion can gate
  # its Gherkin-testability check on QA_EFFORT_STATUS. A type with no
  # QA_EFFORT_FIELD row at all (every type except Product Backlog Item
  # today) is left entirely unreported, not reported as missing.
  QA_EFFORT_STATUS=""
  QA_EFFORT_VALUE=""
  local qa_field=""
  if qa_field="$(qa_effort_field_for_type "$rubric" "$ctype")"; then
    if [ "$qa_field" = "-" ]; then
      QA_EFFORT_STATUS="not_configured"
    elif has_field_key "$qa_field" && fetch_field_value "$org" "$id" "$qa_field" \
         && [ -n "$(printf '%s' "$FIELD_VALUE" | tr -d '[:space:]')" ]; then
      classify_qa_effort_value "$FIELD_VALUE"
    else
      QA_EFFORT_STATUS="missing"
    fi
    printf 'item:qa_effort_status=%s\n' "$QA_EFFORT_STATUS"
    [ -n "$QA_EFFORT_VALUE" ] && printf 'item:qa_effort_value=%s\n' "$QA_EFFORT_VALUE"
    if [ "$mode" = "assess" ]; then
      case "$QA_EFFORT_STATUS" in
        missing|invalid)
          printf 'FINDING severity=blocking criterion=QA Effort reason=qa-effort-%s field=%s\n' "$QA_EFFORT_STATUS" "$qa_field"
          ;;
      esac
    fi
  fi

  local name field relkinds status value matched k
  while IFS='|' read -r name field relkinds; do
    [ -n "$name" ] || continue
    if [ "$field" != "-" ]; then
      status="n/a"
      value=""
      if has_field_key "$field"; then
        if fetch_field_value "$org" "$id" "$field"; then
          value="$(sanitize_html_text "$FIELD_VALUE")"
          if [ -n "$(printf '%s' "$value" | tr -d '[:space:]')" ]; then
            status="present"
          else
            status="empty"
          fi
        else
          status="unavailable"
          warn "Could not retrieve field $field for work item $id: $(az_last_err)"
        fi
      else
        status="missing"
      fi
      local gherkin=""
      if [ "$status" = "present" ] && [ "$name" = "Acceptance Criteria" ]; then
        if looks_like_gherkin "$value"; then gherkin="yes"; else gherkin="no"; fi
      fi
      if [ -n "$gherkin" ]; then
        printf 'CRITERION name=%s type=%s basis=field field=%s status=%s gherkin=%s\n' "$name" "$ctype" "$field" "$status" "$gherkin"
      else
        printf 'CRITERION name=%s type=%s basis=field field=%s status=%s\n' "$name" "$ctype" "$field" "$status"
      fi
      if [ "$status" = "present" ]; then
        printf '>>>FIELD-TEXT>>> name=%s field=%s\n' "$name" "$field"
        printf '%s\n' "$(truncate_text "$value")"
        printf '<<<FIELD-TEXT<<<\n'
      fi
      if [ "$mode" = "assess" ]; then
        case "$status" in
          missing|empty|unavailable)
            printf 'FINDING severity=blocking criterion=%s reason=field-%s field=%s\n' "$name" "$status" "$field"
            ;;
        esac
        # Gherkin testability only ever gates on a positive QA Effort
        # (PBI 297924): QA Effort=0 must not impose this on top of the
        # plain presence check above, and an unconfirmed/missing QA
        # Effort is reported on its own above rather than guessed into
        # either direction here.
        if [ "$gherkin" = "no" ] && [ "$QA_EFFORT_STATUS" = "positive" ]; then
          printf 'FINDING severity=blocking criterion=%s reason=untestable-gherkin field=%s\n' "$name" "$field"
          printf '>>>SUGGESTED-GHERKIN>>> name=%s\n' "$name"
          printf 'Given <the starting state or precondition>\n'
          printf 'When <the action a user or the system takes>\n'
          printf 'Then <the expected, observable result>\n'
          printf '<<<SUGGESTED-GHERKIN<<<\n'
        fi
      fi
    else
      matched=0
      for k in ${relkinds//,/ }; do
        if printf '%s\n' "$FOUND_REL_LABELS" | grep -qxF "$k"; then
          matched=$((matched + 1))
        fi
      done
      if [ "$matched" -gt 0 ]; then
        printf 'CRITERION name=%s type=%s basis=relation relation_kinds=%s status=present matched_links=%d\n' \
          "$name" "$ctype" "$relkinds" "$matched"
      else
        printf 'CRITERION name=%s type=%s basis=relation relation_kinds=%s status=missing matched_links=0\n' \
          "$name" "$ctype" "$relkinds"
      fi
      # Deliberately no FINDING here, in either mode: zero matching links
      # can be entirely legitimate (not every item has prerequisites), so
      # whether a relation-backed criterion reporting "missing" is
      # actually a problem is a judgment call for the work-intake skill's
      # agent to make from context, not a fact this script can assert.
    fi
  done < <(criteria_for_type "$rubric" "$ctype")

  return 0
}

parse_show_assess_args() {
  REF="" ORG_FLAG="" RUBRIC_FLAG=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --org) ORG_FLAG="${2:-}"; shift 2 ;;
      --rubric) RUBRIC_FLAG="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *)
        if [ -z "$REF" ]; then REF="$1"; else fail "Unexpected extra argument: $1"; fi
        shift
        ;;
    esac
  done
  [ -n "$REF" ] || fail "A work item id or work item URL is required (see --help)."
}

cmd_show() {
  parse_show_assess_args "$@"
  run_report "$REF" "$ORG_FLAG" "$RUBRIC_FLAG" show
}

cmd_assess() {
  parse_show_assess_args "$@"
  run_report "$REF" "$ORG_FLAG" "$RUBRIC_FLAG" assess
}

cmd_rubric() {
  local rubric_flag=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --rubric) rubric_flag="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      *) shift ;;
    esac
  done
  local rubric
  rubric="$(resolve_rubric "$rubric_flag")"
  if [ ! -f "$rubric" ]; then
    warn "No rubric file at $rubric."
    return 1
  fi
  printf 'rubric:path=%s\n' "$rubric"
  awk -F'|' '
    $1=="ALIAS"           { printf "ALIAS raw=\"%s\" canonical=\"%s\"\n", $2, $3 }
    $1=="CRITERION"       { printf "CRITERION type=\"%s\" name=\"%s\" field=\"%s\" relation_kinds=\"%s\"\n", $2, $3, $4, $5 }
    $1=="QA_EFFORT_FIELD" { printf "QA_EFFORT_FIELD type=\"%s\" field=\"%s\"\n", $2, $3 }
  ' "$rubric"
}

ACTION="${1:-}"
ARGS=()
[ "$#" -gt 0 ] && ARGS=("${@:2}")

# ${ARGS[@]+"${ARGS[@]}"}, not the bare "${ARGS[@]}" repo-context.sh uses,
# because bash 3.2 (macOS's default, and this toolkit's documented
# compatibility floor) raises "unbound variable" under `set -u` when
# expanding a genuinely empty array. Every command below is routinely
# called with zero trailing args.
case "$ACTION" in
  show)            cmd_show "${ARGS[@]+"${ARGS[@]}"}" ;;
  assess)          cmd_assess "${ARGS[@]+"${ARGS[@]}"}" ;;
  rubric)          cmd_rubric "${ARGS[@]+"${ARGS[@]}"}" ;;
  --help|-h|help|"") show_help ;;
  *) fail "Unknown command: $ACTION (see --help)" ;;
esac
