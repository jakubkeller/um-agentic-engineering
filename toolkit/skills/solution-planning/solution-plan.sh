#!/usr/bin/env bash
# solution-plan.sh: deterministic orchestration and local approval-record
# storage for the `solution-planning` Kiro skill (see SKILL.md in this same
# directory). PBI 298236.
#
# Usage:
#   solution-plan.sh gather  <id-or-work-item-url> --repo <path>
#                            [--consumer-repo <path>]
#                            [--org <url>] [--rubric <path>] [--symbol <name>]...
#                            [--work-intake-script <path>] [--repo-context-script <path>]
#                                                   Retrieve the item's facts through
#                                                   work-intake.sh and, for each --symbol
#                                                   given, that symbol's repository
#                                                   evidence through repo-context.sh.
#                                                   Read-only: never touches the plan store.
#                                                   With --consumer-repo, also resolves that
#                                                   repo's status and, per --symbol, a verified
#                                                   provider/consumer relationship (`relate`)
#                                                   instead of a single-repo `lookup`.
#   solution-plan.sh record  <id-or-work-item-url> --repo <path> --content-file <path>
#                            [--consumer-repo <path>]
#                            [--symbol <name>]... [--org <url>] [--rubric <path>]
#                            [--work-intake-script <path>] [--repo-context-script <path>]
#                                                   Persist the Kiro agent's already-composed
#                                                   plan narrative (read from --content-file)
#                                                   against a fresh retrieval, as a new,
#                                                   always-"pending" record. --consumer-repo
#                                                   makes this a distinct cross-repo record
#                                                   (never merged with a single-repo record
#                                                   for the same item+provider).
#   solution-plan.sh approve <id-or-work-item-url> --repo <path> [--consumer-repo <path>] [--org <url>]
#                                                   Promote the last recorded baseline to
#                                                   "approved". No network/indexing call.
#   solution-plan.sh reject  <id-or-work-item-url> --repo <path> [--consumer-repo <path>] [--org <url>]
#                                                   Mark the record "rejected". No
#                                                   network/indexing call.
#   solution-plan.sh show    <id-or-work-item-url> --repo <path> [--consumer-repo <path>]
#                            [--org <url>] [--rubric <path>]
#                            [--work-intake-script <path>] [--repo-context-script <path>]
#                                                   Print the stored record and plan content,
#                                                   then re-check live whether it's still
#                                                   grounded in current reality.
#   solution-plan.sh list    [--repo <path>]       List locally stored plan records.
#   solution-plan.sh --help
#
# This script never calls `az` or an indexer directly: all Azure DevOps
# retrieval goes through a sibling work-intake.sh (`show`/`assess`), and all
# repository intelligence goes through a sibling repo-context.sh
# (`status`/`lookup`/`relate`) -- PBI 298236 requires no duplicate ADO
# retrieval, indexing, or dependency discovery. It also never writes code or
# opens a PR: the only thing it ever writes to is its own local plan-store
# directory. An optional second repository (`--consumer-repo`, PBI 298238)
# is accepted only for a verified provider/consumer dependency, grounded in
# repo-context.sh's own existing `relate` call -- never two arbitrary repos,
# and never a new dependency index of its own.
#
# `approve`/`reject` deliberately make zero subprocess calls (no `az`, no
# indexer, no network): approval promotes whatever `record` last captured
# as the baseline rather than re-fetching live state itself, so a plan can
# never be approved against content that drifted after it was last
# reviewed in plan.md without that drift being reviewed too. Re-grounding
# after drift is: re-run `record` (recapturing a fresh baseline), then
# `approve`. There is no separate "reapprove" verb.
#
# Local storage: ${AGENTIC_TOOLKIT_HOME:-$HOME}/.kiro/.um-agentic-engineering/solution-plans/<key>/,
# one `plan.txt` (flat key/value facts) + `plan.md` (the narrative) per
# work item + repository pair, the same convention repo-context.sh uses for
# its own cache.
#
# Env vars:
#   AGENTIC_WORK_INTAKE_ORG, AGENTIC_WORK_INTAKE_RUBRIC
#                                 Passed straight through to work-intake.sh,
#                                 never redefined here.
#   AGENTIC_TOOLKIT_HOME         Redirect this skill's own local storage
#                                 root (same variable repo-context.sh honors).
#   AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT
#   AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT
#                                 Override sibling-script auto-discovery.
set -uo pipefail

info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

show_help() {
  cat <<'EOF'
Usage:
  solution-plan.sh gather  <id-or-url> --repo <path> [--consumer-repo <path>]
                           [--org <url>] [--rubric <path>]
                           [--symbol <name>]... [--work-intake-script <path>]
                           [--repo-context-script <path>]
  solution-plan.sh record  <id-or-url> --repo <path> --content-file <path>
                           [--consumer-repo <path>]
                           [--symbol <name>]... [--org <url>] [--rubric <path>]
                           [--work-intake-script <path>] [--repo-context-script <path>]
  solution-plan.sh approve <id-or-url> --repo <path> [--consumer-repo <path>] [--org <url>]
  solution-plan.sh reject  <id-or-url> --repo <path> [--consumer-repo <path>] [--org <url>]
  solution-plan.sh show    <id-or-url> --repo <path> [--consumer-repo <path>]
                           [--org <url>] [--rubric <path>]
                           [--work-intake-script <path>] [--repo-context-script <path>]
  solution-plan.sh list    [--repo <path>]
  solution-plan.sh --help

Orchestrates the existing work-intake and repository-context skills; never
calls az or an indexer directly, never writes code. approve/reject touch
only the local plan store (no network or indexing call); every other
command also shells out to the two sibling scripts. --consumer-repo is
accepted only for a verified provider/consumer dependency (via
repo-context.sh's own `relate`), never for two arbitrary repositories.
EOF
}

default_script_dir() {
  cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd
}

digest_string() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  else
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  fi
}

read_field() {
  local file="$1" key="$2" line
  [ -f "$file" ] || return 1
  line="$(grep "^${key}: " "$file" 2>/dev/null | head -n1)"
  [ -n "$line" ] || return 1
  printf '%s' "$line" | sed "s/^${key}: //"
}

plan_store_home() {
  printf '%s/.kiro/.um-agentic-engineering/solution-plans' "${AGENTIC_TOOLKIT_HOME:-$HOME}"
}

plan_dir_for() { printf '%s/%s' "$(plan_store_home)" "$1"; }

