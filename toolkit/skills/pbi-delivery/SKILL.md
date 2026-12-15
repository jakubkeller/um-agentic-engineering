---
name: pbi-delivery
description: Use when an engineer says to work on, deliver, or finish one ready Azure DevOps Product Backlog Item/User Story, Bug, or Task, e.g. "work on PBI 12345", "deliver 12345", "take this item through to a PR", "keep going on 298339", "where did delivery of this item leave off". A single trigger carries the item through intake, an approved plan, implementation, acceptance verification, and a PR autonomously, in one sitting, without the engineer driving individual stages themselves. The only things that need them are approving the plan and being told about a genuine blocker. Orchestrates the existing work-intake, repository-context, and solution-planning skills (through solution-planning alone, never by re-calling work-intake or repository-context itself) plus the engineer's own implementation work, and reports each stage's real outcome, including a stage whose downstream capability (acceptance-criteria verification, PR creation) is not installed yet, rather than inventing a result for it. Tracks retries per stage with a bound, and re-checks the repository's actual Git history before trusting any stage already marked complete, so saying "work on it" again after any interruption always picks up safely.
metadata:
  author: um-agentic-engineering
  version: 1.3.0
---

# PBI Delivery

The engineer says "work on PBI `<id>`" (or runs `agentic-eng work <id>`
themselves) and the agent carries that one ready Azure DevOps work item
through six stages, in order, to a pull request, in the same
sitting, without the engineer having to drive or track any of it:
**intake**, **context**, **planning**, **implementation**,
**acceptance-verification**, **pr-creation**. PBI 298339.

**Run the whole procedure below autonomously once triggered.** Do not stop
after one stage to ask the engineer to re-invoke the skill or type a
command themselves. Loop through steps 2-6 yourself in this same
response, calling `work` and `advance` as you go, until `delivery:
next_stage=none` or you hit something that genuinely needs the engineer:
approving the plan (step 3, a real decision, never skip or assume it),
committing the implementation yourself when `delivery:auto_commit=no` (the
default: step 4, wait for the engineer to commit rather than calling
`advance` against a dirty repository), or a stage that comes back
`blocked`/`stale` and needs their input to proceed. Report back once at
the end (or the moment you hit a genuine stop), not after every single
stage.

This skill builds no new intake engine, planning engine, code-execution
engine, test engine, or PR engine. intake/context/planning are never
re-derived by calling `work-intake.sh` or `repo-context.sh` directly: they
come from the existing `solution-planning` skill alone, reused exactly as
it already works (`solution-plan.sh show`/`gather`). Acceptance-criteria
verification and traceable ADO PR creation are, as of this writing, future
capabilities owned by other Features (Quality Engineering, PR Management);
until those are installed as sibling skills, this skill's own
`implementation`/`acceptance-verification`/`pr-creation` stages are things
*the agent itself does or attempts* and then reports through `advance`,
honestly, as `success`, `failure`, or `unavailable`. A stage that is
`unavailable` is never presented as passed.

The only thing this skill ever writes to is its own local delivery record
(`deliver-pbi.sh`'s storage). Code changes, if attempted, happen directly
in the target repository, the same as any other engineering work in this
session; this skill does not sandbox or isolate that step.

## Steps

1. Identify the work item ref (bare id, or a full work item URL, same
   rules as `work-intake`) and the target repository root. A second,
   consumer repository is only ever named for a verified provider/consumer
   dependency, same as `solution-planning`'s own `--consumer-repo`.
2. Find this skill's own installed directory (typically
   `~/.kiro/skills/pbi-delivery/`) and run:
   ```
   bash <that-dir>/deliver-pbi.sh work "<id-or-url>" --repo "<repo-root>" [--consumer-repo "<path>"] [--org "<url>"] [--max-retries <n>] [--commit]
   ```
   Invoke it with `bash <path>`, not the path directly. `work` is the one
   command for this: the first time, it creates the delivery record; every
   later time (a new session, "keep going on this", after an
   interruption), it re-checks the same record against real Git state
   first. There is no separate "resume" step to remember or choose. It
   derives intake/context/planning status from the existing
   `solution-planning` plan record (via a sibling `solution-plan.sh`,
   auto-discovered the same way `solution-planning` finds its own
   siblings) and captures the real Acceptance Criteria text as
   individually tracked criteria, the first time only. Only pass `--commit`
   if the engineer has actually said they want this flow committing code on
   their behalf; by default (no `--commit`, ever) it does not, and step 4
   below depends on this. Read `delivery:next_stage` to see where to pick
   up, and go straight on to whichever step below matches it. Do not stop
   here and wait.
