---
name: work-intake
description: Use when assessing whether an Azure DevOps work item (Product Backlog Item/User Story, Bug, or Task) is ready for engineering work to begin, e.g. "is this PBI ready", "assess bug 12345", "check readiness of task 67890 before I start", "review this ADO work item". Retrieves the real work item through the az CLI (read-only, never writes back) and reports type-specific missing or empty fields, QA Effort and Gherkin-testability gaps on a Product Backlog Item's Acceptance Criteria, and linked prerequisites as actionable findings, always distinguishing Azure DevOps's own verified facts from this skill's qualitative assessment of whether present content actually satisfies a criterion.
metadata:
  author: um-agentic-engineering
  version: 1.1.0
---

# Work Intake

Produce a type-aware, source-linked readiness assessment for one real Azure
DevOps work item: a Product Backlog Item (or User Story), a Bug, or a
Task, using one shared retrieval-and-reporting skill rather than separate
logic per type. PBI 297921, extended by PBI 297924 with QA Effort
interpretation and Gherkin-testability checking.

This skill never changes the work item it's assessing. It has no
update/create/delete path anywhere, and nothing in these steps ever asks
you to edit the item on the engineer's behalf. Gaps are reported so a
human can decide what to do about them, never silently filled in or fixed
through ADO itself.

## Steps

1. Identify the work item: a bare id, or (preferred, since it needs no
   `--org`) a full work item URL
   (`https://dev.azure.com/<org>/<project>/_workitems/edit/<id>`, the
   `*.visualstudio.com` equivalent, or an on-prem
   `.../tfs/<collection>/<project>/_workitems/edit/<id>` form). If the
   engineer names only a number (e.g. "PBI 297921") and this repository
   has a matching `docs/pbi/297921.md`-style file, that number is likely
   also the real ADO id, but that's this repository's own convention,
   not something this skill can assume generically, and either way the
   retrieved title/type must be shown back to the engineer so they can
   confirm it's actually the item they meant before treating anything
   further as settled.
2. Find this skill's own installed directory (the folder this `SKILL.md`
   lives in, typically `~/.kiro/skills/work-intake/`) and run:
   ```
   bash <that-dir>/work-intake.sh assess "<id-or-work-item-url>" [--org "<url>"]
   ```
   Invoke it with `bash <path>`, not `<path>` directly, so a lost
   executable bit can never silently break the skill. Omit `--org` when
   the reference is a full URL (it's parsed straight out of it) or when
   `$AGENTIC_WORK_INTAKE_ORG` is already set; otherwise ask the engineer
   for the organization URL rather than guessing one.
3. Read `item:status`:
   - `unavailable`: report `item:reason` to the engineer plainly and stop.
     Don't retry blindly or guess at a cause beyond what's printed.
     For `az-cli-missing`, `azure-devops-extension-unavailable`, or
     `azure-cli-not-logged-in` specifically, give the fix in that same
     message (installing the CLI, `az extension add --name
     azure-devops`, or `az login`/`az devops login`) rather than making
     them go find it. For `no-organization-given`, ask for the
     organization URL or the full work item link. For
     `ado-request-failed`, relay the warning's own az error text (e.g. a
     real "does not exist, or you do not have permissions" message)
     rather than inventing a reason.
   - `ok`: continue. Always state the item's `id`, `type`, `title`,
     `state`, and `url` back to the engineer early in the report. That
     is what "references the original ADO item" means in practice.
4. Read `item:type_supported`:
   - `no`: this work item's type has no entry in the active rubric (only
     Product Backlog Item/User Story, Bug, and Task are supported today).
     Say so plainly, still report the header facts and any `LINK` lines
     (step 6), and stop there. Never evaluate it against a guessed-at
     rubric for a type it doesn't actually match.
   - `yes`: `item:canonical_type` names which of the three rubrics
     applied; continue to step 5.