# plan_key_for <org> <id> <repo_root> [<consumer_repo_root>]: the 4th param
# is optional -- when empty (the single-repo case), the key formula is
# textually identical to before PBI 298238, so no existing stored plan or
# test changes. A non-empty consumer_repo_root makes this a genuinely
# separate record from the single-repo plan for the same item+provider,
# never the same key: approve never re-fetches live state, so retroactively
# turning one into the other would risk approving drifted content that was
# never reviewed in that form.
plan_key_for() {
  local org="$1" id="$2" repo_root="$3" consumer_repo_root="${4:-}"
  if [ -n "$consumer_repo_root" ]; then
    digest_string "solution-plan:org=${org}|id=${id}|repo_root=${repo_root}|consumer_repo_root=${consumer_repo_root}"
  else
    digest_string "solution-plan:org=${org}|id=${id}|repo_root=${repo_root}"
  fi
}

# extract_requirement_text <work-intake-output>: concatenates the inner
# text of every >>>FIELD-TEXT>>>...<<<FIELD-TEXT<<< block work-intake.sh
# printed, in print order. This is the one thing solution-plan.sh ever
# hashes as "the requirement" -- generic across PBI/Bug/Task, since
# work-intake.sh's own rubric already decided which fields matter.
extract_requirement_text() {
  printf '%s\n' "$1" | awk '
    /^>>>FIELD-TEXT>>>/ { capture=1; next }
    /^<<<FIELD-TEXT<<</ { capture=0; next }
    capture { print }
  '
}

# parse_work_item_ref <input>: a trimmed local copy of work-intake.sh's own
# reference parser (pure string parsing, no az call -- this is not a
# duplicate "ADO retrieval", it just lets approve/reject/list resolve the
# same plan key offline, without shelling out to work-intake.sh at all).
# Sets PARSED_ID and PARSED_ORG (PARSED_ORG left empty for a bare id,
# never guessed).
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

# resolve_org_and_id <ref> <org_flag>: offline counterpart to
# work-intake.sh's resolve_target_and_org, used only by approve/reject/list
# so they never need to shell out to work-intake.sh just to compute the
# same plan key. Sets RESOLVED_ID/RESOLVED_ORG, or RESOLVE_REASON and
# returns 1.
RESOLVED_ID=""
RESOLVED_ORG=""
RESOLVE_REASON=""
resolve_org_and_id() {
  local ref="$1" org_flag="$2" org
  if ! parse_work_item_ref "$ref"; then
    RESOLVE_REASON="unrecognized-reference"
    return 1
  fi
  org="$PARSED_ORG"
  [ -n "$org" ] || org="$org_flag"
  [ -n "$org" ] || org="${AGENTIC_WORK_INTAKE_ORG:-}"
  if [ -z "$org" ]; then
    RESOLVE_REASON="no-organization-given"
    return 1
  fi
  RESOLVED_ID="$PARSED_ID"
  RESOLVED_ORG="$org"
  return 0
}

# resolve_repo_root_local <path>: plain `git rev-parse --show-toplevel`,
# used only by approve/reject/list (which never shell out to
# repo-context.sh) to resolve the same repo_root gather/record/show get
# from repo-context.sh's own `status`. Resolving a path is not "indexing"
# or "dependency discovery", so this doesn't violate the no-duplication
# requirement.
resolve_repo_root_local() {
  local dir="${1:-$PWD}"
  ( cd "$dir" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null )
}

# guard_consumer_repo_distinct <provider_root> <consumer_root>: fail fast,
# before ever calling `relate`, if both sides resolve to the same
# repository -- a self-pair would trivially report "supported" and produce
# a nonsensical cross-repo record.
guard_consumer_repo_distinct() {
  [ "$1" != "$2" ]
}

# resolve_work_intake_script / resolve_repo_context_script <explicit-flag>:
# locate the sibling skill script. Resolution order: explicit flag, then
# env var override, then the sibling path (both skills are installed, or
# live in this repo's dev tree, as direct children of the same parent
# directory). Sets WORK_INTAKE_SCRIPT/REPO_CONTEXT_SCRIPT on success, or
# SCRIPT_RESOLVE_REASON and returns 1 -- the caller decides which
# "unavailable"-style fact line to print, since gather/record report it as
# plan:status=unavailable while show's live re-check reports it as
# plan:comparison=unavailable.
WORK_INTAKE_SCRIPT=""
REPO_CONTEXT_SCRIPT=""
SCRIPT_RESOLVE_REASON=""
resolve_work_intake_script() {
  local explicit="$1" here sib
  if [ -n "$explicit" ]; then
    if [ -f "$explicit" ]; then WORK_INTAKE_SCRIPT="$explicit"; return 0; fi
    SCRIPT_RESOLVE_REASON="work-intake-script-not-found"
    warn "No file at --work-intake-script $explicit."
    return 1
  fi
  if [ -n "${AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT:-}" ]; then
    if [ -f "$AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT" ]; then
      WORK_INTAKE_SCRIPT="$AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT"
      return 0
    fi
    SCRIPT_RESOLVE_REASON="work-intake-script-not-found"
    warn "No file at \$AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT ($AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT)."
    return 1
  fi
  here="$(default_script_dir)"
  sib="$here/../work-intake/work-intake.sh"
  if [ -f "$sib" ]; then WORK_INTAKE_SCRIPT="$sib"; return 0; fi
  SCRIPT_RESOLVE_REASON="work-intake-script-not-found"
  warn "Could not find work-intake.sh as a sibling skill at $sib. Pass --work-intake-script <path> or set \$AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT."
  return 1
}

resolve_repo_context_script() {
  local explicit="$1" here sib
  if [ -n "$explicit" ]; then
    if [ -f "$explicit" ]; then REPO_CONTEXT_SCRIPT="$explicit"; return 0; fi
    SCRIPT_RESOLVE_REASON="repo-context-script-not-found"
    warn "No file at --repo-context-script $explicit."
    return 1
  fi
  if [ -n "${AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT:-}" ]; then
    if [ -f "$AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT" ]; then
      REPO_CONTEXT_SCRIPT="$AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT"
      return 0
    fi
    SCRIPT_RESOLVE_REASON="repo-context-script-not-found"
    warn "No file at \$AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT ($AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT)."
    return 1
  fi
  here="$(default_script_dir)"
  sib="$here/../repository-context/repo-context.sh"
  if [ -f "$sib" ]; then REPO_CONTEXT_SCRIPT="$sib"; return 0; fi
  SCRIPT_RESOLVE_REASON="repo-context-script-not-found"
  warn "Could not find repo-context.sh as a sibling skill at $sib. Pass --repo-context-script <path> or set \$AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT."
  return 1
}

