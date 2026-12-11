---
name: solution-planning
description: Use when a ready Azure DevOps Product Backlog Item/User Story, Bug, or Task needs a reviewable implementation plan against a repository, or a verified provider/consumer dependency across two repositories, e.g. "draft an implementation plan for PBI 12345", "plan this bug against this repo", "plan this coordinated change across these two repos", "is there an approved plan for this item", "approve/reject this plan". Orchestrates the existing work-intake and repository-context skills rather than re-fetching Azure DevOps or re-indexing the repository itself, produces a source-referenced plan (affected components, concrete steps, risks, validation approach) labeling every piece of repository evidence confirmed or inferred, and stores it locally with an explicit pending/approved/rejected status. Never writes code, opens a PR, or treats an unapproved or drifted plan as executable.
metadata:
  author: um-agentic-engineering
  version: 1.1.0
---

# Solution Planning

Turn one ready Azure DevOps work item (a Product Backlog Item/User Story,
Bug, or Task) and one specific repository into a reviewable, source-grounded
implementation plan, grounded in real evidence from both, with an explicit
human approval or rejection recorded before anything downstream can treat it
as executable. PBI 298236. A second repository is also supported, but only
for a **verified** provider/consumer dependency between two repositories
(PBI 298238) - see the dedicated section below; never for two arbitrary
repositories.

This skill never writes code or opens a pull request. It never calls `az`
or an indexer directly: all Azure DevOps retrieval goes through the existing
`work-intake` skill, and all repository intelligence (single-repo or
cross-repo) goes through the existing `repository-context` skill. The only
thing it ever writes is its own local plan-store record; the work item and
the repositories themselves are never modified.

## Steps

1. Identify the work item ref (bare id, if this repository's own
   `docs/pbi/<id>.md`-style convention applies and an id is named, or a full
   work item URL) and the **one** target repository root. A second
   repository is only ever brought in for a verified provider/consumer
   dependency (see "Cross-repository coordinated planning" below) - never
   for two arbitrary, unrelated repositories.
2. Find this skill's own installed directory (typically
   `~/.kiro/skills/solution-planning/`) and run, with no `--symbol` yet:
   ```
   bash <that-dir>/solution-plan.sh gather "<id-or-work-item-url>" --repo "<repo-root>" [--org "<url>"] [--rubric "<path>"]
   ```
   Invoke it with `bash <path>`, not `<path>` directly. This shells out to
   the sibling `work-intake.sh`/`repo-context.sh` scripts itself; never call
   `az` or an indexer yourself on this skill's behalf.
3. Read `plan:status`/`item:status` exactly as `work-intake`'s own SKILL.md
   already specifies for its `assess` output (reused, not reinvented): an
   `item:status=unavailable` reason is relayed plainly and stops the flow
   here; `plan:status=unavailable` with reason `repo-unavailable` means
   `--repo` doesn't point into a usable git repository; a
   `work-intake-script-not-found`/`repo-context-script-not-found` reason
   means this installation is missing a sibling skill, not something to
   guess around. On success, state the item's id/type/title/state/url back
   to the engineer early, same as `work-intake` requires.
4. Read the `CRITERION`/`FIELD-TEXT`/`FINDING`/`LINK` lines exactly as
   `work-intake`'s own SKILL.md steps 5-8 specify: confirmed fact from the
   script, your own labeled assessment on top of it where one is actually
   needed, never blended into one unlabeled claim. If the item itself isn't
   actually ready (real blocking findings), say so and stop rather than
   planning against a known gap.
5. From the item's real text (Objective/Scope/Expected Behavior for a PBI,
   the repro/expected-actual text for a Bug, the technical objective for a
   Task), form your own hypothesis of which symbols, files, or components
   are plausibly affected. State this explicitly as your own assessment,
   not a fact, before you've verified any of it against the real repository.
6. Re-run `gather` with one or more `--symbol "<name>"` flags (repeatable;
   batch as many as you have hypotheses for) to get real evidence:
   ```
   bash <that-dir>/solution-plan.sh gather "<id-or-work-item-url>" --repo "<repo-root>" --symbol "<name>" [--symbol "<name>"...]
   ```
   Each `>>>REPO-CONTEXT symbol=...>>>` block is that symbol's real
   `repository-context` output. Report each `RESULT` labeled `confirmed`
   (an actual indexed definition) or `inferred` (grep/diff), exactly as
   `repository-context`'s own SKILL.md requires. A symbol with zero
   `RESULT` lines is reported as such, never a guessed file/line.
