# um-agentic-engineering

A shared [Kiro](https://kiro.dev) toolkit: skills and steering that install
once per workstation and are then available from every repository, without
copying anything into those repositories.

## Install

```sh
git clone git@github.com:jakubkeller/um-agentic-engineering.git
cd um-agentic-engineering
./install.sh
```

Then, from inside whichever repo you actually want set up: `agentic-eng init`
(installs the toolkit if that's not done yet, indexes the repo, and turns on
automatic refresh after commits/merges). Day-to-day after that, there are
only two calls that matter: `agentic-eng init` (again, any time, it's
idempotent) and `agentic-eng update`. `version`/`rollback`/`uninstall` exist
for recovery but aren't part of normal use. See
[docs/SETUP.md](docs/SETUP.md) for prerequisites, verification, and
uninstall, and [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
for common failure recovery.

## Usage

Once installed, all six skills are available from Kiro's chat in **any**
repository — nothing to import or configure per-repo:

- `/repo-snapshot` — summarizes the current repo: branch, status, recent
  commits.
- `repository-context` — just ask a natural-language question about the
  codebase (e.g. "where is `calculate_discount` defined?", "how are
  service clients typically structured?"). Confirmed against the real
  IDE: this works out of the box once `agentic-eng init` has run in that
  repo, since steering (always loaded) actively watches for this kind of
  question and runs the lookup itself, rather than depending on Kiro's
  own skill-matching alone. `/repository-context <question>` also works
  as an explicit, equally reliable alternative.
  Answers include file:line evidence, the indexed commit, whether the
  working tree is dirty/stale, and whether each result is
  `confidence=confirmed` (a verified definition) or `confidence=inferred`
  (a text match) — see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
  for what those mean. Works with no setup; install
  [Universal Ctags](https://ctags.io) for more `confirmed` results (see
  [docs/SETUP.md](docs/SETUP.md)). The same skill also answers a narrow
  cross-repository question — "what consumes this API?", "does repo B
  still call this function from repo A?" — for one named symbol across two
  given repositories, with source evidence from both sides, reported as
  `unknown` rather than invented when it isn't actually there. It also
  keeps itself current on its own through routine Git activity: install
  `post-commit`/`post-merge`/`post-checkout` hooks once
  (`install-hooks`/`hooks-status`) and a bounded, backgrounded refresh
  runs after commits, merges, and branch switches, so nobody has to
  remember to rebuild the cache by hand, and it's never a persistent
  watcher or daemon. The first time it needs to index a repository, it
  tries reusing that repository's own already-published baseline
  (`fetch-baseline`) before rebuilding one locally, with no flags needed:
  it auto-detects the feed and organization to pull from, verifies the
  artifact is actually intact and published for that exact repository
  before adopting it, and falls straight back to a local rebuild if
  anything about that isn't true.
- `work-intake`: given a real Azure DevOps Product Backlog Item/User
  Story, Bug, or Task, retrieves it through the Azure CLI and reports
  type-specific missing or empty fields and linked prerequisites as
  findings, referencing the item's own id/title/URL and clearly
  separating Azure DevOps's verified facts from the skill's own
  qualitative judgment of whether present content actually satisfies a
  criterion. For a Product Backlog Item with a confirmed positive QA
  Effort, also checks that its Acceptance Criteria actually contains
  testable Given/When/Then structure, flagging it with a suggested
  example when it doesn't; a confirmed zero never imposes that check,
  and a missing or invalid QA Effort is its own reported gap, never
  treated as zero. Requires the [Azure CLI](https://learn.microsoft.com/cli/azure/)
  (`az`, already `az login`'d); see [docs/SETUP.md](docs/SETUP.md).
- `work-status`: where is a work item in the delivery flow? Ask Kiro
  ("where is PBI 308928?", "has it been deployed to Test?") or run
  `agentic-eng whereis 308928` from a terminal. It follows the item's
  linked pull request to the repository's `<repo>-build` and
  `<repo>-release` pipelines and reports Sandbox, Dev, Test, Stage and
  Prod, by checking whether the PR's merge commit is in each run.
  Read-only; needs `az login` and the `azure-devops` extension. See
  [docs/SETUP.md](docs/SETUP.md).
- `solution-planning`: given one already-ready work item and one specific
  repository, produces a source-referenced implementation plan (affected
  components, concrete steps, risks, validation approach), reusing
  `work-intake` and `repository-context` for retrieval rather than
  duplicating either. Every piece of repository evidence is labeled
  `confirmed` or `inferred`, the same distinction `repository-context`
  itself uses. The plan is stored locally with an explicit
  pending/approved/rejected status; approving or rejecting it makes no
  Azure DevOps or indexing call at all. Retrieving it later re-checks the
  item and the repository live and reports whether anything material
  changed since it was last reviewed, so a stale approval is never
  silently treated as still good. From a terminal, this is the one skill
  reachable through `agentic-eng` directly (`agentic-eng plan gather
  <id-or-url>`, then `record`/`approve`/`reject`/`show`/`list`; `--repo`
  defaults to the current directory's repo when omitted), rather than only
  through Kiro's own chat. A second repository is also supported, but only
  for a verified provider/consumer dependency between two repositories
  (`--consumer-repo`, reusing `repository-context`'s own cross-repo `relate`
  check), producing one combined plan with affected components, ordering,
  and validation for both sides, never two arbitrary repositories.
- `pbi-delivery`: say "work on PBI 12345" (or run `agentic-eng work
  12345` from a terminal) and it carries that one ready work item through
  intake, context, planning, implementation, acceptance verification, and
  PR creation, in that order, reusing `solution-planning` alone for the
  first three (never calling `work-intake`/`repository-context` itself).
  The other three have no engine of their own here, acceptance
  verification and PR creation are future capabilities owned by other
  Features, so the agent performs or attempts each directly and reports
  the real outcome (`success`/`failure`/`unavailable`) rather than a
  faked one. Computes one branch name per delivery, once, from the item's
  own type and title (`feature/<id>-<slug>`, or `bugfix/<id>-<slug>` for a
  Bug), and refuses to record implementation as done from any other
  branch, without `--force`, so work can never land somewhere other than
  its own delivery's branch, or (without `--force`) while the repository
  is still dirty, so implementation is only ever recorded against a real
  commit. Never commits on the engineer's own behalf either, by default:
  `auto_commit` starts `no` and only ever becomes `yes` once the engineer
  passes `--commit`, remembered for the rest of that delivery. When a PR
  is opened, its title/description are generated the same way the
  `pr-description` skill does (the repo's own template, filled from the
  real diff), and recording that stage as done is refused, without
  `--force`, unless the PR's own text actually references the originating
  work item. One command covers both starting and picking back up: it
  auto-detects whether this item has been worked on before, and if so
  re-checks the repository's actual Git history against what was recorded
  before trusting any already-complete stage, so saying "work on it"
  again after an interruption never repeats finished work or opens a
  duplicate PR. Tracks per-stage retries with a bound. The engineer is
  never expected to track or drive individual stages by hand; the agent
  loops through them on its own, stopping only for the plan-approval gate,
  a commit it isn't allowed to make itself, or a genuine blocker. `--repo`
  defaults the same way `plan` does. The
  lower-level primitives this is built from (`begin`/`status`/`advance`/
  `resume`/`reset-stage`/`list`) exist under `agentic-eng deliver --help`
  for recovery, not day-to-day use.

The first five skills above are read-only against Azure DevOps and the
repositories they examine (`install-hooks` only ever touches a
repository's own local, untracked Git hooks, coexisting with any existing
hook content such as Husky's rather than replacing it; `work-intake` only
ever calls `az boards
work-item show`, never a write/update/create verb; `solution-planning`'s
only write target anywhere is its own local plan-store directory).
`pbi-delivery` is the one exception: by design, it drives real changes to
the target repository (implementation, through the engineer/agent, and
eventually a PR, through whatever PR-creation capability exists), gated on
an engineer-approved plan first; this skill's own script still only ever
writes to its local delivery-record directory.

You shouldn't need to discover `repository-context` yourself the first
time: a steering file (`toolkit/steering/repository-context-awareness.md`)
tells every agent to notice, once per repository per session, when a repo
has never been indexed, and index it itself right then (reusing a
published baseline when one exists, rebuilding locally otherwise) with a
one-line heads-up, rather than waiting to be asked a question that needs
it. The same moment also installs that repo's Git hooks if they aren't
there yet, so the cache keeps catching up on its own after that.

## Layout

- `toolkit/` — the global, installable content (skills, steering, reserved
  agents). See [toolkit/README.md](toolkit/README.md).
- `agentic-eng` — the CLI. Day to day: `init`, `update` (`install` is the
  same command as `init`, just the older name). Recovery:
  version/rollback/uninstall.
- `install.sh` — day-zero bootstrap wrapper (`agentic-eng` can't be on PATH
  before it's ever been run once); just calls `agentic-eng install`
  (= `init`). Run `agentic-eng init` directly afterward, from the repo you
  actually want set up.
- `scripts/smoke-test.sh` — repeatable, automated, fully-offline verification.
- `scripts/repo-context-smoke-test.sh` — same, for the `repository-context`
  skill's `repo-context.sh`.
- `scripts/work-intake-smoke-test.sh`: same, for the `work-intake` skill's
  `work-intake.sh`.
- `scripts/solution-planning-smoke-test.sh`: same, for the
  `solution-planning` skill's `solution-plan.sh`.
- `scripts/work-status-smoke-test.sh`: same, for the `work-status` skill's
  `work-status.sh`.
- `scripts/pbi-delivery-smoke-test.sh`: same, for the `pbi-delivery`
  skill's `deliver-pbi.sh`.
- `docs/` — setup, troubleshooting, and the PBIs this toolkit was built from.

## Why

Kiro's documented global discovery paths (`~/.kiro/skills/`,
`~/.kiro/steering/`) make a shared toolkit possible without any Kiro-side
install feature beyond "files in the right place." This repo is that place,
versioned and installed with one idempotent command.