# ---- argument parsing -------------------------------------------------

parse_gather_args() {
  REF="" REPO="" CONSUMER_REPO="" ORG_FLAG="" RUBRIC_FLAG="" WI_SCRIPT_FLAG="" RC_SCRIPT_FLAG=""
  SYMBOLS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="${2:-}"; shift 2 ;;
      --consumer-repo) CONSUMER_REPO="${2:-}"; shift 2 ;;
      --org) ORG_FLAG="${2:-}"; shift 2 ;;
      --rubric) RUBRIC_FLAG="${2:-}"; shift 2 ;;
      --symbol) SYMBOLS+=("${2:-}"); shift 2 ;;
      --work-intake-script) WI_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      --repo-context-script) RC_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *) if [ -z "$REF" ]; then REF="$1"; else fail "Unexpected extra argument: $1"; fi; shift ;;
    esac
  done
  [ -n "$REF" ] || fail "A work item id or work item URL is required (see --help)."
  [ -n "$REPO" ] || fail "--repo <path> is required (see --help)."
}

parse_record_args() {
  REF="" REPO="" CONSUMER_REPO="" ORG_FLAG="" RUBRIC_FLAG="" WI_SCRIPT_FLAG="" RC_SCRIPT_FLAG="" CONTENT_FILE=""
  SYMBOLS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="${2:-}"; shift 2 ;;
      --consumer-repo) CONSUMER_REPO="${2:-}"; shift 2 ;;
      --org) ORG_FLAG="${2:-}"; shift 2 ;;
      --rubric) RUBRIC_FLAG="${2:-}"; shift 2 ;;
      --symbol) SYMBOLS+=("${2:-}"); shift 2 ;;
      --content-file) CONTENT_FILE="${2:-}"; shift 2 ;;
      --work-intake-script) WI_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      --repo-context-script) RC_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *) if [ -z "$REF" ]; then REF="$1"; else fail "Unexpected extra argument: $1"; fi; shift ;;
    esac
  done
  [ -n "$REF" ] || fail "A work item id or work item URL is required (see --help)."
  [ -n "$REPO" ] || fail "--repo <path> is required (see --help)."
  [ -n "$CONTENT_FILE" ] || fail "--content-file <path> is required (see --help)."
}

parse_show_args() {
  REF="" REPO="" CONSUMER_REPO="" ORG_FLAG="" RUBRIC_FLAG="" WI_SCRIPT_FLAG="" RC_SCRIPT_FLAG=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="${2:-}"; shift 2 ;;
      --consumer-repo) CONSUMER_REPO="${2:-}"; shift 2 ;;
      --org) ORG_FLAG="${2:-}"; shift 2 ;;
      --rubric) RUBRIC_FLAG="${2:-}"; shift 2 ;;
      --work-intake-script) WI_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      --repo-context-script) RC_SCRIPT_FLAG="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *) if [ -z "$REF" ]; then REF="$1"; else fail "Unexpected extra argument: $1"; fi; shift ;;
    esac
  done
  [ -n "$REF" ] || fail "A work item id or work item URL is required (see --help)."
  [ -n "$REPO" ] || fail "--repo <path> is required (see --help)."
}

parse_approve_reject_args() {
  REF="" REPO="" CONSUMER_REPO="" ORG_FLAG=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="${2:-}"; shift 2 ;;
      --consumer-repo) CONSUMER_REPO="${2:-}"; shift 2 ;;
      --org) ORG_FLAG="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *) if [ -z "$REF" ]; then REF="$1"; else fail "Unexpected extra argument: $1"; fi; shift ;;
    esac
  done
  [ -n "$REF" ] || fail "A work item id or work item URL is required (see --help)."
  [ -n "$REPO" ] || fail "--repo <path> is required (see --help)."
}

parse_list_args() {
  REPO=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="${2:-}"; shift 2 ;;
      -h|--help) show_help; exit 0 ;;
      -*) fail "Unknown flag: $1" ;;
      *) fail "Unexpected argument: $1" ;;
    esac
  done
  if [ -n "$REPO" ]; then
    REPO="$(resolve_repo_root_local "$REPO")" || fail "Not inside a git repository (or --repo does not point into one)."
  fi
}

# ---- commands ----------------------------------------------------------

cmd_gather() {
  parse_gather_args "$@"
  resolve_work_intake_script "$WI_SCRIPT_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    return 1
  }
  resolve_repo_context_script "$RC_SCRIPT_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    return 1
  }

  local status_out status_rc repo_root repo_head
  status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$REPO")"
  status_rc=$?
  printf '%s\n' "$status_out"
  if [ "$status_rc" -ne 0 ]; then
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=repo-unavailable\n'
    return 1
  fi
  repo_root="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:repo_root=//p' | head -n1)"
  repo_head="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:head=//p' | head -n1)"

  local consumer_root="" consumer_head=""
  if [ -n "$CONSUMER_REPO" ]; then
    local consumer_status_out consumer_status_rc
    consumer_status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$CONSUMER_REPO")"
    consumer_status_rc=$?
    if [ "$consumer_status_rc" -ne 0 ]; then
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-unavailable\n'
      return 1
    fi
    consumer_root="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:repo_root=//p' | head -n1)"
    consumer_head="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:head=//p' | head -n1)"
    if ! guard_consumer_repo_distinct "$repo_root" "$consumer_root"; then
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-same-as-provider-repo\n'
      return 1
    fi
    printf '>>>CONSUMER-REPO-STATUS>>>\n'
    printf '%s\n' "$consumer_status_out"
    printf '<<<CONSUMER-REPO-STATUS<<<\n'
  fi

  local wi_args=("$REF")
  [ -n "$ORG_FLAG" ] && wi_args+=(--org "$ORG_FLAG")
  [ -n "$RUBRIC_FLAG" ] && wi_args+=(--rubric "$RUBRIC_FLAG")
  local wi_out
  wi_out="$(bash "$WORK_INTAKE_SCRIPT" assess "${wi_args[@]}")"
  printf '%s\n' "$wi_out"
  printf '%s\n' "$wi_out" | grep -q '^item:status=ok$' || return 1

  local item_state req_hash fingerprint_input
  item_state="$(printf '%s\n' "$wi_out" | sed -n 's/^item:state=//p' | head -n1)"
  req_hash="$(digest_string "$(extract_requirement_text "$wi_out")")"
  printf 'plan:requirement_hash=%s\n' "$req_hash"
  fingerprint_input="${req_hash}|${item_state}|${repo_head}"
  [ -n "$consumer_head" ] && fingerprint_input="${fingerprint_input}|${consumer_head}"
  printf 'plan:fingerprint=%s\n' "$(digest_string "$fingerprint_input")"

  local sym
  for sym in "${SYMBOLS[@]+"${SYMBOLS[@]}"}"; do
    if [ -n "$consumer_root" ]; then
      printf '>>>REPO-RELATION symbol=%s>>>\n' "$sym"
      bash "$REPO_CONTEXT_SCRIPT" relate "$sym" "$repo_root" "$consumer_root" || true
      printf '<<<REPO-RELATION<<<\n'
    else
      printf '>>>REPO-CONTEXT symbol=%s>>>\n' "$sym"
      bash "$REPO_CONTEXT_SCRIPT" lookup "$sym" "$repo_root"
      printf '<<<REPO-CONTEXT<<<\n'
    fi
  done
}