7. Compose the plan narrative yourself, with every sentence visibly tagged
   confirmed fact or your own assessment:
   - **Affected components**: grounded in step 6's real, labeled evidence.
   - **Concrete steps**: a real sequence, not a generic checklist.
   - **Risks**: call out any `basis=relation status=missing`/empty
     criterion, ambiguous item text, or an unverified symbol hypothesis as
     an explicit unknown, never silently resolved either way.
   - **Validation approach**: grounded in the item's real Acceptance
     Criteria text, including its Gherkin-testability/QA Effort facts
     (`gherkin=`, `item:qa_effort_status=`) when `work-intake`'s own
     guidance for those applies.
8. Write that narrative to a file (your own scratchpad, never passed
   through argv) and run:
   ```
   bash <that-dir>/solution-plan.sh record "<id-or-work-item-url>" --repo "<repo-root>" --content-file "<path>" [--symbol "<name>"...]
   ```
   This re-fetches the item and repository fresh at the moment of
   recording, so the stored baseline always reflects what was actually
   reviewed, not a stale `gather` call from earlier in the conversation.
   `plan:status=recorded` always comes back with `plan:approval_status=pending`,
   even if a prior record for this same item+repo was already approved: a
   revised narrative has never been seen by a human in this form, so an
   edit can never silently keep an old approval alive. Present the full
   narrative to the engineer now and explicitly ask them to approve or
   reject it. Never infer approval from silence, or from the conversation
   simply continuing to another topic.
9. Only on an explicit instruction in this conversation, run exactly one of:
   ```
   bash <that-dir>/solution-plan.sh approve "<id-or-work-item-url>" --repo "<repo-root>" [--org "<url>"]
   bash <that-dir>/solution-plan.sh reject  "<id-or-work-item-url>" --repo "<repo-root>" [--org "<url>"]
   ```
   Both work fully offline (no Azure DevOps call, no repository indexing):
   `approve` promotes whatever `record` most recently captured to the
   approved baseline; it never re-fetches live state itself, specifically
   so a plan can never be approved against content that drifted after it
   was last reviewed without that drift being reviewed too.
10. To retrieve a plan later, run:
    ```
    bash <that-dir>/solution-plan.sh show "<id-or-work-item-url>" --repo "<repo-root>" [--org "<url>"] [--rubric "<path>"]
    ```
    Read `plan:status`: `not_found` means nothing has been recorded yet for
    this exact item+repository pair. Found, then read `plan:comparison`
    (a fresh live re-check, not the stored baseline alone):
    - `unavailable`: the live re-check itself failed (relay
      `plan:comparison_reason`); present the stored plan as "last confirmed
      at `plan:recorded_at`/`plan:approved_at`, not re-verified just now,"
      never as current.
    - `unchanged`: still grounded in the same reality it was last reviewed
      against.
    - `changed`: relay exactly which of `plan:changed_requirement_text`,
      `plan:changed_item_state`, `plan:changed_repo_head` moved, as
      confirmed fact. Then give your own judgment, out loud, on whether
      that's material, and ask the engineer whether to re-record (steps
      5-8, possibly with an unchanged narrative if nothing substantive
      actually needs to change) and re-approve, or leave it as-is.
    Always relay `plan:executable` plainly (`yes` only when
    `plan:approval_status=approved` **and** `plan:comparison=unchanged`).
    Never treat `plan:executable=no` as good enough to act on, and never
    describe an unapproved or drifted plan as ready to implement.
11. Run `list [--repo "<repo-root>"]` when asked what plans already exist.
12. State plainly, whenever relevant, that this skill never writes code,
    never opens a pull request, never calls `az` or an indexer directly,
    and declines if asked to implement the approved plan itself, since that
    is explicitly out of scope here.

## Cross-repository coordinated planning (provider/consumer)

