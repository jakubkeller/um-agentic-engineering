#!/usr/bin/env bash
# deliver-pbi.sh: deterministic stage bookkeeping for the `pbi-delivery`
# Kiro skill (see SKILL.md in this same directory). PBI 298339.
#
# Usage:
#   deliver-pbi.sh work    <id-or-url> --repo <path> [--consumer-repo <path>]
#                          [--org <url>] [--rubric <path>] [--max-retries <n>]
#                          [--solution-plan-script <path>] [--commit]
#                                                  The one command an engineer
#                                                  (or the agent, on their
#                                                  behalf) ever needs: creates
#                                                  the delivery record the
#                                                  first time, or re-checks it
#                                                  against real Git state every
#                                                  time after, same as
#                                                  begin-then-resume, with no
#                                                  need to track or choose
#                                                  between the two. By default,
#                                                  the agent implements but
#                                                  never runs `git commit` on
#                                                  the engineer's behalf;
#                                                  pass --commit once to allow
#                                                  it, recorded on the delivery
#                                                  record from then on. See
#                                                  SKILL.md for how the agent
#                                                  loops this with `advance`
#                                                  to actually carry the work
#                                                  through, unattended.
#
# The rest below are the primitives `work` is built from, used directly
# only for recovery/inspection (or by `work` itself), never something an
# engineer needs to choose between day to day.
#   deliver-pbi.sh begin   <id-or-url> --repo <path> [--consumer-repo <path>]
#                          [--org <url>] [--rubric <path>] [--max-retries <n>]
#                          [--solution-plan-script <path>] [--commit]
#                                                  Load or create the delivery
#                                                  record; refresh intake/
#                                                  context/planning stage
#                                                  status from solution-plan.sh
#                                                  (never from work-intake.sh or
#                                                  repo-context.sh directly) and
#                                                  the acceptance-criteria list
#                                                  from solution-plan.sh gather.
#                                                  Also computes this
#                                                  delivery's one branch name,
#                                                  once: feature/<id>-<slug>,
#                                                  or bugfix/<id>-<slug> for a
#                                                  Bug, from the item's own
#                                                  type and title, never
#                                                  recomputed later. Records
#                                                  `auto_commit` (`no` by
#                                                  default, `yes` once --commit
#                                                  is ever passed; never
#                                                  reverts back to `no` by
#                                                  omission). Reports the
#                                                  stage table, the branch
#                                                  name, auto_commit, and which
#                                                  stage to do next. Never
#                                                  re-checks real Git state
#                                                  against an already-complete
#                                                  implementation; use `work`
#                                                  or `resume` for that.
#   deliver-pbi.sh status  <id-or-url> --repo <path> [--consumer-repo <path>] [--raw]
#                                                  Print the stored record as-is,
#                                                  no subprocess calls.
#   deliver-pbi.sh advance <id-or-url> --repo <path> [--consumer-repo <path>]
#                          --stage <name> --outcome <success|failure|unavailable>
#                          [--reason <text>] [--evidence-file <path>]
#                          [--criterion "<n>=<verified|failed|unavailable>"]...
#                          [--pr-url <url>] [--force]
#                                                  Record what actually happened
#                                                  for one stage the agent (or a
#                                                  not-yet-installed downstream
#                                                  skill) just attempted.
#                                                  implementation: refuses
#                                                  `success` while planning
#                                                  is not yet complete
#                                                  (engineer-approved),
#                                                  without --force, so code
#                                                  changes never begin ahead
#                                                  of approval; also refuses
#                                                  `success` when the
#                                                  repository's current branch
#                                                  does not match this
#                                                  delivery's own
#                                                  `branch_name`, or while the
#                                                  repository is still dirty
#                                                  (uncommitted changes),
#                                                  without --force either way,
#                                                  so evidence is only ever a
#                                                  real commit, never dirty
#                                                  state that could be lost or
#                                                  changed later without
#                                                  detection; otherwise
#                                                  captures the real repo
#                                                  HEAD/branch/dirty state as
#                                                  evidence. acceptance-
#                                                  verification: --criterion
#                                                  updates one AC at a time;
#                                                  stage only reaches `complete`
#                                                  once every known criterion is
#                                                  `verified`. pr-creation:
#                                                  needs --evidence-file <path>
#                                                  holding the PR's own real
#                                                  title/description text, and
#                                                  refuses `success` without
#                                                  --force unless that text
#                                                  actually references this
#                                                  delivery's own work item (by
#                                                  id or URL), so a PR can
#                                                  never be recorded as linked
#                                                  when it was not; also
#                                                  refuses a second `success`
#                                                  (a second real PR URL)
#                                                  without --force, so a retry
#                                                  can never silently double a
#                                                  PR. A `failure` outcome
#                                                  counts against --max-retries;
#                                                  exceeding it blocks the stage
#                                                  until reset-stage.
#   deliver-pbi.sh resume  <id-or-url> --repo <path> [--consumer-repo <path>]
#                                                  Re-derive intake/context/
#                                                  planning the same way begin
#                                                  does, AND re-check the real
#                                                  repo HEAD against the sha
#                                                  recorded for `implementation`.
#                                                  If that sha is no longer an
#                                                  ancestor of HEAD (reset,
#                                                  rebase, a different branch),
#                                                  implementation and every
#                                                  stage after it flip to
#                                                  `stale` rather than being
#                                                  trusted as still done, so a
#                                                  resume after an interruption
#                                                  never reuses work that no
#                                                  longer exists or re-does work
#                                                  that still does.
#   deliver-pbi.sh reset-stage <id-or-url> --repo <path> [--consumer-repo <path>] --stage <name>
#                                                  Clear a blocked stage's retry
#                                                  count. The only way out of
#                                                  `blocked`; never automatic.
#   deliver-pbi.sh list    [--repo <path>]        List locally stored delivery
#                                                  records.
#   deliver-pbi.sh --help
#
# This script never calls `az`, an indexer, or an ADO write verb, and never
# writes code or opens a PR itself. PBI 298339 requires no second intake,
# planning, code-execution, test, or PR engine. intake/context/planning are
# never re-derived from work-intake.sh/repo-context.sh here: this script only
# ever shells out to the existing solution-plan.sh (`show`, `gather`), which
# already orchestrates those two skills and already re-checks drift against
# the live item and repo head. implementation/acceptance-verification/
# pr-creation have no script to call at all right now (acceptance-criteria
# verification and traceable ADO PR creation are future capabilities owned by
# other Features, per PBI 298339's own dependencies); the agent performs or
# attempts them directly and reports the outcome through `advance`, which is
# how a stage can legitimately end up `unavailable` instead of a faked
# success. The only thing this script ever writes is its own local delivery
# record.
#
# Local storage: ${AGENTIC_TOOLKIT_HOME:-$HOME}/.kiro/.um-agentic-engineering/pbi-deliveries/<key>/delivery.txt,
# one flat key/value + repeated-prefix-key file per work item + repository
# pair, the same convention solution-plan.sh's plan-store uses.
#
# Env vars:
#   AGENTIC_WORK_INTAKE_ORG, AGENTIC_WORK_INTAKE_RUBRIC
#                                 Passed straight through to solution-plan.sh
#                                 (which passes them to work-intake.sh), never
#                                 redefined here.
#   AGENTIC_TOOLKIT_HOME         Redirect this skill's own local storage root
#                                 (same variable solution-plan.sh honors).
#   AGENTIC_PBI_DELIVERY_SOLUTION_PLAN_SCRIPT
#                                 Override sibling-script auto-discovery.
set -uo pipefail