cmd_record() {
  parse_record_args "$@"

  if [ ! -s "$CONTENT_FILE" ]; then
    printf 'plan:status=rejected-input\n'
    printf 'plan:reason=content-file-missing-or-empty\n'
    warn "No usable content at --content-file ${CONTENT_FILE:-<none>}."
    return 1
  fi

  resolve_work_intake_script "$WI_SCRIPT_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    return 1
  }
  resolve_repo_context_script "$RC_SCRIPT_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    return 1
  }

  local status_out status_rc repo_root repo_head repo_dirty
  status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$REPO")"
  status_rc=$?
  printf '%s\n' "$status_out"
  if [ "$status_rc" -ne 0 ]; then
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=repo-unavailable\n'
    return 1
  fi
  repo_root="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:repo_root=//p' | head -n1)"
  repo_head="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:head=//p' | head -n1)"
  repo_dirty="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:dirty=//p' | head -n1)"

  local consumer_root="" consumer_head="" consumer_dirty=""
  if [ -n "$CONSUMER_REPO" ]; then
    local consumer_status_out consumer_status_rc
    consumer_status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$CONSUMER_REPO")"
    consumer_status_rc=$?
    printf '%s\n' "$consumer_status_out"
    if [ "$consumer_status_rc" -ne 0 ]; then
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-unavailable\n'
      return 1
    fi
    consumer_root="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:repo_root=//p' | head -n1)"
    consumer_head="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:head=//p' | head -n1)"
    consumer_dirty="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:dirty=//p' | head -n1)"
    if ! guard_consumer_repo_distinct "$repo_root" "$consumer_root"; then
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-same-as-provider-repo\n'
      return 1
    fi
  fi

  local wi_args=("$REF")
  [ -n "$ORG_FLAG" ] && wi_args+=(--org "$ORG_FLAG")
  [ -n "$RUBRIC_FLAG" ] && wi_args+=(--rubric "$RUBRIC_FLAG")
  local wi_out
  wi_out="$(bash "$WORK_INTAKE_SCRIPT" show "${wi_args[@]}")"
  printf '%s\n' "$wi_out"
  printf '%s\n' "$wi_out" | grep -q '^item:status=ok$' || return 1

  local item_id item_org item_type item_title item_url item_state req_hash
  item_id="$(printf '%s\n' "$wi_out" | sed -n 's/^item:id=//p' | head -n1)"
  item_org="$(printf '%s\n' "$wi_out" | sed -n 's/^item:org=//p' | head -n1)"
  item_type="$(printf '%s\n' "$wi_out" | sed -n 's/^item:type=//p' | head -n1)"
  item_title="$(printf '%s\n' "$wi_out" | sed -n 's/^item:title=//p' | head -n1)"
  item_url="$(printf '%s\n' "$wi_out" | sed -n 's/^item:url=//p' | head -n1)"
  item_state="$(printf '%s\n' "$wi_out" | sed -n 's/^item:state=//p' | head -n1)"
  req_hash="$(digest_string "$(extract_requirement_text "$wi_out")")"

  local key dir staging rubric_label symbols_label
  key="$(plan_key_for "$item_org" "$item_id" "$repo_root" "$consumer_root")"
  dir="$(plan_dir_for "$key")"
  rubric_label="${RUBRIC_FLAG:-default}"
  if [ "${#SYMBOLS[@]}" -gt 0 ]; then symbols_label="${SYMBOLS[*]}"; else symbols_label="none"; fi

  local prior_approved_at="" prior_approved_hash="" prior_approved_state="" prior_approved_head="" prior_approved_dirty="" prior_rejected_at=""
  local prior_approved_consumer_head="" prior_approved_consumer_dirty=""
  if [ -f "$dir/plan.txt" ]; then
    prior_approved_at="$(read_field "$dir/plan.txt" approved_at 2>/dev/null || true)"
    prior_approved_hash="$(read_field "$dir/plan.txt" approved_requirement_hash 2>/dev/null || true)"
    prior_approved_state="$(read_field "$dir/plan.txt" approved_item_state 2>/dev/null || true)"
    prior_approved_head="$(read_field "$dir/plan.txt" approved_repo_head 2>/dev/null || true)"
    prior_approved_dirty="$(read_field "$dir/plan.txt" approved_repo_dirty 2>/dev/null || true)"
    prior_approved_consumer_head="$(read_field "$dir/plan.txt" approved_consumer_repo_head 2>/dev/null || true)"
    prior_approved_consumer_dirty="$(read_field "$dir/plan.txt" approved_consumer_repo_dirty 2>/dev/null || true)"
    prior_rejected_at="$(read_field "$dir/plan.txt" rejected_at 2>/dev/null || true)"
  fi

  mkdir -p "$(plan_store_home)"
  staging="$(mktemp -d "$(plan_store_home)/.staging.XXXXXX")" || fail "Could not create a staging directory under $(plan_store_home)."
  cp "$CONTENT_FILE" "$staging/plan.md"

  local now
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  {
    printf 'schema_version: 1\n'
    printf 'work_item_org: %s\n' "$item_org"
    printf 'work_item_id: %s\n' "$item_id"
    printf 'work_item_type: %s\n' "$item_type"
    printf 'work_item_title: %s\n' "$item_title"
    printf 'work_item_url: %s\n' "$item_url"
    printf 'repo_root: %s\n' "$repo_root"
    if [ -n "$consumer_root" ]; then
      printf 'consumer_repo_root: %s\n' "$consumer_root"
    fi
    printf 'symbols: %s\n' "$symbols_label"
    printf 'rubric_path: %s\n' "$rubric_label"
    printf 'status: pending\n'
    printf 'recorded_at: %s\n' "$now"
    printf 'recorded_requirement_hash: %s\n' "$req_hash"
    printf 'recorded_item_state: %s\n' "$item_state"
    printf 'recorded_repo_head: %s\n' "$repo_head"
    printf 'recorded_repo_dirty: %s\n' "$repo_dirty"
    if [ -n "$consumer_root" ]; then
      printf 'recorded_consumer_repo_head: %s\n' "$consumer_head"
      printf 'recorded_consumer_repo_dirty: %s\n' "$consumer_dirty"
    fi
    if [ -n "$prior_approved_at" ]; then
      printf 'approved_at: %s\n' "$prior_approved_at"
      printf 'approved_requirement_hash: %s\n' "$prior_approved_hash"
      printf 'approved_item_state: %s\n' "$prior_approved_state"
      printf 'approved_repo_head: %s\n' "$prior_approved_head"
      printf 'approved_repo_dirty: %s\n' "$prior_approved_dirty"
      if [ -n "$prior_approved_consumer_head" ]; then
        printf 'approved_consumer_repo_head: %s\n' "$prior_approved_consumer_head"
        printf 'approved_consumer_repo_dirty: %s\n' "$prior_approved_consumer_dirty"
      fi
    fi
    [ -n "$prior_rejected_at" ] && printf 'rejected_at: %s\n' "$prior_rejected_at"
  } > "$staging/plan.txt"

  rm -rf "$dir"
  mv "$staging" "$dir"

  printf 'plan:status=recorded\n'
  printf 'plan:id=%s\n' "$key"
  printf 'plan:work_item_id=%s\n' "$item_id"
  printf 'plan:work_item_title=%s\n' "$item_title"
  printf 'plan:repo_root=%s\n' "$repo_root"
  if [ -n "$consumer_root" ]; then
    printf 'plan:consumer_repo_root=%s\n' "$consumer_root"
  fi
  printf 'plan:recorded_at=%s\n' "$now"
  printf 'plan:approval_status=pending\n'
}

