#!/usr/bin/env bash
# work-status.sh: where is an Azure DevOps work item in the
# Sandbox -> Dev -> Test -> Stage -> Prod flow? Thin wrapper around
# work-status.py (same directory) for the `work-status` Kiro skill and
# `agentic-eng whereis`.
#
# Usage:
#   work-status.sh status <work-item-id-or-url> [--org <url>] [--project <name>]
#                         [--build-suffix -build] [--release-suffix -release]
#                         [--top 30] [--raw]
#   work-status.sh --help
#
# Prints a short report. --raw prints key:value lines instead (for Kiro
# and scripts); with --raw, a missing prerequisite is reported as
# item:status=unavailable and exit 0, like the other skills.
#
# Read-only. Requires python3, the az CLI, and its azure-devops extension,
# signed in (`az login`). Org/project default to `az devops configure -l`.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() { sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

case "${1:-}" in
  -h|--help|help|"") usage; exit 0 ;;
  status) shift ;;
  *) echo "unknown command: $1" >&2; usage >&2; exit 2 ;;
esac

RAW=0
for a in "$@"; do [ "$a" = "--raw" ] && RAW=1; done
if [ "${1:-}" = "" ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then usage; exit 0; fi

# unavailable <reason> <fix>
unavailable() {
  if [ "$RAW" -eq 1 ]; then
    echo "item:status=unavailable"; echo "item:reason=$1"; exit 0
  fi
  echo "Cannot check work item status: $1" >&2
  echo "Fix: $2" >&2
  exit 1
}

command -v python3 >/dev/null 2>&1 || unavailable python3-missing "install python3"
command -v az >/dev/null 2>&1 || unavailable az-cli-missing "install the Azure CLI"
az account show >/dev/null 2>&1 || unavailable azure-cli-not-logged-in "run: az login"
az extension list --query "[?name=='azure-devops'].name" -o tsv 2>/dev/null | grep -q azure-devops \
  || unavailable azure-devops-extension-unavailable "run: az extension add --name azure-devops"

exec python3 "$DIR/work-status.py" "$@"