info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

STAGES=(intake context planning implementation acceptance-verification pr-creation)
DEFAULT_MAX_RETRIES=3

is_known_stage() {
  local s
  for s in "${STAGES[@]}"; do [ "$s" = "$1" ] && return 0; done
  return 1
}

show_help() {
  cat <<'EOF'
Usage:
  deliver-pbi.sh work    <id-or-url> --repo <path> [--consumer-repo <path>]
                         [--org <url>] [--rubric <path>] [--max-retries <n>]
                         [--solution-plan-script <path>] [--commit]
                                                 The one command to use: begin
                                                 or resume, auto-detected.
  deliver-pbi.sh advance <id-or-url> --repo <path> [--consumer-repo <path>]
                         --stage <name> --outcome <success|failure|unavailable>
                         [--reason <text>] [--evidence-file <path>]
                         [--criterion "<n>=<verified|failed|unavailable>"]...
                         [--pr-url <url>] [--force]
                                                 Report what actually happened
                                                 for one stage.
  deliver-pbi.sh status  <id-or-url> --repo <path> [--consumer-repo <path>] [--raw]
  deliver-pbi.sh list    [--repo <path>]
  deliver-pbi.sh --help

Lower-level primitives work/advance are built from (recovery/inspection,
not day-to-day use):
  deliver-pbi.sh begin   <id-or-url> --repo <path> [--consumer-repo <path>]
                         [--org <url>] [--rubric <path>] [--max-retries <n>]
                         [--solution-plan-script <path>] [--commit]
  deliver-pbi.sh resume  <id-or-url> --repo <path> [--consumer-repo <path>]
  deliver-pbi.sh reset-stage <id-or-url> --repo <path> [--consumer-repo <path>] --stage <name>

Stages, fixed order: intake, context, planning, implementation,
acceptance-verification, pr-creation. intake/context/planning are derived
from solution-plan.sh (never re-fetched directly); the other three are
reported by the agent through `advance`.

Branch naming: `work`/`begin` compute this delivery's one branch name once,
feature/<id>-<slug>, or bugfix/<id>-<slug> for a Bug, printed as
`delivery:branch_name`. `advance --stage implementation --outcome success`
refuses to record success from any other branch, or while the repository
is dirty, without --force.

Committing: `auto_commit` defaults to `no`; the agent implements but
never runs `git commit` on the engineer's behalf unless `--commit` is
passed to `work`/`begin` (once; it then stays `yes` for this delivery).
Printed as `delivery:auto_commit`.

PR linking: `advance --stage pr-creation --outcome success` needs
--evidence-file <path> holding the PR's own real title/description text,
and refuses without --force unless that text actually references this
delivery's own work item, by id or URL.
EOF
}

digest_string() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  else
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  fi
}

# read_field <file> <key>: first "<key>: value" line, exact prefix match
# (so "stage:implementation:status" never matches a read for "stage:implementation").
read_field() {
  local file="$1" key="$2" line
  [ -f "$file" ] || return 1
  line="$(grep "^${key}: " "$file" 2>/dev/null | head -n1)"
  [ -n "$line" ] || return 1
  printf '%s' "$line" | sed "s/^${key}: //"
}

# criterion_numbers <file>: every distinct N from a "criterion:N:..." key,
# ascending. Criteria are stored as criterion:<n>:text / criterion:<n>:status
# (two keys per criterion), never one flat "criterion:<n>: value" line.
criterion_numbers() {
  local file="$1"
  [ -f "$file" ] || return 0
  grep -oE '^criterion:[0-9]+:' "$file" 2>/dev/null \
    | sed -E 's/^criterion:([0-9]+):$/\1/' \
    | sort -un
}

# write_field <file> <key> <value>: replace the single "<key>: ..." line, or
# append it if absent. Never two lines for the same key.
write_field() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp)"
  if [ -f "$file" ]; then
    grep -v "^${key}: " "$file" > "$tmp" || true
  fi
  printf '%s: %s\n' "$key" "$value" >> "$tmp"
  mv "$tmp" "$file"
}

delivery_store_home() {
  printf '%s/.kiro/.um-agentic-engineering/pbi-deliveries' "${AGENTIC_TOOLKIT_HOME:-$HOME}"
}

delivery_dir_for() { printf '%s/%s' "$(delivery_store_home)" "$1"; }

delivery_key_for() {
  local org="$1" id="$2" repo_root="$3" consumer_repo_root="${4:-}"
  if [ -n "$consumer_repo_root" ]; then
    digest_string "pbi-delivery:org=${org}|id=${id}|repo_root=${repo_root}|consumer_repo_root=${consumer_repo_root}"
  else
    digest_string "pbi-delivery:org=${org}|id=${id}|repo_root=${repo_root}"
  fi
}