5. For each `CRITERION` line, apply the right layer of judgment: a
   confirmed fact only from the script, or a labeled assessment from you
   on top of it where one is actually needed.
   - `basis=field status=missing|empty|unavailable`: the script already
     emitted a matching `FINDING`. Relay it as a **confirmed** fact
     (Azure DevOps genuinely has nothing there); you don't need to add
     judgment to it.
   - `basis=field status=present`: read the `>>>FIELD-TEXT>>>` block
     printed right after it, the field's real, sanitized content, and
     judge, yourself, whether that content actually satisfies this
     criterion's rubric wording below, not just that *a* field exists.
     Several criteria share the same backing field (e.g. a PBI's
     Objective, Scope, and Expected Behavior are all `System.Description`,
     since Azure DevOps has no separate field for each), so read that text
     once and judge each criterion against it separately. Always label
     this explicitly as your own **assessment**, distinct from the
     script's **confirmed** presence fact, and ground it in what the text
     actually says. Quote or closely paraphrase it; never assert
     specifics the text doesn't contain.
   - `basis=relation`: `matched_links` tells you how many links of the
     listed kinds were actually found (e.g. Task's Prerequisites checks
     Predecessor/Related). The script deliberately emits no `FINDING`
     here even when `status=missing`; zero prerequisites can be
     entirely legitimate. Decide for yourself, from the item's actual
     content and the `LINK` lines, whether that's worth calling out, and
     if you do, label it as your own assessment, never as a tool-verified
     gap.
6. Read `item:qa_effort_status` (printed only for a Product Backlog
   Item/User Story once a real QA Effort field is mapped in the rubric;
   PBI 297924):
   - `not_configured`: the rubric has no real QA Effort field mapped yet
     (it ships as `-` until confirmed). Say so plainly if the engineer
     asks about QA Effort specifically; never guess a value, and never
     apply step 7's Gherkin check without it.
   - `missing` or `invalid`: the script already emitted a matching
     `FINDING severity=blocking criterion=QA Effort`. Relay it as a
     **confirmed** fact and never substitute either state for `zero`:
     a blank or unparseable QA Effort means nobody has actually
     confirmed whether Gherkin-level rigor is needed here, which is a
     different, more open gap than a confirmed zero.
   - `zero`: a legitimate, confirmed value (`item:qa_effort_value=0`).
     Apply no QA-specific Gherkin requirement on this basis alone; judge
     the Acceptance Criteria criterion the normal way (step 5), and
     ordinary engineering tests remain expected regardless.
   - `positive`: `item:qa_effort_value` names the real number. Continue
     to step 7 for the Acceptance Criteria criterion specifically.
7. When, and only when, `item:qa_effort_status=positive`, the Acceptance
   Criteria `CRITERION` line carries an extra `gherkin=yes|no` fact: a
   confirmed, deterministic check for literal Given/When/Then wording in
   the field text, never a judgment about whether the scenario is
   actually well-formed or correct.
   - `gherkin=yes`: the script found that structure. Still apply your
     own judgment (step 5) to whether the scenario's real content is
     testable and correct; the keyword check alone doesn't guarantee
     that.
   - `gherkin=no`: the script already emitted a matching `FINDING
     severity=blocking criterion=Acceptance Criteria
     reason=untestable-gherkin`, plus a `>>>SUGGESTED-GHERKIN>>>` block
     with a generic Given/When/Then template. Relay the finding, and
     turn that template into a concrete, actionable example grounded in
     this item's own real content (its Objective/Scope/Expected
     Behavior text), never a generic placeholder copied verbatim.
   When `item:qa_effort_status` is `zero`, `missing`, `invalid`, or
   `not_configured`, never raise this kind of finding on Acceptance
   Criteria; only a confirmed positive QA Effort triggers it.