Use this when the work item describes a change that spans a **provider**
repository (where a contract, function, or endpoint is defined) and a
**consumer** repository (where it's called/used), and that dependency is
verifiable, not just assumed. This reuses `repository-context`'s own
`relate` call (PBI 298238) - it never builds a second dependency index, and
it never plans across two repositories that aren't in a provider/consumer
relationship for a specific named symbol.

1. Identify both repository roots: the provider as `--repo`, the consumer
   as the new `--consumer-repo`.
2. Hypothesize symbols as in step 5 above, and also check whether a
   relevant dependency was already confirmed in an earlier turn, via:
   ```
   bash <that-dir>/../repository-context/repo-context.sh relations-for "<provider-repo-root>"
   ```
   (the same technique the `cross-repo-dependency-awareness` steering file
   uses) so an already-verified dependency isn't missed just because this
   planning session started cold.
3. Run `gather` with `--consumer-repo` and one or more `--symbol` flags:
   ```
   bash <that-dir>/solution-plan.sh gather "<id-or-work-item-url>" --repo "<provider-root>" --consumer-repo "<consumer-root>" --symbol "<name>" [--symbol "<name>"...]
   ```
   Each `>>>REPO-RELATION symbol=...>>>` block carries `rel:status=supported`
   (real evidence on **both** sides) or `rel:status=unknown` (evidence
   missing on at least one side) - read it exactly as plainly as
   `repository-context`'s own guidance for `relate`: never infer or invent
   a relationship just because two names sound related. `relate` requires
   the **same literal symbol name** on both sides, so a contract that's
   genuinely renamed across the boundary (common for HTTP APIs) can
   legitimately report `unknown` despite a real dependency - report that as
   a possible/unknown impact, never as "no dependency."
4. Label evidence at **two layers**, both named explicitly in the
   narrative: each `PROVIDER`/`CONSUMER` line's own
   `confidence=confirmed|inferred` (same as a single-repo `RESULT`), and the
   relationship-level `rel:status=supported|unknown` on top of that. Use
   each hit's `kind=` (e.g. `function` vs `reference`) to judge which side
   defines the contract and which side merely calls it - that's what
   grounds the ordering judgment in the next step, not something to
   compute separately.
5. Compose one combined narrative, every sentence tagged confirmed fact or
   your own assessment as usual: affected components **per repository**,
   compatibility considerations (what the provider-side change could break
   for the consumer), ordered work (which repository merges/ships first -
   grounded in the real evidence and the item's own criteria, never
   assumed by default convention), and validation **per repository**.
6. Same mechanics as the single-repo flow from here: write the narrative to
   a file and run `record ... --consumer-repo "<consumer-root>" --content-file "<path>"`,
   then `approve`/`reject ... --consumer-repo "<consumer-root>"` only on
   explicit instruction, then `show ... --consumer-repo "<consumer-root>"`
   to retrieve or re-check later. A single-repo plan and a cross-repo plan
   for the same item+provider are stored as separate records (one isn't
   promoted into the other); `plan:changed_consumer_repo_head` reports
   drift in the consumer repository specifically, folded into the same
   `plan:comparison`/`plan:executable` facts as before.

## Notes

- This skill is installed globally (`~/.kiro/skills/solution-planning/`) by
  the `um-agentic-engineering` toolkit installer, as a sibling of
  `work-intake` and `repository-context`; see the toolkit's `docs/SETUP.md`.
  It depends on both being installed in the same release.
- Local storage only:
  `~/.kiro/.um-agentic-engineering/solution-plans/<key>/` (one `plan.txt` +
  `plan.md` per work item + repository pair, the same convention
  `repository-context` uses for its own cache). Nothing here is ever
  written back to Azure DevOps or into the target repository.
- `record`/`gather`/`show` all shell out to the installed `work-intake.sh`
  and `repo-context.sh` as siblings, auto-discovered by relative path;
  `--work-intake-script`/`--repo-context-script` (or
  `$AGENTIC_SOLUTION_PLANNING_WORK_INTAKE_SCRIPT`/
  `$AGENTIC_SOLUTION_PLANNING_REPO_CONTEXT_SCRIPT`) override that only if
  needed. A `*-script-not-found` reason means a sibling skill is missing
  from this installation, not something to work around by guessing another
  path.
- `approve`/`reject` make no subprocess calls at all (no `az`, no indexer,
  no network): the record they act on is always whatever `record` last
  wrote, which is also why re-grounding after drift is "`record` again,
  then `approve`," not a separate "reapprove" verb.
- `gather` never touches the plan store; only `record`/`approve`/`reject`
  do. Run `show`/`list` as often as needed without affecting anything.
- Run `bash <that-dir>/solution-plan.sh --help` for the full command
  surface (`gather`, `record`, `approve`, `reject`, `show`, `list`).