# parse_work_item_ref / resolve_org_and_id / resolve_repo_root_local: local,
# offline copies of solution-plan.sh's own helpers of the same name, kept in
# sync by convention rather than sourced, so this script never needs to
# shell out to anything just to compute its own storage key. This is not
# "duplicate ADO retrieval or indexing": no network or indexer call is
# made by any of the three.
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

resolve_repo_root_local() {
  local dir="${1:-$PWD}"
  ( cd "$dir" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null )
}

SOLUTION_PLAN_SCRIPT=""
SCRIPT_RESOLVE_REASON=""
resolve_solution_plan_script() {
  local explicit="$1" here
  if [ -n "$explicit" ]; then
    [ -f "$explicit" ] && { SOLUTION_PLAN_SCRIPT="$explicit"; return 0; }
    SCRIPT_RESOLVE_REASON="solution-plan-script-not-found"
    return 1
  fi
  if [ -n "${AGENTIC_PBI_DELIVERY_SOLUTION_PLAN_SCRIPT:-}" ] && [ -f "${AGENTIC_PBI_DELIVERY_SOLUTION_PLAN_SCRIPT:-}" ]; then
    SOLUTION_PLAN_SCRIPT="$AGENTIC_PBI_DELIVERY_SOLUTION_PLAN_SCRIPT"
    return 0
  fi
  here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
  local candidate="$here/../solution-planning/solution-plan.sh"
  if [ -f "$candidate" ]; then
    SOLUTION_PLAN_SCRIPT="$(cd "$(dirname "$candidate")" && pwd)/$(basename "$candidate")"
    return 0
  fi
  SCRIPT_RESOLVE_REASON="solution-plan-script-not-found"
  return 1
}

git_head_sha() { ( cd "$1" 2>/dev/null && git rev-parse HEAD 2>/dev/null ); }
git_current_branch() { ( cd "$1" 2>/dev/null && git rev-parse --abbrev-ref HEAD 2>/dev/null ); }
git_is_dirty() {
  local n
  n="$( (cd "$1" 2>/dev/null && git status --porcelain 2>/dev/null) | wc -l | tr -d ' ')"
  [ "${n:-0}" != "0" ] && printf 'true' || printf 'false'
}
# git_contains_commit <repo> <sha>: true if <sha> is still an ancestor of
# the repo's current HEAD (survived a fast-forward, a merge, more commits
# on top, anything short of history rewrite or branch switch).
git_contains_commit() {
  local repo="$1" sha="$2"
  [ -n "$sha" ] || return 1
  ( cd "$repo" 2>/dev/null && git cat-file -e "${sha}^{commit}" 2>/dev/null ) || return 1
  ( cd "$repo" 2>/dev/null && git merge-base --is-ancestor "$sha" HEAD 2>/dev/null )
}

# ---------------------------------------------------------------------------
# Shared argument parsing for begin/status/advance/resume/reset-stage: all
# five take the same leading <id-or-url> --repo [--consumer-repo] [--org]
# core.
# ---------------------------------------------------------------------------
REF="" REPO="" CONSUMER_REPO="" ORG_FLAG="" RUBRIC_FLAG="" MAX_RETRIES=""
SP_SCRIPT_FLAG="" RAW=0 STAGE="" OUTCOME="" REASON_TEXT="" EVIDENCE_FILE=""
PR_URL="" FORCE=0 COMMIT=0
CRITERIA_UPDATES=()

parse_common_args() {
  REF="" REPO="" CONSUMER_REPO="" ORG_FLAG="" RUBRIC_FLAG="" MAX_RETRIES=""
  SP_SCRIPT_FLAG="" RAW=0 STAGE="" OUTCOME="" REASON_TEXT="" EVIDENCE_FILE=""
  PR_URL="" FORCE=0 COMMIT=0
  CRITERIA_UPDATES=()
  if [ "$#" -lt 1 ]; then fail "Missing <id-or-url>. See --help."; fi
  REF="$1"; shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --consumer-repo) CONSUMER_REPO="$2"; shift 2 ;;
      --org) ORG_FLAG="$2"; shift 2 ;;
      --rubric) RUBRIC_FLAG="$2"; shift 2 ;;
      --max-retries) MAX_RETRIES="$2"; shift 2 ;;
      --solution-plan-script) SP_SCRIPT_FLAG="$2"; shift 2 ;;
      --raw) RAW=1; shift ;;
      --stage) STAGE="$2"; shift 2 ;;
      --outcome) OUTCOME="$2"; shift 2 ;;
      --reason) REASON_TEXT="$2"; shift 2 ;;
      --evidence-file) EVIDENCE_FILE="$2"; shift 2 ;;
      --criterion) CRITERIA_UPDATES+=("$2"); shift 2 ;;
      --pr-url) PR_URL="$2"; shift 2 ;;
      --force) FORCE=1; shift ;;
      --commit) COMMIT=1; shift ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  [ -n "$REPO" ] || fail "--repo is required."
}

# resolve_context: common id/org/repo/key/dir resolution shared by every
# subcommand below. Sets REPO_ROOT, CONSUMER_ROOT, KEY, DIR.
REPO_ROOT="" CONSUMER_ROOT="" KEY="" DIR=""
resolve_context() {
  resolve_org_and_id "$REF" "$ORG_FLAG" || fail "Could not resolve work item reference/org ($RESOLVE_REASON)."
  REPO_ROOT="$(resolve_repo_root_local "$REPO")" || fail "Not inside a git repository (or --repo does not point into one): $REPO"
  CONSUMER_ROOT=""
  if [ -n "$CONSUMER_REPO" ]; then
    CONSUMER_ROOT="$(resolve_repo_root_local "$CONSUMER_REPO")" || fail "Not inside a git repository (or --consumer-repo does not point into one): $CONSUMER_REPO"
  fi
  KEY="$(delivery_key_for "$RESOLVED_ORG" "$RESOLVED_ID" "$REPO_ROOT" "$CONSUMER_ROOT")"
  DIR="$(delivery_dir_for "$KEY")"
}

