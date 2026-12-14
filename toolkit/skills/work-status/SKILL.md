---
name: work-status
description: Use when asked where an Azure DevOps work item (PBI, Bug, Task) is in the delivery flow, e.g. "where is PBI 308928", "has this been deployed to Test", "is 12345 in Stage yet", "what's in the latest release". Follows the work item to its linked pull request, then reports Sandbox, Dev, Test, Stage and Prod status by checking the <repo>-build and <repo>-release pipeline runs for the PR's merge commit. Read-only.
metadata:
  author: um-agentic-engineering
  version: 1.0.0
---

# Work Status

Answer "where is this work item?" with facts from Azure DevOps. Read-only:
it never writes to ADO. Engineers can also run the same lookup from a
terminal with `agentic-eng whereis <id>`.

## Steps

1. Get the work item id or URL from the engineer.
2. Run (use `bash <path>`, not the path directly), from this skill's
   installed directory (typically `~/.kiro/skills/work-status/`):
   ```
   bash <that-dir>/work-status.sh status "<id-or-work-item-url>" --raw [--org "<url>"] [--project "<name>"]
   ```
   `--raw` gives `key:value` lines to summarize. Org and project default
   to `az devops configure -l`. It takes 30 to 90 seconds because it
   makes many `az` calls, so tell the engineer it's working.
3. If `item:status=unavailable`, report `item:reason` plainly and give the
   fix: `az login`, `az extension add --name azure-devops`, or the
   organization/project. Don't guess further.
4. Otherwise summarize per linked PR (`pr:` line, then `env:` lines):
   - Lead with the answer to what was asked (for example "Not in Test yet").
   - Name the evidence: PR id and status, merge commit, run ids and
     dates. For `not-deployed`, say which release run is the latest in
     that environment and that it does not contain the merge commit, and
     that the next `release/*` branch cut from `develop` will.
   - For `deployed`, give the date of the latest run and, if different,
     the run it first shipped in (`first_run`).
   - `in-progress` and `pending` mean the stage is running, or queued or
     waiting on an approval. Say that, and don't call it deployed.
   - `deployed-earlier` means an earlier release had it but the newest
     successful one does not (rollback or an older branch). Say so.

## How it decides

- Pipelines are found by name: `<repo>-build` and `<repo>-release`
  (override with `--build-suffix` / `--release-suffix`).
- Sandbox: the PR's own build. ADO usually drops PR builds after the PR
  completes, so this is often `unknown` for a merged PR. Say so; don't
  treat it as a failure.
- Dev: the earliest successful non-PR build of the PR's target branch
  (normally `develop`) that contains the merge commit.
- Test / Stage / Prod: the `-release` run's stage results. A stage counts
  as deployed when the newest successful run of that stage contains the
  merge commit. "Contains" means the merge commit is an ancestor of (or
  equal to) the run's source commit, checked through ADO's commit-diff
  API. This works with squash merges. It does not detect a change that was
  cherry-picked onto a release branch (different SHA).
- Only the latest `--top` runs (default 30) of each pipeline are
  examined.

## Caveats to state when relevant

- A later PR may revert the change. The skill reports that the commit is
  deployed, not that its behavior is still active. If the PBI has several
  PRs (for example a revert and an undo), report each one.
- A PBI with no linked PR reports `item:linked_prs=none`. Say there's no
  code to trace and ask whether the work is linked some other way.
- Release stage names are matched on `test`, `stage`, `prod` in the stage
  identifier or name (for example `Deploy_test`).