3. If `stage:intake`/`stage:context`/`stage:planning` is not yet
   `complete`, do exactly what `solution-planning`'s own SKILL.md already
   specifies to reach an **approved, executable** plan for this item and
   repository (`gather`, then compose the narrative, then `record`, then
   engineer `approve`), then re-run `work` to pick up the new status. This
   is the one genuine stop: present the plan and wait for the engineer's
   actual approve/reject, never assume or skip it. Never try to reach
   `complete` any other way; this skill has no fallback intake or planning
   logic of its own. Once approved, continue straight on to step 4 in the
   same response. Do not stop a second time just because a command ran. If
   `stage:planning:status=stale`, the previously-approved plan has drifted
   (changed item text, changed item state, or a moved repo HEAD): re-run
   `solution-planning`'s own `record`+`approve` against current reality
   before continuing; never treat a stale plan as still approved.
4. **Implementation**: only once `stage:planning:status=complete`; the
   script itself refuses `--outcome success` otherwise (without `--force`),
   so code changes can never be recorded as begun ahead of engineer
   approval. Before changing any code, create (or check out, if it already
   exists from an earlier attempt) the git branch named by
   `delivery:branch_name` from `work`'s own output. This is this skill's
   one naming convention, computed once from the item's real type and
   title, never invented ad hoc per delivery: `feature/<id>-<slug>` for
   everything except a Bug, which is `bugfix/<id>-<slug>`. Implement the
   approved plan directly on that branch in the target repository, the
   same as any other engineering task in this session; there is no
   separate implementation engine to invoke.

   Check `delivery:auto_commit` from the latest `work`/`begin` output
   before doing anything else here:
   - `no` (the default, and almost always the case): implement the
     change but do **not** run `git commit` yourself. Leave it staged or
     unstaged in the working tree, tell the engineer it is ready for their
     own review and commit, and stop here. Do not call `advance` yet,
     since it refuses `success` for a dirty repository anyway (see below).
     Once the engineer has committed it (on their own time, possibly a
     different session), re-run `work` and continue from here.
   - `yes` (only if the engineer actually passed `--commit` to `work`):
     you may commit the change yourself, with a clear message, the same as
     any other engineering work in this session.

   Either way, once the repository is clean, report it:
   ```
   bash <that-dir>/deliver-pbi.sh advance "<id-or-url>" --repo "<repo-root>" --stage implementation --outcome success
   ```
   On `success`, this captures the repository's real current commit,
   branch, and dirty state as evidence; it does not trust your own claim
   of "done" over the real repository, and refuses to record success at
   all, without `--force`, if the repository is still dirty (uncommitted
   changes) or if its current branch does not match `delivery:branch_name`.
   This way work can never be recorded as done from an unsaved change, or
   land somewhere other than its own delivery's branch. Use `--outcome
   failure --reason "<why>"` for an attempt that did not pan out (counts
   toward `--max-retries`, default 3; the stage becomes `blocked` once
   exhausted, which stops this flow for engineer intervention;
   `reset-stage` only on the engineer's own explicit decision, never
   automatically).
5. **Acceptance verification**: only once implementation is complete. For
   each criterion `status` shows (numbered, with its own text, from the
   item's real Acceptance Criteria field), verify it directly against the
   actual change: run the relevant tests or checks that exist, or state
   plainly that no automated check exists for it yet. Report each:
   ```
   bash <that-dir>/deliver-pbi.sh advance "<id-or-url>" --repo "<repo-root>" --stage acceptance-verification --outcome success --criterion "<n>=verified" [--criterion "<n>=verified"]...
   ```
   A criterion you cannot actually check is reported `unavailable` for
   that criterion's number, never guessed as `verified`. The stage only
   reaches `complete` once every criterion is `verified`; one `failed`
   criterion returns the stage to `pending` so it can be reattempted, and
   this skill never reports an unqualified success past a failed check. If
   there genuinely is no acceptance-verification capability at all yet
   (no test suite, no way to check anything for this item), report the
   whole stage `unavailable` instead of fabricating per-criterion results:
   ```
   bash <that-dir>/deliver-pbi.sh advance "<id-or-url>" --repo "<repo-root>" --stage acceptance-verification --outcome unavailable --reason "<why>"
   ```
6. **PR creation**: only once acceptance-verification is `complete` (the
   script itself refuses otherwise, without `--force`). If this
   installation has no real way to open a PR at all, report the stage
   `unavailable` the same way step 5 does, and stop here. Do not open a
   PR by some other means on this skill's behalf.

   If a PR can genuinely be opened (e.g. `gh pr create` or the ADO
   equivalent is available), write its title and description yourself, the
   same mechanics this repository's own `pr-description` tool uses (spelled
   out here, since that is a separate tool this skill cannot assume is
   available to call):
   - Read the real template for the target branch from this repo, e.g.
     `docs/pull_request_template/branches/develop.md`. Never invent one or
     recall one from memory; templates differ per repo and change over
     time.
   - Fill it from the actual diff. Brevity above all: 1-2 short paragraphs
     on the why (motivation, context, risk addressed), never a bullet list
     enumerating files or edits the diff already shows, never restating
     ticket bookkeeping the Related Tickets link already covers.
   - Final state only: describe what the change does now, never how the
     approach changed during the work.
   - Related Tickets & Documents: this item's real ADO URL (same org,
     project, and `_workitems/edit/<id>` shape this repo's own template
     example uses, with this delivery's own `work_item_id` substituted
     in), as plain visible Markdown text. The template's own example is
     shown inside an HTML comment to illustrate the format only; never
     leave the real line commented out, since a commented line silently
     loses the link when pasted into the real PR.
   - Check only the PR-type boxes that genuinely apply; don't default to
     Bug Fix unless the old behavior was a real defect, not just a new
     ask.
   - Steps to QA: concrete steps a reviewer could follow, or (for
     internal-tooling changes with no human-testable surface) point at the
     automated tests that cover it instead of inventing a walkthrough.
   - Developer Checklist: leave boxes unchecked unless the diff itself
     proves them (e.g. only check Unit Tests if the diff actually adds or
     changes a test file).
   - Never use an em dash, an en dash, or an arrow character anywhere in
     the text. Rewrite with periods, commas, or "to"/"then" instead.

   Save that exact title+description text to a file and open the PR with
   it, then record it:
   ```
   bash <that-dir>/deliver-pbi.sh advance "<id-or-url>" --repo "<repo-root>" --stage pr-creation --outcome success --pr-url "<url>" --evidence-file "<path-to-that-text>"
   ```
   This refuses `success` without `--force` unless that evidence file
   actually references the originating work item (its id or its URL), so a
   PR can never be recorded as linked to the item when the text handed to
   it does not really link it. It also refuses a second, different PR URL
   for the same delivery without `--force`, so a retried or resumed flow
   can never silently open a duplicate PR.
7. After any interruption (a new session, a restart), or simply when the
   engineer says "work on PBI `<id>`" again later, which is always safe,
   go back to step 2 and re-run `work`. It always re-checks the
   repository's actual current Git history against the commit recorded for
   `implementation`, every time, not just the first. If that commit is no
   longer part of the repository's history (reset, rebase, a different
   branch now checked out), `implementation` and everything recorded after
   it (`acceptance-verification`, `pr-creation`) flip to `stale`, and
   `delivery:readiness` reports `stale` rather than a false `delivered`.
   Redo from whatever `delivery:next_stage` now says, never re-use
   evidence for work that no longer exists. If nothing changed, every
   already-`complete` stage is reused exactly as recorded, so this never
   repeats finished work or reopens a PR that already exists for this
   delivery.
8. `bash <that-dir>/deliver-pbi.sh status "<id-or-url>" --repo "<repo-root>" [--raw]`
   reports the current record without changing anything. Use this instead
   of `work` for "where is delivery of this item" questions that are not
   actually asking to continue the work.

## Reading the output

- `delivery:readiness`: `in-progress` (normal), `ready-for-pr`
  (acceptance-verification complete, PR not yet created), `delivered` (PR
  recorded), `stale` (a resume invalidated recorded work, redo from
  `next_stage`), `blocked` (a stage exhausted its retries, needs
  `reset-stage` or another deliberate decision), `unavailable` (a stage's
  capability is not installed).
- `delivery:next_stage`: the first stage, in order, not yet `complete`;
  `none` once every stage is.
- `delivery:branch_name`: this delivery's one branch, computed once:
  `feature/<id>-<slug>`, or `bugfix/<id>-<slug>` for a Bug. Create or check it
  out before implementing (step 4); `advance` refuses to record
  `implementation` success from any other branch, or from a dirty
  repository, without `--force`.
- `delivery:auto_commit`: `no` by default. Never commit the
  implementation yourself unless this reads `yes` (only once the engineer
  has passed `--commit` to `work`/`begin`).
- `stage:<name>:status`: `pending`, `in-progress`, `complete`, `stale`,
  `blocked`, or `unavailable`, per stage, plus `stage:<name>:reason` when
  one was given.
- `criterion:<n>:status`: `pending`, `verified`, `failed`, or
  `unavailable`, per Acceptance Criteria line from the real work item.

Never report this skill's own stage machinery as if it were the item's
real Acceptance Criteria evaluation, and never report `delivered` when
`stage:pr-creation:status` is anything other than `complete`.