stage_attempts() { read_field "$DIR/delivery.txt" "stage:${1}:attempts" 2>/dev/null || printf '0'; }
stage_status() { read_field "$DIR/delivery.txt" "stage:${1}:status" 2>/dev/null || printf 'pending'; }

# set_stage <stage> <status>: also clears any previously recorded reason,
# so a stage that moves on (e.g. pending -> complete) never keeps showing
# the reason text from an earlier, different status. A caller that has a
# reason for the new status writes it with write_field immediately after.
set_stage() {
  local stage="$1" status="$2"
  write_field "$DIR/delivery.txt" "stage:${stage}:status" "$status"
  write_field "$DIR/delivery.txt" "stage:${stage}:updated_at" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  write_field "$DIR/delivery.txt" "stage:${stage}:reason" ""
}

# next_stage_after: the first stage, in STAGES order, not yet `complete`.
# "complete" is the only status that lets the machine move on; `pending`,
# `in-progress`, `stale`, `blocked`, and `unavailable` all stop here.
next_stage() {
  local s st
  for s in "${STAGES[@]}"; do
    st="$(stage_status "$s")"
    if [ "$st" != "complete" ]; then
      printf '%s' "$s"
      return 0
    fi
  done
  printf 'none'
}

print_stage_table() {
  local s
  for s in "${STAGES[@]}"; do
    printf 'stage:%s:status=%s\n' "$s" "$(stage_status "$s")"
    local attempts reason
    attempts="$(stage_attempts "$s")"
    [ "$attempts" != "0" ] && printf 'stage:%s:attempts=%s\n' "$s" "$attempts"
    reason="$(read_field "$DIR/delivery.txt" "stage:${s}:reason" 2>/dev/null || true)"
    [ -n "$reason" ] && printf 'stage:%s:reason=%s\n' "$s" "$reason"
  done
}

print_branch_name() {
  local bn
  bn="$(read_field "$DIR/delivery.txt" branch_name 2>/dev/null || true)"
  [ -n "$bn" ] && printf 'delivery:branch_name=%s\n' "$bn"
}

print_auto_commit() {
  printf 'delivery:auto_commit=%s\n' "$(read_field "$DIR/delivery.txt" auto_commit 2>/dev/null || printf 'no')"
}

print_criteria() {
  local n status
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    status="$(read_field "$DIR/delivery.txt" "criterion:${n}:status" 2>/dev/null || printf 'pending')"
    printf 'criterion:%s:status=%s\n' "$n" "$status"
  done < <(criterion_numbers "$DIR/delivery.txt")
}

overall_readiness() {
  local s st
  for s in "${STAGES[@]}"; do
    st="$(stage_status "$s")"
    case "$st" in
      blocked) printf 'blocked'; return 0 ;;
      stale) printf 'stale'; return 0 ;;
      unavailable) printf 'unavailable'; return 0 ;;
    esac
  done
  if [ "$(stage_status pr-creation)" = "complete" ]; then
    printf 'delivered'; return 0
  fi
  if [ "$(stage_status acceptance-verification)" = "complete" ]; then
    printf 'ready-for-pr'; return 0
  fi
  printf 'in-progress'
}

# slugify <text>: lowercase; a small, explicit table of common phrase
# abbreviations applied first (so "end-to-end" becomes "e2e", not a word
# this later gets mangled by truncation); every run of non [a-z0-9]
# characters then collapsed to a single '-'; a small set of filler words
# ("a", "an", "the") dropped as whole tokens only, never as part of
# another word; trimmed; capped at 60 chars. A cut past the cap always
# lands on a whole word (the last '-' at or before character 60), never
# mid-word; a hard character cut would otherwise mangle whatever word
# straddled position 60 (e.g. truncate "...pbi-to-pr..." into the
# meaningless "...pbi-to-p"). The result is a short, readable,
# git-ref-safe stand-in for the work item's own title, not a character
# count with no regard for what it's cutting.
slugify() {
  local s cut
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  s="$(printf '%s' "$s" | sed -E 's/end[ -]to[ -]end/e2e/g')"
  s="$(printf '%s' "$s" | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
  s="$(printf '%s' "$s" | sed -E 's/(^|-)(a|an|the)(-|$)/\1/g; s/(^|-)(a|an|the)(-|$)/\1/g; s/^-+//; s/-+$//')"
  if [ "${#s}" -gt 60 ]; then
    cut="${s:0:60}"
    case "$cut" in
      *-*) s="${cut%-*}" ;;
      *) s="$cut" ;;
    esac
  fi
  s="$(printf '%s' "$s" | sed -E 's/-+$//')"
  [ -n "$s" ] && printf '%s' "$s" || printf 'item'
}

# branch_name_for <work_item_type> <id> <title>: this skill's one branch
# naming convention: feature/<id>-<slug> for everything except a Bug,
# which gets bugfix/<id>-<slug>, so the branch name alone already says
# what kind of change it carries. Called once per delivery, from the
# title/type as first captured (see derive_intake_context_planning); never
# recomputed later just because the upstream title changed; that is
# ordinary requirement drift, handled separately against planning.
branch_name_for() {
  local wtype="$1" id="$2" title="$3" prefix="feature"
  case "$(printf '%s' "$wtype" | tr '[:upper:]' '[:lower:]')" in
    *bug*) prefix="bugfix" ;;
  esac
  printf '%s/%s-%s' "$prefix" "$id" "$(slugify "$title")"
}

