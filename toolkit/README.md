# Toolkit content

Everything under this directory (`toolkit/`) is **global toolkit content**:
it gets resolved from the latest approved release tag and copied by
`../agentic-eng` (bootstrapped via `../install.sh` on first run) into the
engineer's home directory (`~/.kiro/`), where Kiro discovers it from any
workspace. Nothing in here is specific to this repository.

Everything *outside* `toolkit/` in this repo (`docs/`, `scripts/`, this
repo's own README, etc.) is **repository-owned project context** — material
about developing and maintaining the toolkit itself. It is never installed
onto a workstation.

## Categories

- **`skills/`** — one directory per skill, each containing a `SKILL.md`
  (Kiro's required format: YAML frontmatter with `name` + `description`,
  then markdown instructions). Installed to `~/.kiro/skills/<name>/`.
  Contains the sample skill for this PBI, `repo-snapshot`, and
  `repository-context` (source-grounded symbol/reference lookup, including
  across two different repositories via `relate`/`relate-status`: a
  provider/consumer dependency check for one named symbol, not
  organization-wide discovery). `relations-for` then lists every such
  confirmed relationship a given repository is already part of, which is
  what lets an agent notice a known dependency on its own instead of
  needing to be asked. The same skill also keeps itself current through
  routine Git activity via `install-hooks`/`hooks-status`: a
  `post-commit`/`post-merge`/`post-checkout` hook triggers a bounded,
  backgrounded `refresh` (never a watcher or daemon) so the cache doesn't
  go stale between questions, coexisting with any existing hook content
  (Husky included) instead of overwriting it. Also contains `work-intake`
  (PBI 297921: a type-aware, source-linked Azure DevOps readiness
  assessment for a Product Backlog Item/User Story, Bug, or Task, through
  one shared retrieval-and-reporting path driven by a plain-text
  per-type rubric, `rubric.conf`, rather than separate logic per type).
  It's read-only end to end (the only Azure DevOps calls it ever makes
  are `az boards work-item show` and the `azure-devops` CLI extension's
  own `list`/`add`), and it reports missing, empty, or inaccessible
  fields and linked prerequisites as findings without guessing at
  content that isn't there, always distinguishing Azure DevOps's own
  verified facts from the skill's labeled qualitative assessment of
  whether present content actually satisfies a criterion. PBI 297924
  extends it with QA Effort interpretation for a Product Backlog Item:
  a confirmed positive QA Effort value requires its Acceptance Criteria
  to actually contain testable Given/When/Then structure (flagged, with
  a suggested example, when it doesn't), a confirmed zero never imposes
  that extra check, and a missing or invalid QA Effort is reported as
  its own gap rather than ever being treated as zero. Also contains
  `solution-planning` (PBI 298236, Feature 298231: turns one ready work
  item and one specific repository into a source-referenced
  implementation plan with an explicit approval record), with its own
  companion script `solution-plan.sh`. It never calls `az` or an indexer
  itself: it shells out to `work-intake.sh`/`repo-context.sh` for every
  retrieval, so there is no duplicate ADO retrieval, indexing, or
  dependency discovery anywhere in this toolkit. It stores its
  pending/approved/rejected plan records under
  `~/.kiro/.um-agentic-engineering/solution-plans/<key>/`, fingerprinted
  against the item's requirement text, its state, and the repository's
  commit, so a later retrieval can tell whether anything material
  changed since the plan was last reviewed rather than trusting a stale
  approval. PBI 298238 extends the same script/skill with
  `--consumer-repo`, for a verified provider/consumer dependency across
  two repositories: it reuses `repo-context.sh`'s own `relate` call rather
  than building a second dependency index or a separate planning engine,
  and stores a cross-repo plan as its own distinct record (never merged
  with a single-repo plan for the same item and provider). Also
  contains `work-status` (where is a work item in the
  Sandbox/Dev/Test/Stage/Prod flow?): it follows a work item's linked
  pull request to the repository's `<repo>-build` and `<repo>-release`
  pipeline runs and checks, through Azure DevOps's commit-compare API,
  whether the PR's merge commit is in each run. Read-only, and also
  reachable from a terminal as `agentic-eng whereis <id>`. It needs
  `python3` as well as `az`. Also contains `pbi-delivery` (PBI 298339,
  Feature 298232: a reusable end-to-end delivery workflow, intake through
  a PR, for one ready work item), with its own companion script
  `deliver-pbi.sh`. intake/context/planning are never re-derived by
  calling `work-intake.sh`/`repo-context.sh` directly; this skill only
  ever shells out to the existing `solution-plan.sh` and reads its
  drift-checked `show`/`gather` output, so there is still no second
  intake or planning engine anywhere in this toolkit. implementation,
  acceptance-verification, and PR creation have no engine here either
  (the latter two are future capabilities owned by other Features): the
  agent performs or attempts each directly and reports the real outcome
  through `advance`, including `unavailable` for a capability that isn't
  installed yet, rather than a faked success. It computes one branch name
  per delivery, once, from the item's own type and title
  (`feature/<id>-<slug>`, or `bugfix/<id>-<slug>` for a Bug), and
  `implementation`'s own `advance --outcome success` refuses to record
  from any other branch, or while the repository is dirty, without
  `--force`. It never commits on the engineer's own behalf either, by
  default (`auto_commit` starts `no`, only ever becomes `yes` once
  `--commit` is passed to `work`/`begin`, and stays that way for the rest
  of the delivery). `pr-creation`'s own `advance --outcome success` needs
  `--evidence-file <path>` holding the PR's real title/description text
  and refuses, without `--force`, unless that text actually references
  the originating work item. That text is written using the same
  mechanics the `pr-description` skill uses, spelled out directly in
  SKILL.md rather than assumed available, since Kiro (unlike Claude Code)
  has no guaranteed access to that skill. It stores lightweight stage
  records under
  `~/.kiro/.um-agentic-engineering/pbi-deliveries/<key>/delivery.txt`,
  bounds retries per stage (`--max-retries`, default 3, blocking the
  stage once exhausted until a deliberate `reset-stage`), and on every
  call after the first re-checks the repository's actual Git history
  against the commit recorded for `implementation`, cascading any
  now-stale stage forward rather than trusting a record that no longer
  matches reality. The engineer-facing surface is one command,
  `work` (`agentic-eng work <id-or-url>`, or "work on PBI 12345" to the
  agent directly): it auto-detects whether this is the first time or a
  pickup after an interruption, so there is nothing to track or choose
  between by hand. `begin`/`status`/`advance`/`resume`/`reset-stage`/
  `list` are the primitives `work` is built from, for recovery and
  inspection, also reachable from a terminal as
  `agentic-eng deliver <subcommand>`. A
  skill's folder may also hold a companion deterministic script alongside
  its `SKILL.md` (see `repository-context/repo-context.sh` and
  `work-intake/work-intake.sh`) when its logic needs to be testable, not
  just prose a Kiro agent follows; `agentic-eng`
  copies and caches a skill's whole folder, so this needs no installer
  changes. Every skill here must also pass `agentic-eng`'s pre-activation
  validation (frontmatter `name:` matches the folder, non-empty
  `description:`) or a release shipping it will be rejected, not silently
  installed.
- **`steering/`** — shared instruction files (Kiro "steering" docs) that
  should apply across every repository an engineer works in. Installed to
  `~/.kiro/steering/`. Contains `repository-context-awareness.md`
  (`inclusion: always`), which tells every agent to check, once per
  repository per session, whether that repository has ever been indexed by
  `repository-context` and, if not, index it itself right then rather
  than waiting to be asked, and whether that repository's Git hooks already
  keep the cache current and, if not, installs them itself in the same
  moment; it also checks once per session (workstation
  level, not per-repo) whether Universal Ctags is installed at all and, if
  not, states the exact install command up front rather than only
  reporting that results are degraded. Also contains
  `cross-repo-dependency-awareness.md` (`inclusion: always`), which tells
  every agent to check, every time it's about to change an existing
  symbol's definition, whether another repository was already confirmed
  (via `relate`) to depend on it, and mention that unprompted rather than
  leaving the engineer to think to ask. (Separately, `agentic-eng` itself
  *generates* `~/.kiro/steering/um-agentic-engineering-status.md` at
  install/update/rollback time to record the installed version in every
  agent's context: that file isn't shipped from here, it's synthesized.)
- **`agents/`** — reserved for shared custom agent definitions. Kiro's
  global discovery mechanism for custom agents has not been verified (unlike
  skills and steering, which Kiro's docs explicitly document as reading from
  `~/.kiro/skills/` and `~/.kiro/steering/`), so `agentic-eng` does not
  install anything from this directory yet. Do not add content here until
  that mechanism is confirmed — see `docs/TROUBLESHOOTING.md`.

## Naming convention

Pick skill and steering file names that are unlikely to collide with an
engineer's own personal skills (which live in the same global directories).
Prefixing with context (e.g. `repo-snapshot` rather than `snapshot`) is
encouraged but not enforced by tooling.