cmd_approve() {
  parse_approve_reject_args "$@"
  resolve_org_and_id "$REF" "$ORG_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$RESOLVE_REASON"
    return 1
  }
  local repo_root
  repo_root="$(resolve_repo_root_local "$REPO")" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=repo-unavailable\n'
    warn "Not inside a git repository (or --repo does not point into one): $REPO"
    return 1
  }
  local consumer_root=""
  if [ -n "$CONSUMER_REPO" ]; then
    consumer_root="$(resolve_repo_root_local "$CONSUMER_REPO")" || {
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-unavailable\n'
      warn "Not inside a git repository (or --consumer-repo does not point into one): $CONSUMER_REPO"
      return 1
    }
  fi
  local key dir
  key="$(plan_key_for "$RESOLVED_ORG" "$RESOLVED_ID" "$repo_root" "$consumer_root")"
  dir="$(plan_dir_for "$key")"
  if [ ! -f "$dir/plan.txt" ]; then
    printf 'plan:status=not_found\n'
    printf 'plan:id=%s\n' "$key"
    warn "No recorded plan for this work item and repository. Run 'record' first."
    return 1
  fi

  local f_org f_id f_type f_title f_url f_repo f_consumer_repo f_symbols f_rubric
  local f_rec_at f_rec_hash f_rec_state f_rec_head f_rec_dirty f_rec_consumer_head f_rec_consumer_dirty f_rejected_at
  f_org="$(read_field "$dir/plan.txt" work_item_org)"
  f_id="$(read_field "$dir/plan.txt" work_item_id)"
  f_type="$(read_field "$dir/plan.txt" work_item_type)"
  f_title="$(read_field "$dir/plan.txt" work_item_title)"
  f_url="$(read_field "$dir/plan.txt" work_item_url)"
  f_repo="$(read_field "$dir/plan.txt" repo_root)"
  f_consumer_repo="$(read_field "$dir/plan.txt" consumer_repo_root 2>/dev/null || true)"
  f_symbols="$(read_field "$dir/plan.txt" symbols)"
  f_rubric="$(read_field "$dir/plan.txt" rubric_path)"
  f_rec_at="$(read_field "$dir/plan.txt" recorded_at)"
  f_rec_hash="$(read_field "$dir/plan.txt" recorded_requirement_hash)"
  f_rec_state="$(read_field "$dir/plan.txt" recorded_item_state)"
  f_rec_head="$(read_field "$dir/plan.txt" recorded_repo_head)"
  f_rec_dirty="$(read_field "$dir/plan.txt" recorded_repo_dirty)"
  f_rec_consumer_head="$(read_field "$dir/plan.txt" recorded_consumer_repo_head 2>/dev/null || true)"
  f_rec_consumer_dirty="$(read_field "$dir/plan.txt" recorded_consumer_repo_dirty 2>/dev/null || true)"
  f_rejected_at="$(read_field "$dir/plan.txt" rejected_at 2>/dev/null || true)"

  local now staging
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  staging="$(mktemp -d "$(plan_store_home)/.staging.XXXXXX")" || fail "Could not create a staging directory."
  cp "$dir/plan.md" "$staging/plan.md"
  {
    printf 'schema_version: 1\n'
    printf 'work_item_org: %s\n' "$f_org"
    printf 'work_item_id: %s\n' "$f_id"
    printf 'work_item_type: %s\n' "$f_type"
    printf 'work_item_title: %s\n' "$f_title"
    printf 'work_item_url: %s\n' "$f_url"
    printf 'repo_root: %s\n' "$f_repo"
    if [ -n "$f_consumer_repo" ]; then
      printf 'consumer_repo_root: %s\n' "$f_consumer_repo"
    fi
    printf 'symbols: %s\n' "$f_symbols"
    printf 'rubric_path: %s\n' "$f_rubric"
    printf 'status: approved\n'
    printf 'recorded_at: %s\n' "$f_rec_at"
    printf 'recorded_requirement_hash: %s\n' "$f_rec_hash"
    printf 'recorded_item_state: %s\n' "$f_rec_state"
    printf 'recorded_repo_head: %s\n' "$f_rec_head"
    printf 'recorded_repo_dirty: %s\n' "$f_rec_dirty"
    if [ -n "$f_consumer_repo" ]; then
      printf 'recorded_consumer_repo_head: %s\n' "$f_rec_consumer_head"
      printf 'recorded_consumer_repo_dirty: %s\n' "$f_rec_consumer_dirty"
    fi
    printf 'approved_at: %s\n' "$now"
    printf 'approved_requirement_hash: %s\n' "$f_rec_hash"
    printf 'approved_item_state: %s\n' "$f_rec_state"
    printf 'approved_repo_head: %s\n' "$f_rec_head"
    printf 'approved_repo_dirty: %s\n' "$f_rec_dirty"
    if [ -n "$f_consumer_repo" ]; then
      printf 'approved_consumer_repo_head: %s\n' "$f_rec_consumer_head"
      printf 'approved_consumer_repo_dirty: %s\n' "$f_rec_consumer_dirty"
    fi
    [ -n "$f_rejected_at" ] && printf 'rejected_at: %s\n' "$f_rejected_at"
  } > "$staging/plan.txt"
  rm -rf "$dir"
  mv "$staging" "$dir"

  printf 'plan:status=approved\n'
  printf 'plan:id=%s\n' "$key"
  printf 'plan:approval_status=approved\n'
  printf 'plan:approved_at=%s\n' "$now"
  printf 'plan:approved_repo_head=%s\n' "$f_rec_head"
  printf 'plan:approved_item_state=%s\n' "$f_rec_state"
  if [ -n "$f_consumer_repo" ]; then
    printf 'plan:approved_consumer_repo_head=%s\n' "$f_rec_consumer_head"
  fi
}