# ---------------------------------------------------------------------------
# derive_intake_context_planning: the one place this script ever shells out
# to solution-plan.sh. Runs `show`, which itself already re-validates
# intake+context (a found plan record means work-intake and
# repository-context already ran successfully to produce it) and re-checks
# planning for drift (`plan:executable`). Never calls work-intake.sh or
# repo-context.sh directly.
# ---------------------------------------------------------------------------
derive_intake_context_planning() {
  resolve_solution_plan_script "$SP_SCRIPT_FLAG" || {
    set_stage intake unavailable
    write_field "$DIR/delivery.txt" "stage:intake:reason" "$SCRIPT_RESOLVE_REASON"
    set_stage context unavailable
    set_stage planning unavailable
    return 1
  }
  local sp_args=("$REF" --repo "$REPO_ROOT")
  [ -n "$CONSUMER_REPO" ] && sp_args+=(--consumer-repo "$CONSUMER_REPO")
  [ -n "$ORG_FLAG" ] && sp_args+=(--org "$ORG_FLAG")
  [ -n "$RUBRIC_FLAG" ] && sp_args+=(--rubric "$RUBRIC_FLAG")
  local show_out
  show_out="$(bash "$SOLUTION_PLAN_SCRIPT" show "${sp_args[@]}" 2>/dev/null)"
  local plan_status
  plan_status="$(printf '%s\n' "$show_out" | sed -n 's/^plan:status=//p' | head -n1)"
  case "$plan_status" in
    found) : ;;
    not_found)
      set_stage intake pending
      set_stage context pending
      set_stage planning pending
      write_field "$DIR/delivery.txt" "stage:planning:reason" "no-plan-recorded-yet"
      return 0
      ;;
    *)
      local reason
      reason="$(printf '%s\n' "$show_out" | sed -n 's/^plan:reason=//p' | head -n1)"
      set_stage intake blocked
      write_field "$DIR/delivery.txt" "stage:intake:reason" "${reason:-plan-unavailable}"
      set_stage context blocked
      set_stage planning blocked
      return 0
      ;;
  esac

  # A found record means work-intake + repository-context already
  # succeeded for it at least once.
  set_stage intake complete
  set_stage context complete
  write_field "$DIR/delivery.txt" work_item_id "$(printf '%s\n' "$show_out" | sed -n 's/^plan:work_item_id=//p' | head -n1)"
  write_field "$DIR/delivery.txt" work_item_title "$(printf '%s\n' "$show_out" | sed -n 's/^plan:work_item_title=//p' | head -n1)"
  write_field "$DIR/delivery.txt" work_item_url "$(printf '%s\n' "$show_out" | sed -n 's/^plan:work_item_url=//p' | head -n1)"
  write_field "$DIR/delivery.txt" work_item_type "$(printf '%s\n' "$show_out" | sed -n 's/^plan:work_item_type=//p' | head -n1)"

  # branch_name: this delivery's one branch, computed once from the type/
  # title as first captured above. Never overwritten by a later call,
  # even if the upstream title changes (see the drift handling below).
  if [ -z "$(read_field "$DIR/delivery.txt" branch_name 2>/dev/null || true)" ]; then
    write_field "$DIR/delivery.txt" branch_name "$(branch_name_for \
      "$(read_field "$DIR/delivery.txt" work_item_type 2>/dev/null || true)" \
      "$(read_field "$DIR/delivery.txt" work_item_id 2>/dev/null || true)" \
      "$(read_field "$DIR/delivery.txt" work_item_title 2>/dev/null || true)")"
  fi

  local approval executable changed_requirement changed_item_state implementation_started
  approval="$(printf '%s\n' "$show_out" | sed -n 's/^plan:approval_status=//p' | head -n1)"
  executable="$(printf '%s\n' "$show_out" | sed -n 's/^plan:executable=//p' | head -n1)"
  changed_requirement="$(printf '%s\n' "$show_out" | sed -n 's/^plan:changed_requirement_text=//p' | head -n1)"
  changed_item_state="$(printf '%s\n' "$show_out" | sed -n 's/^plan:changed_item_state=//p' | head -n1)"
  case "$approval" in
    approved)
      # Before implementation starts, require the plan fully executable
      # (solution-plan.sh's combined signal, repo head included; any
      # repo change before work has begun is unexpected drift). Once
      # implementation is under way, a moved repo head is this delivery's
      # own expected commits, not drift; only a changed requirement
      # text or item state still means the approved plan no longer
      # matches reality.
      implementation_started="$(stage_status implementation)"
      if [ "$implementation_started" != "pending" ]; then
        if [ "$changed_requirement" = "yes" ] || [ "$changed_item_state" = "yes" ]; then
          set_stage planning stale
          write_field "$DIR/delivery.txt" "stage:planning:reason" "approved-plan-has-drifted-rerecord-and-reapprove"
        else
          set_stage planning complete
        fi
      elif [ "$executable" = "yes" ]; then
        set_stage planning complete
      else
        set_stage planning stale
        write_field "$DIR/delivery.txt" "stage:planning:reason" "approved-plan-has-drifted-rerecord-and-reapprove"
      fi
      ;;
    rejected)
      set_stage planning blocked
      write_field "$DIR/delivery.txt" "stage:planning:reason" "plan-rejected"
      ;;
    *)
      set_stage planning in-progress
      write_field "$DIR/delivery.txt" "stage:planning:reason" "awaiting-engineer-approval"
      ;;
  esac

  # Acceptance-criteria text, captured once (never overwritten: an
  # in-flight acceptance-verification stage must not have its criteria
  # silently renumbered or re-worded out from under recorded evidence).
  if [ -z "$(criterion_numbers "$DIR/delivery.txt")" ]; then
    local gather_args=("$REF" --repo "$REPO_ROOT")
    [ -n "$ORG_FLAG" ] && gather_args+=(--org "$ORG_FLAG")
    [ -n "$RUBRIC_FLAG" ] && gather_args+=(--rubric "$RUBRIC_FLAG")
    local gather_out ac_block n
    gather_out="$(bash "$SOLUTION_PLAN_SCRIPT" gather "${gather_args[@]}" 2>/dev/null)"
    ac_block="$(printf '%s\n' "$gather_out" | awk '
      /^>>>FIELD-TEXT>>> name=Acceptance Criteria / { capture=1; next }
      /^<<<FIELD-TEXT<<</ { capture=0 }
      capture { print }
    ')"
    n=0
    while IFS= read -r line; do
      [ -n "$(printf '%s' "$line" | tr -d '[:space:]')" ] || continue
      n=$((n + 1))
      write_field "$DIR/delivery.txt" "criterion:${n}:text" "$line"
      write_field "$DIR/delivery.txt" "criterion:${n}:status" "pending"
    done <<< "$ac_block"
  fi
  return 0
}