8. For each `LINK` line: `accessible=yes` entries are confirmed facts
   (the linked item's real type/title/state); report `accessible=no`
   entries as explicitly flagged with the reason given. Never silently
   drop one, and never guess at an explanation beyond what's printed.
9. Compose the report with those two kinds of content kept visibly
   separate throughout: confirmed fact vs. your own assessment. Never
   blend them into one unlabeled claim. List every missing/empty
   required field as an actionable finding naming the real ADO field
   (e.g. "Acceptance Criteria (Microsoft.VSTS.Common.AcceptanceCriteria)
   is empty; add before implementation starts"), list every untestable
   or missing/invalid QA Effort finding the same way, and list every
   link found, accessible or not.
10. If the goal is just to see the raw retrieval (e.g. debugging the
    integration itself, or wanting the field text without a readiness
    framing), run `show` instead of `assess`. It's the identical
    retrieval and `CRITERION`/`FIELD-TEXT`/`LINK` output (including the
    `gherkin=` fact and `item:qa_effort_status`); it just never prints a
    `FINDING` line.
11. To see exactly which Azure DevOps field each criterion, and QA
    Effort, currently map to (useful once this project's actual field
    mapping has been confirmed and the bundled rubric has been
    customized for it; PBI 297921 and PBI 297924 both explicitly leave
    their respective field mappings as an open dependency, and
    `<that-dir>/rubric.conf` is where both mappings live), run:
    ```
    bash <that-dir>/work-intake.sh rubric
    ```

## Readiness rubric (default, see `rubric.conf` for the authoritative version)

| Type | Criteria |
|---|---|
| Product Backlog Item / User Story | Objective, Scope, Expected Behavior, Acceptance Criteria (Gherkin-testability gated on a confirmed positive QA Effort, see steps 6-7) |
| Bug | Expected/Actual Result, Reproduction Steps, Environment, Evidence |
| Task | Technical Objective, Prerequisites, Completion |

## Notes

- This skill is installed globally (`~/.kiro/skills/work-intake/`) by the
  `um-agentic-engineering` toolkit installer, the same way as
  `repo-snapshot` and `repository-context`; see the toolkit's
  `docs/SETUP.md`.
- Read-only end to end: `work-intake.sh` only ever calls
  `az boards work-item show` (plus `az extension list`/`az extension add`
  for the CLI extension itself). There is no update/create/delete
  command in this skill, and there never will be. PBI 297921 requires
  that a readiness assessment never changes the record it's reporting
  on.
- Requires the [Azure CLI](https://learn.microsoft.com/cli/azure/)
  (`az`, already `az login`'d); see the toolkit's `docs/SETUP.md`. The
  `azure-devops` extension is added automatically the first time it's
  needed if it isn't already present; nothing else about the CLI is
  installed or configured by this skill.
- Retrieval and reporting are genuinely shared, not just documented as
  shared: `work-intake.sh` has exactly one code path that fetches a work
  item and walks its rubric, driven by `rubric.conf`, for every supported
  type. There's no separate PBI/Bug/Task implementation to keep in
  sync.
- `rubric.conf` next to `work-intake.sh` is the one place the
  field/relation mapping, and the QA Effort field mapping, both live;
  point `--rubric <path>` or `$AGENTIC_WORK_INTAKE_RUBRIC` at a
  project-specific copy once a project's real mapping is confirmed,
  rather than editing `work-intake.sh` itself.
- QA Effort (PBI 297924) only ever gates whether the Acceptance Criteria
  criterion also needs testable Given/When/Then structure; a zero,
  missing, invalid, or not-yet-configured QA Effort never removes the
  plain presence check that criterion already gets from step 5, and
  Task's and Bug's criteria are never affected by QA Effort at all.
- Nothing about QA Effort is ever written back to Azure DevOps either;
  it's read the same way every other field is, through the same
  `az boards work-item show` call.
- Run `bash <that-dir>/work-intake.sh --help` for the full command
  surface (`show`, `assess`, `rubric`).