cmd_reject() {
  parse_approve_reject_args "$@"
  resolve_org_and_id "$REF" "$ORG_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$RESOLVE_REASON"
    return 1
  }
  local repo_root
  repo_root="$(resolve_repo_root_local "$REPO")" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=repo-unavailable\n'
    warn "Not inside a git repository (or --repo does not point into one): $REPO"
    return 1
  }
  local consumer_root=""
  if [ -n "$CONSUMER_REPO" ]; then
    consumer_root="$(resolve_repo_root_local "$CONSUMER_REPO")" || {
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-unavailable\n'
      warn "Not inside a git repository (or --consumer-repo does not point into one): $CONSUMER_REPO"
      return 1
    }
  fi
  local key dir
  key="$(plan_key_for "$RESOLVED_ORG" "$RESOLVED_ID" "$repo_root" "$consumer_root")"
  dir="$(plan_dir_for "$key")"
  if [ ! -f "$dir/plan.txt" ]; then
    printf 'plan:status=not_found\n'
    printf 'plan:id=%s\n' "$key"
    warn "No recorded plan for this work item and repository. Run 'record' first."
    return 1
  fi

  local f_org f_id f_type f_title f_url f_repo f_consumer_repo f_symbols f_rubric
  local f_rec_at f_rec_hash f_rec_state f_rec_head f_rec_dirty f_rec_consumer_head f_rec_consumer_dirty
  local f_approved_at f_approved_hash f_approved_state f_approved_head f_approved_dirty
  local f_approved_consumer_head f_approved_consumer_dirty
  f_org="$(read_field "$dir/plan.txt" work_item_org)"
  f_id="$(read_field "$dir/plan.txt" work_item_id)"
  f_type="$(read_field "$dir/plan.txt" work_item_type)"
  f_title="$(read_field "$dir/plan.txt" work_item_title)"
  f_url="$(read_field "$dir/plan.txt" work_item_url)"
  f_repo="$(read_field "$dir/plan.txt" repo_root)"
  f_consumer_repo="$(read_field "$dir/plan.txt" consumer_repo_root 2>/dev/null || true)"
  f_symbols="$(read_field "$dir/plan.txt" symbols)"
  f_rubric="$(read_field "$dir/plan.txt" rubric_path)"
  f_rec_at="$(read_field "$dir/plan.txt" recorded_at)"
  f_rec_hash="$(read_field "$dir/plan.txt" recorded_requirement_hash)"
  f_rec_state="$(read_field "$dir/plan.txt" recorded_item_state)"
  f_rec_head="$(read_field "$dir/plan.txt" recorded_repo_head)"
  f_rec_dirty="$(read_field "$dir/plan.txt" recorded_repo_dirty)"
  f_rec_consumer_head="$(read_field "$dir/plan.txt" recorded_consumer_repo_head 2>/dev/null || true)"
  f_rec_consumer_dirty="$(read_field "$dir/plan.txt" recorded_consumer_repo_dirty 2>/dev/null || true)"
  f_approved_at="$(read_field "$dir/plan.txt" approved_at 2>/dev/null || true)"
  f_approved_hash="$(read_field "$dir/plan.txt" approved_requirement_hash 2>/dev/null || true)"
  f_approved_state="$(read_field "$dir/plan.txt" approved_item_state 2>/dev/null || true)"
  f_approved_head="$(read_field "$dir/plan.txt" approved_repo_head 2>/dev/null || true)"
  f_approved_dirty="$(read_field "$dir/plan.txt" approved_repo_dirty 2>/dev/null || true)"
  f_approved_consumer_head="$(read_field "$dir/plan.txt" approved_consumer_repo_head 2>/dev/null || true)"
  f_approved_consumer_dirty="$(read_field "$dir/plan.txt" approved_consumer_repo_dirty 2>/dev/null || true)"

  local now staging
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  staging="$(mktemp -d "$(plan_store_home)/.staging.XXXXXX")" || fail "Could not create a staging directory."
  cp "$dir/plan.md" "$staging/plan.md"
  {
    printf 'schema_version: 1\n'
    printf 'work_item_org: %s\n' "$f_org"
    printf 'work_item_id: %s\n' "$f_id"
    printf 'work_item_type: %s\n' "$f_type"
    printf 'work_item_title: %s\n' "$f_title"
    printf 'work_item_url: %s\n' "$f_url"
    printf 'repo_root: %s\n' "$f_repo"
    if [ -n "$f_consumer_repo" ]; then
      printf 'consumer_repo_root: %s\n' "$f_consumer_repo"
    fi
    printf 'symbols: %s\n' "$f_symbols"
    printf 'rubric_path: %s\n' "$f_rubric"
    printf 'status: rejected\n'
    printf 'recorded_at: %s\n' "$f_rec_at"
    printf 'recorded_requirement_hash: %s\n' "$f_rec_hash"
    printf 'recorded_item_state: %s\n' "$f_rec_state"
    printf 'recorded_repo_head: %s\n' "$f_rec_head"
    printf 'recorded_repo_dirty: %s\n' "$f_rec_dirty"
    if [ -n "$f_consumer_repo" ]; then
      printf 'recorded_consumer_repo_head: %s\n' "$f_rec_consumer_head"
      printf 'recorded_consumer_repo_dirty: %s\n' "$f_rec_consumer_dirty"
    fi
    if [ -n "$f_approved_at" ]; then
      printf 'approved_at: %s\n' "$f_approved_at"
      printf 'approved_requirement_hash: %s\n' "$f_approved_hash"
      printf 'approved_item_state: %s\n' "$f_approved_state"
      printf 'approved_repo_head: %s\n' "$f_approved_head"
      printf 'approved_repo_dirty: %s\n' "$f_approved_dirty"
      if [ -n "$f_consumer_repo" ]; then
        printf 'approved_consumer_repo_head: %s\n' "$f_approved_consumer_head"
        printf 'approved_consumer_repo_dirty: %s\n' "$f_approved_consumer_dirty"
      fi
    fi
    printf 'rejected_at: %s\n' "$now"
  } > "$staging/plan.txt"
  rm -rf "$dir"
  mv "$staging" "$dir"

  printf 'plan:status=rejected\n'
  printf 'plan:id=%s\n' "$key"
  printf 'plan:approval_status=rejected\n'
  printf 'plan:rejected_at=%s\n' "$now"
}