ensure_record_exists() {
  mkdir -p "$DIR"
  if [ ! -f "$DIR/delivery.txt" ]; then
    : > "$DIR/delivery.txt"
    write_field "$DIR/delivery.txt" id "$KEY"
    write_field "$DIR/delivery.txt" work_item_ref "$REF"
    write_field "$DIR/delivery.txt" org "$RESOLVED_ORG"
    write_field "$DIR/delivery.txt" work_item_id "$RESOLVED_ID"
    write_field "$DIR/delivery.txt" repo_root "$REPO_ROOT"
    [ -n "$CONSUMER_ROOT" ] && write_field "$DIR/delivery.txt" consumer_repo_root "$CONSUMER_ROOT"
    write_field "$DIR/delivery.txt" created_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    write_field "$DIR/delivery.txt" max_retries "${MAX_RETRIES:-$DEFAULT_MAX_RETRIES}"
    write_field "$DIR/delivery.txt" auto_commit "no"
    local s
    for s in "${STAGES[@]}"; do set_stage "$s" pending; done
  fi
  [ -n "$MAX_RETRIES" ] && write_field "$DIR/delivery.txt" max_retries "$MAX_RETRIES"
  # auto_commit only ever ratchets no -> yes, on an explicit --commit; it
  # never reverts to no just because a later call omits the flag, so the
  # engineer's one-time opt-in is remembered for the rest of this delivery.
  [ "$COMMIT" -eq 1 ] && write_field "$DIR/delivery.txt" auto_commit "yes"
  write_field "$DIR/delivery.txt" updated_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

cmd_begin() {
  parse_common_args "$@"
  resolve_context
  ensure_record_exists
  derive_intake_context_planning
  printf 'delivery:id=%s\n' "$KEY"
  printf 'delivery:readiness=%s\n' "$(overall_readiness)"
  printf 'delivery:next_stage=%s\n' "$(next_stage)"
  print_branch_name
  print_auto_commit
  print_stage_table
  print_criteria
}

cmd_status() {
  parse_common_args "$@"
  resolve_context
  if [ ! -f "$DIR/delivery.txt" ]; then
    printf 'delivery:status=not_found\n'
    printf 'delivery:id=%s\n' "$KEY"
    return 1
  fi
  if [ "$RAW" -eq 1 ]; then
    cat "$DIR/delivery.txt"
    return 0
  fi
  printf 'delivery:status=found\n'
  printf 'delivery:id=%s\n' "$KEY"
  printf 'delivery:work_item_id=%s\n' "$(read_field "$DIR/delivery.txt" work_item_id 2>/dev/null || true)"
  printf 'delivery:readiness=%s\n' "$(overall_readiness)"
  printf 'delivery:next_stage=%s\n' "$(next_stage)"
  print_branch_name
  print_auto_commit
  local pr_url
  pr_url="$(read_field "$DIR/delivery.txt" pr_url 2>/dev/null || true)"
  [ -n "$pr_url" ] && printf 'delivery:pr_url=%s\n' "$pr_url"
  print_stage_table
  print_criteria
}

cmd_advance() {
  parse_common_args "$@"
  [ -n "$STAGE" ] || fail "--stage is required."
  is_known_stage "$STAGE" || fail "Unknown stage: $STAGE (expected one of: ${STAGES[*]})"
  case "$OUTCOME" in
    success|failure|unavailable) : ;;
    *) fail "--outcome must be one of: success, failure, unavailable" ;;
  esac
  resolve_context
  [ -f "$DIR/delivery.txt" ] || fail "No delivery record for $KEY yet. Run 'begin' first."

  local cur_status max_retries attempts
  cur_status="$(stage_status "$STAGE")"
  if [ "$cur_status" = "blocked" ]; then
    fail "Stage '$STAGE' is blocked (retry bound exceeded). Run reset-stage first, if that's a deliberate decision."
  fi

  if [ "$OUTCOME" = "failure" ]; then
    max_retries="$(read_field "$DIR/delivery.txt" max_retries 2>/dev/null || printf '%s' "$DEFAULT_MAX_RETRIES")"
    attempts="$(stage_attempts "$STAGE")"
    attempts=$((attempts + 1))
    write_field "$DIR/delivery.txt" "stage:${STAGE}:attempts" "$attempts"
    if [ "$attempts" -ge "$max_retries" ]; then
      set_stage "$STAGE" blocked
      write_field "$DIR/delivery.txt" "stage:${STAGE}:reason" "${REASON_TEXT:-retry-bound-exceeded}"
      printf 'delivery:id=%s\n' "$KEY"
      printf 'delivery:readiness=%s\n' "$(overall_readiness)"
      printf 'delivery:next_stage=%s\n' "$(next_stage)"
      printf 'stage:%s:status=blocked\n' "$STAGE"
      printf 'stage:%s:attempts=%s\n' "$STAGE" "$attempts"
      return 1
    fi
    set_stage "$STAGE" pending
    write_field "$DIR/delivery.txt" "stage:${STAGE}:reason" "${REASON_TEXT:-attempt-failed}"
    printf 'delivery:id=%s\n' "$KEY"
    printf 'delivery:readiness=%s\n' "$(overall_readiness)"
    printf 'delivery:next_stage=%s\n' "$(next_stage)"
    printf 'stage:%s:status=pending\n' "$STAGE"
    printf 'stage:%s:attempts=%s\n' "$STAGE" "$attempts"
    return 0
  fi

  if [ "$OUTCOME" = "unavailable" ]; then
    set_stage "$STAGE" unavailable
    write_field "$DIR/delivery.txt" "stage:${STAGE}:reason" "${REASON_TEXT:-capability-not-installed}"
    printf 'delivery:id=%s\n' "$KEY"
    printf 'delivery:readiness=%s\n' "$(overall_readiness)"
    printf 'delivery:next_stage=%s\n' "$(next_stage)"
    printf 'stage:%s:status=unavailable\n' "$STAGE"
    return 0
  fi

  # OUTCOME = success, stage-specific recording:
  case "$STAGE" in
    implementation)
      if [ "$(stage_status planning)" != "complete" ] && [ "$FORCE" -ne 1 ]; then
        fail "planning is not complete (engineer-approved) yet; code changes must not begin before approval. Pass --force only to deliberately override."
      fi
      local sha dirty branch expected_branch
      sha="$(git_head_sha "$REPO_ROOT")"
      [ -n "$sha" ] || fail "Could not read HEAD at --repo $REPO_ROOT."
      dirty="$(git_is_dirty "$REPO_ROOT")"
      if [ "$dirty" = "true" ] && [ "$FORCE" -ne 1 ]; then
        fail "The repository has uncommitted changes; implementation success is only recorded against a real commit, never dirty state that could be lost or changed later without detection. Commit the change first (see delivery:auto_commit; it is 'no' by default, so this flow never commits on the engineer's behalf unless --commit was explicitly passed), then retry, or pass --force to deliberately record success anyway."
      fi
      branch="$(git_current_branch "$REPO_ROOT")"
      expected_branch="$(read_field "$DIR/delivery.txt" branch_name 2>/dev/null || true)"
      if [ -n "$expected_branch" ] && [ "$branch" != "$expected_branch" ] && [ "$FORCE" -ne 1 ]; then
        fail "Current branch '$branch' is not this delivery's own branch '$expected_branch' (see delivery:branch_name); create/check it out before implementing, or pass --force to deliberately record success from a different branch."
      fi
      write_field "$DIR/delivery.txt" "stage:implementation:git_sha" "$sha"
      write_field "$DIR/delivery.txt" "stage:implementation:git_branch" "$branch"
      write_field "$DIR/delivery.txt" "stage:implementation:git_dirty" "$dirty"
      [ -n "$EVIDENCE_FILE" ] && [ -f "$EVIDENCE_FILE" ] && write_field "$DIR/delivery.txt" "stage:implementation:evidence" "$(tr '\n' ' ' < "$EVIDENCE_FILE")"
      set_stage implementation complete
      ;;
    acceptance-verification)
      [ "${#CRITERIA_UPDATES[@]}" -gt 0 ] || fail "acceptance-verification needs at least one --criterion \"<n>=<verified|failed|unavailable>\"."
      local u n st
      for u in "${CRITERIA_UPDATES[@]}"; do
        n="${u%%=*}"; st="${u#*=}"
        case "$st" in verified|failed|unavailable) : ;; *) fail "Bad --criterion status for #$n: $st (expected verified, failed, or unavailable)" ;; esac
        read_field "$DIR/delivery.txt" "criterion:${n}:text" >/dev/null 2>&1 || fail "No criterion #$n on this delivery record."
        write_field "$DIR/delivery.txt" "criterion:${n}:status" "$st"
      done
      [ -n "$EVIDENCE_FILE" ] && [ -f "$EVIDENCE_FILE" ] && write_field "$DIR/delivery.txt" "stage:acceptance-verification:evidence" "$(tr '\n' ' ' < "$EVIDENCE_FILE")"
      local rows all_verified any_failed
      rows="$(criterion_numbers "$DIR/delivery.txt")"
      all_verified=1; any_failed=0
      for n in $rows; do
        st="$(read_field "$DIR/delivery.txt" "criterion:${n}:status" 2>/dev/null || printf 'pending')"
        [ "$st" = "verified" ] || all_verified=0
        [ "$st" = "failed" ] && any_failed=1
      done
      if [ "$any_failed" -eq 1 ]; then
        set_stage acceptance-verification pending
        write_field "$DIR/delivery.txt" "stage:acceptance-verification:reason" "one-or-more-criteria-failed"
      elif [ "$all_verified" -eq 1 ]; then
        set_stage acceptance-verification complete
      else
        set_stage acceptance-verification in-progress
      fi
      ;;
    pr-creation)
      [ -n "$PR_URL" ] || fail "pr-creation success needs --pr-url <url>."
      local existing
      existing="$(read_field "$DIR/delivery.txt" pr_url 2>/dev/null || true)"
      if [ -n "$existing" ] && [ "$existing" != "$PR_URL" ] && [ "$FORCE" -ne 1 ]; then
        fail "pr-creation already recorded for this delivery ($existing). Pass --force only if a second PR is genuinely intended."
      fi
      if [ "$(stage_status acceptance-verification)" != "complete" ] && [ "$FORCE" -ne 1 ]; then
        fail "acceptance-verification is not complete yet; pr-creation would be an unqualified success report. Pass --force only to deliberately override."
      fi
      if [ "$FORCE" -ne 1 ]; then
        [ -n "$EVIDENCE_FILE" ] && [ -f "$EVIDENCE_FILE" ] || fail "pr-creation success needs --evidence-file <path> holding the PR's own real title/description text, so this can verify it actually links the originating work item. Pass --force only to deliberately skip this check."
      fi
      if [ -n "$EVIDENCE_FILE" ] && [ -f "$EVIDENCE_FILE" ]; then
        local body wid wurl linked
        body="$(cat "$EVIDENCE_FILE")"
        wid="$(read_field "$DIR/delivery.txt" work_item_id 2>/dev/null || true)"
        wurl="$(read_field "$DIR/delivery.txt" work_item_url 2>/dev/null || true)"
        linked=0
        [ -n "$wurl" ] && printf '%s' "$body" | grep -qF "$wurl" && linked=1
        if [ "$linked" -eq 0 ] && [ -n "$wid" ] && printf '%s' "$body" | grep -qE "(^|[^0-9])${wid}([^0-9]|\$)"; then
          linked=1
        fi
        if [ "$linked" -ne 1 ] && [ "$FORCE" -ne 1 ]; then
          fail "The PR body in --evidence-file does not reference this delivery's own work item (id $wid${wurl:+, url $wurl}); link the originating work item in the PR before recording pr-creation success, or pass --force to deliberately override."
        fi
        write_field "$DIR/delivery.txt" "stage:pr-creation:evidence" "$(tr '\n' ' ' < "$EVIDENCE_FILE")"
      fi
      write_field "$DIR/delivery.txt" pr_url "$PR_URL"
      set_stage pr-creation complete
      ;;
    *)
      set_stage "$STAGE" complete
      ;;
  esac
  printf 'delivery:id=%s\n' "$KEY"
  printf 'delivery:readiness=%s\n' "$(overall_readiness)"
  printf 'delivery:next_stage=%s\n' "$(next_stage)"
  printf 'stage:%s:status=%s\n' "$STAGE" "$(stage_status "$STAGE")"
}

cmd_resume() {
  parse_common_args "$@"
  resolve_context
  [ -f "$DIR/delivery.txt" ] || fail "No delivery record for $KEY yet. Run 'begin' first."
  derive_intake_context_planning

  # Re-check implementation against the real repo, cascading invalidation
  # forward: a stage downstream of a now-stale one can never still be
  # `complete`, since whatever it verified or shipped may no longer exist.
  if [ "$(stage_status implementation)" = "complete" ]; then
    local recorded_sha
    recorded_sha="$(read_field "$DIR/delivery.txt" "stage:implementation:git_sha" 2>/dev/null || true)"
    if ! git_contains_commit "$REPO_ROOT" "$recorded_sha"; then
      set_stage implementation stale
      write_field "$DIR/delivery.txt" "stage:implementation:reason" "recorded-commit-no-longer-in-history"
      for s in acceptance-verification pr-creation; do
        [ "$(stage_status "$s")" = "complete" ] && {
          set_stage "$s" stale
          write_field "$DIR/delivery.txt" "stage:${s}:reason" "implementation-is-stale"
        }
      done
    fi
  fi

  printf 'delivery:id=%s\n' "$KEY"
  printf 'delivery:readiness=%s\n' "$(overall_readiness)"
  printf 'delivery:next_stage=%s\n' "$(next_stage)"
  print_branch_name
  print_auto_commit
  print_stage_table
  print_criteria
}