cmd_show() {
  parse_show_args "$@"
  resolve_org_and_id "$REF" "$ORG_FLAG" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=%s\n' "$RESOLVE_REASON"
    return 1
  }
  local repo_root
  repo_root="$(resolve_repo_root_local "$REPO")" || {
    printf 'plan:status=unavailable\n'
    printf 'plan:reason=repo-unavailable\n'
    warn "Not inside a git repository (or --repo does not point into one): $REPO"
    return 1
  }
  local consumer_root=""
  if [ -n "$CONSUMER_REPO" ]; then
    consumer_root="$(resolve_repo_root_local "$CONSUMER_REPO")" || {
      printf 'plan:status=unavailable\n'
      printf 'plan:reason=consumer-repo-unavailable\n'
      warn "Not inside a git repository (or --consumer-repo does not point into one): $CONSUMER_REPO"
      return 1
    }
  fi
  local key dir
  key="$(plan_key_for "$RESOLVED_ORG" "$RESOLVED_ID" "$repo_root" "$consumer_root")"
  dir="$(plan_dir_for "$key")"
  if [ ! -f "$dir/plan.txt" ]; then
    printf 'plan:status=not_found\n'
    printf 'plan:id=%s\n' "$key"
    return 1
  fi

  printf 'plan:status=found\n'
  printf 'plan:id=%s\n' "$key"
  printf 'plan:work_item_org=%s\n' "$(read_field "$dir/plan.txt" work_item_org)"
  printf 'plan:work_item_id=%s\n' "$(read_field "$dir/plan.txt" work_item_id)"
  printf 'plan:work_item_type=%s\n' "$(read_field "$dir/plan.txt" work_item_type)"
  printf 'plan:work_item_title=%s\n' "$(read_field "$dir/plan.txt" work_item_title)"
  printf 'plan:work_item_url=%s\n' "$(read_field "$dir/plan.txt" work_item_url)"
  printf 'plan:repo_root=%s\n' "$(read_field "$dir/plan.txt" repo_root)"
  local stored_consumer_repo
  stored_consumer_repo="$(read_field "$dir/plan.txt" consumer_repo_root 2>/dev/null || true)"
  [ -n "$stored_consumer_repo" ] && printf 'plan:consumer_repo_root=%s\n' "$stored_consumer_repo"
  printf 'plan:symbols=%s\n' "$(read_field "$dir/plan.txt" symbols)"
  local status
  status="$(read_field "$dir/plan.txt" status)"
  printf 'plan:approval_status=%s\n' "$status"
  printf 'plan:recorded_at=%s\n' "$(read_field "$dir/plan.txt" recorded_at)"
  local approved_at rejected_at
  approved_at="$(read_field "$dir/plan.txt" approved_at 2>/dev/null || true)"
  [ -n "$approved_at" ] && printf 'plan:approved_at=%s\n' "$approved_at"
  rejected_at="$(read_field "$dir/plan.txt" rejected_at 2>/dev/null || true)"
  [ -n "$rejected_at" ] && printf 'plan:rejected_at=%s\n' "$rejected_at"

  printf '>>>PLAN-CONTENT>>>\n'
  cat "$dir/plan.md"
  printf '<<<PLAN-CONTENT<<<\n'

  resolve_work_intake_script "$WI_SCRIPT_FLAG" || {
    printf 'plan:comparison=unavailable\n'
    printf 'plan:comparison_reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    printf 'plan:executable=no\n'
    return 0
  }
  resolve_repo_context_script "$RC_SCRIPT_FLAG" || {
    printf 'plan:comparison=unavailable\n'
    printf 'plan:comparison_reason=%s\n' "$SCRIPT_RESOLVE_REASON"
    printf 'plan:executable=no\n'
    return 0
  }

  local status_out status_rc cur_head
  status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$REPO")"
  status_rc=$?
  if [ "$status_rc" -ne 0 ]; then
    printf 'plan:comparison=unavailable\n'
    printf 'plan:comparison_reason=repo-unavailable\n'
    printf 'plan:executable=no\n'
    return 0
  fi
  cur_head="$(printf '%s\n' "$status_out" | sed -n 's/^ctx:head=//p' | head -n1)"

  local cur_consumer_head=""
  if [ -n "$stored_consumer_repo" ]; then
    local consumer_status_out consumer_status_rc
    consumer_status_out="$(bash "$REPO_CONTEXT_SCRIPT" status "$CONSUMER_REPO")"
    consumer_status_rc=$?
    if [ "$consumer_status_rc" -ne 0 ]; then
      printf 'plan:comparison=unavailable\n'
      printf 'plan:comparison_reason=consumer-repo-unavailable\n'
      printf 'plan:executable=no\n'
      return 0
    fi
    cur_consumer_head="$(printf '%s\n' "$consumer_status_out" | sed -n 's/^ctx:head=//p' | head -n1)"
  fi

  local wi_args=("$REF")
  [ -n "$ORG_FLAG" ] && wi_args+=(--org "$ORG_FLAG")
  [ -n "$RUBRIC_FLAG" ] && wi_args+=(--rubric "$RUBRIC_FLAG")
  local wi_out
  wi_out="$(bash "$WORK_INTAKE_SCRIPT" show "${wi_args[@]}")"
  if ! printf '%s\n' "$wi_out" | grep -q '^item:status=ok$'; then
    local reason
    reason="$(printf '%s\n' "$wi_out" | sed -n 's/^item:reason=//p' | head -n1)"
    printf 'plan:comparison=unavailable\n'
    printf 'plan:comparison_reason=%s\n' "${reason:-ado-request-failed}"
    printf 'plan:executable=no\n'
    return 0
  fi

  local cur_state cur_req_hash
  cur_state="$(printf '%s\n' "$wi_out" | sed -n 's/^item:state=//p' | head -n1)"
  cur_req_hash="$(digest_string "$(extract_requirement_text "$wi_out")")"

  local baseline_hash baseline_state baseline_head baseline_consumer_head
  if [ "$status" = "approved" ]; then
    baseline_hash="$(read_field "$dir/plan.txt" approved_requirement_hash)"
    baseline_state="$(read_field "$dir/plan.txt" approved_item_state)"
    baseline_head="$(read_field "$dir/plan.txt" approved_repo_head)"
    baseline_consumer_head="$(read_field "$dir/plan.txt" approved_consumer_repo_head 2>/dev/null || true)"
  else
    baseline_hash="$(read_field "$dir/plan.txt" recorded_requirement_hash)"
    baseline_state="$(read_field "$dir/plan.txt" recorded_item_state)"
    baseline_head="$(read_field "$dir/plan.txt" recorded_repo_head)"
    baseline_consumer_head="$(read_field "$dir/plan.txt" recorded_consumer_repo_head 2>/dev/null || true)"
  fi

  local changed_req changed_state changed_head changed_consumer_head comparison executable
  if [ "$cur_req_hash" = "$baseline_hash" ]; then changed_req=no; else changed_req=yes; fi
  if [ "$cur_state" = "$baseline_state" ]; then changed_state=no; else changed_state=yes; fi
  if [ "$cur_head" = "$baseline_head" ]; then changed_head=no; else changed_head=yes; fi
  if [ -n "$stored_consumer_repo" ]; then
    if [ "$cur_consumer_head" = "$baseline_consumer_head" ]; then changed_consumer_head=no; else changed_consumer_head=yes; fi
  else
    changed_consumer_head=no
  fi
  if [ "$changed_req" = no ] && [ "$changed_state" = no ] && [ "$changed_head" = no ] && [ "$changed_consumer_head" = no ]; then
    comparison=unchanged
  else
    comparison=changed
  fi
  if [ "$status" = "approved" ] && [ "$comparison" = "unchanged" ]; then
    executable=yes
  else
    executable=no
  fi

  printf 'plan:changed_requirement_text=%s\n' "$changed_req"
  printf 'plan:changed_item_state=%s\n' "$changed_state"
  printf 'plan:changed_repo_head=%s\n' "$changed_head"
  printf 'plan:current_item_state=%s\n' "$cur_state"
  printf 'plan:current_repo_head=%s\n' "$cur_head"
  if [ -n "$stored_consumer_repo" ]; then
    printf 'plan:changed_consumer_repo_head=%s\n' "$changed_consumer_head"
    printf 'plan:current_consumer_repo_head=%s\n' "$cur_consumer_head"
  fi
  printf 'plan:comparison=%s\n' "$comparison"
  printf 'plan:executable=%s\n' "$executable"
}

cmd_list() {
  parse_list_args "$@"
  local home count=0 d repo
  home="$(plan_store_home)"
  if [ -d "$home" ]; then
    for d in "$home"/*/; do
      [ -d "$d" ] || continue
      [ -f "$d/plan.txt" ] || continue
      repo="$(read_field "$d/plan.txt" repo_root)"
      if [ -n "$REPO" ] && [ "$repo" != "$REPO" ]; then continue; fi
      printf 'PLAN id=%s work_item_id=%s work_item_title=%s repo_root=%s status=%s recorded_at=%s approved_at=%s consumer_repo_root=%s\n' \
        "$(basename "$d")" \
        "$(read_field "$d/plan.txt" work_item_id)" \
        "$(read_field "$d/plan.txt" work_item_title)" \
        "$repo" \
        "$(read_field "$d/plan.txt" status)" \
        "$(read_field "$d/plan.txt" recorded_at)" \
        "$(read_field "$d/plan.txt" approved_at 2>/dev/null || echo none)" \
        "$(read_field "$d/plan.txt" consumer_repo_root 2>/dev/null || echo none)"
      count=$((count + 1))
    done
  fi
  printf 'plan:count=%s\n' "$count"
}

ACTION="${1:-}"
ARGS=()
[ "$#" -gt 0 ] && ARGS=("${@:2}")

# ${ARGS[@]+"${ARGS[@]}"}, not the bare "${ARGS[@]}" -- see work-intake.sh's
# identical comment: bash 3.2 (macOS's default) raises "unbound variable"
# under `set -u` when expanding a genuinely empty array.
case "$ACTION" in
  gather)            cmd_gather "${ARGS[@]+"${ARGS[@]}"}" ;;
  record)            cmd_record "${ARGS[@]+"${ARGS[@]}"}" ;;
  approve)           cmd_approve "${ARGS[@]+"${ARGS[@]}"}" ;;
  reject)            cmd_reject "${ARGS[@]+"${ARGS[@]}"}" ;;
  show)              cmd_show "${ARGS[@]+"${ARGS[@]}"}" ;;
  list)              cmd_list "${ARGS[@]+"${ARGS[@]}"}" ;;
  --help|-h|help|"") show_help ;;
  *) fail "Unknown command: $ACTION (see --help)" ;;
esac