# cmd_work: the one engineer-facing entry point, "work on PBI <id>".
# Auto-detects begin vs. resume (creates the record if this is the first
# time, re-checks real Git state against it if not) so the agent never
# has to track or choose between the two itself. Still machine-readable
# key:value output, same as every other command here: turning this into a
# plain-English update for the engineer is the agent's job (SKILL.md),
# exactly as work-status.sh's own --raw output is.
cmd_work() {
  parse_common_args "$@"
  resolve_context
  ensure_record_exists
  derive_intake_context_planning

  if [ "$(stage_status implementation)" = "complete" ]; then
    local recorded_sha
    recorded_sha="$(read_field "$DIR/delivery.txt" "stage:implementation:git_sha" 2>/dev/null || true)"
    if ! git_contains_commit "$REPO_ROOT" "$recorded_sha"; then
      set_stage implementation stale
      write_field "$DIR/delivery.txt" "stage:implementation:reason" "recorded-commit-no-longer-in-history"
      for s in acceptance-verification pr-creation; do
        [ "$(stage_status "$s")" = "complete" ] && {
          set_stage "$s" stale
          write_field "$DIR/delivery.txt" "stage:${s}:reason" "implementation-is-stale"
        }
      done
    fi
  fi

  printf 'delivery:id=%s\n' "$KEY"
  printf 'delivery:readiness=%s\n' "$(overall_readiness)"
  printf 'delivery:next_stage=%s\n' "$(next_stage)"
  print_branch_name
  print_auto_commit
  print_stage_table
  print_criteria
}

cmd_reset_stage() {
  parse_common_args "$@"
  [ -n "$STAGE" ] || fail "--stage is required."
  is_known_stage "$STAGE" || fail "Unknown stage: $STAGE (expected one of: ${STAGES[*]})"
  resolve_context
  [ -f "$DIR/delivery.txt" ] || fail "No delivery record for $KEY yet."
  write_field "$DIR/delivery.txt" "stage:${STAGE}:attempts" "0"
  set_stage "$STAGE" pending
  printf 'delivery:id=%s\n' "$KEY"
  printf 'stage:%s:status=pending\n' "$STAGE"
}

cmd_list() {
  local repo_filter=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo) repo_filter="$2"; shift 2 ;;
      *) fail "Unknown argument: $1" ;;
    esac
  done
  local root="$(delivery_store_home)" repo_root=""
  [ -n "$repo_filter" ] && repo_root="$(resolve_repo_root_local "$repo_filter")"
  [ -d "$root" ] || { printf 'delivery:count=0\n'; return 0; }
  local d found=0
  for d in "$root"/*/; do
    [ -d "$d" ] || continue
    [ -f "${d}delivery.txt" ] || continue
    if [ -n "$repo_root" ]; then
      local this_repo
      this_repo="$(read_field "${d}delivery.txt" repo_root 2>/dev/null || true)"
      [ "$this_repo" = "$repo_root" ] || continue
    fi
    found=$((found + 1))
    printf 'delivery:id=%s work_item_id=%s readiness=%s next_stage=%s\n' \
      "$(basename "$d")" \
      "$(read_field "${d}delivery.txt" work_item_id 2>/dev/null || true)" \
      "$(DIR="$d" overall_readiness)" \
      "$(DIR="$d" next_stage)"
  done
  printf 'delivery:count=%s\n' "$found"
}

ACTION="${1:-}"
[ "$#" -gt 0 ] && shift
case "$ACTION" in
  --help|-h|help|"") show_help ;;
  work) cmd_work "$@" ;;
  begin) cmd_begin "$@" ;;
  status) cmd_status "$@" ;;
  advance) cmd_advance "$@" ;;
  resume) cmd_resume "$@" ;;
  reset-stage) cmd_reset_stage "$@" ;;
  list) cmd_list "$@" ;;
  *) fail "Unknown command: $ACTION (see --help)" ;;
esac
