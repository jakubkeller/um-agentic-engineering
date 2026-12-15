# Setup

## What this installs

A shared [Kiro](https://kiro.dev) toolkit, installed once per workstation
into Kiro's own global discovery paths, so it's available from every
repository without being copied into any of them:

| Content           | Installed to          | Kiro surfaces that see it |
|--------------------|------------------------|----------------------------|
| Skills (`toolkit/skills/`) | `~/.kiro/skills/<name>/` | **IDE only** |
| Steering (`toolkit/steering/`) | `~/.kiro/steering/<file>.md` | IDE and CLI |

These paths and the IDE/CLI split come from Kiro's own documentation
(kiro.dev/docs/skills, kiro.dev/docs/steering) — they are not something this
tool invents. There is no documented Kiro CLI command or install API for
*global* skills; Kiro's own IDE "Import a skill" feature works by copying
files into `~/.kiro/skills/`, and that's exactly what `agentic-eng` does
too, just without requiring the IDE.

## Prerequisites

- macOS, Linux, or **Windows via WSL** — each with `bash` and `git` (both
  ship by default on macOS, most Linux distros, and any WSL distro; this
  tool is written to be compatible with bash 3.2, macOS's default).
- A writable home directory and network access the first time you install
  or update (to fetch release tags). `rollback` never needs network.
- [Kiro](https://kiro.dev) installed to actually use the toolkit — but the
  tool does not hard-require it. If Kiro isn't detected it installs anyway
  and warns, since Kiro will discover the files once it's installed.
- **Optional:** [Universal Ctags](https://ctags.io) (`brew install
  universal-ctags` on macOS, `apt-get install universal-ctags` on
  Linux/WSL) lets the `repository-context` skill return verified symbol
  definitions. Without it, that skill automatically falls back to a direct
  text search — no hard requirement, and nothing else in the toolkit needs
  it. Note: stock macOS ships an unrelated BSD `ctags` under the same
  name; the skill only uses the real Universal Ctags when it's actually
  installed.
- **Optional:** the [Azure CLI](https://learn.microsoft.com/cli/azure/)
  (`az`, with `az login` already done) lets `repository-context` adopt a
  repository's already-published baseline instead of rebuilding one
  locally. Without it, that step is simply skipped and the toolkit falls
  back to a local rebuild exactly as it would anyway.
- **Required for `work-intake`:** the same [Azure CLI](https://learn.microsoft.com/cli/azure/)
  (`az`, with `az login` already done), since that skill has no local
  fallback: it exists specifically to retrieve a real Azure DevOps work
  item. The `azure-devops` CLI extension is added automatically
  (`az extension add --name azure-devops`) the first time it's needed if
  it isn't already present; nothing else is installed or configured on
  your behalf. Every other skill in this toolkit works with no Azure CLI
  at all.

**Native Windows (PowerShell/cmd, no WSL) is not supported.** `agentic-eng`
is a bash script and the auto-PATH step writes to `~/.zshrc`/`~/.bashrc` —
inside WSL that's the right place (it's just Linux), but there's no
PowerShell/cmd equivalent today. If you're on Windows, install and run
everything from inside a WSL terminal, not Git Bash (unverified) and not a
native PowerShell/cmd prompt.

> **Unverified on WSL specifically:** this installs into *that shell's*
> `~/.kiro/` — i.e. WSL's Linux home directory. If Kiro itself runs as a
> native Windows app rather than inside WSL (e.g. via a WSL/Remote
> extension), it may read a *different* `~/.kiro/` (the Windows one) than
> the one this installs into, and the skill/steering files would silently
> never be seen by Kiro. Nobody has confirmed which case applies yet on a
> real WSL VDI — check this once before relying on it, the same way the
> real-tag end-to-end flow still needs a first manual check.

## Install (day zero)

`agentic-eng` can't be on your PATH before you've ever run it once, so the
very first install always starts from a clone:

```sh
git clone git@github.com:jakubkeller/um-agentic-engineering.git
cd um-agentic-engineering
./install.sh
```

`install.sh` is a thin bootstrap wrapper — it just runs `./agentic-eng
install`, which is the exact same command as `init` (same code, older
name, kept only because `install.sh` has to call it before `agentic-eng`
itself is on `PATH`). That one run:

1. resolves the **latest approved release** (the highest `vX.Y.Z` git tag on
   this repo — not whatever commit happens to be checked out),
2. installs it into `~/.kiro/skills/` and `~/.kiro/steering/`,
3. copies `agentic-eng` itself to `~/.kiro/.um-agentic-engineering/bin/`, so
   it keeps working even if you delete this clone,
4. adds that directory to your `PATH` itself, appending one marked,
   idempotent line to `~/.zshrc`/`~/.bashrc` (whichever matches `$SHELL`) if
   it isn't on `PATH` already.

Restart Kiro, or reload its window, afterward so it picks up the new global
skill — that one's on Kiro, there's no API to do it for you. Open a new
shell (or `source` the rc file it printed) and `agentic-eng
init|update|version|rollback` work as bare commands from any directory —
no manual editing required.

From here, `cd` into whichever repo you actually want set up and run
`agentic-eng init`. That installs the toolkit (a no-op if `install.sh`
already did it), indexes the repo, and turns on automatic refresh after
commits/merges. If you also want this repo publishing a versioned baseline
to Azure Artifacts after every merge, pass `--ci-feed <Project/Feed>`;
otherwise it's skipped and you can turn it on later the same way.

> **Known gap today:** this repo has no `vX.Y.Z` tags yet. Until a
> maintainer creates and pushes the first one (`git tag -a v1.0.0 <commit>
> && git push origin v1.0.0`), `agentic-eng install`/`update` will correctly
> fail with "no approved release tags found yet" rather than silently
> installing an arbitrary branch. This is intentional — see
> `docs/TROUBLESHOOTING.md`.

## Cutting a release (maintainers)

`agentic-eng init|update` install the highest `vX.Y.Z` tag, so a release is
a tag. Tags are created by the shared gitflow finish template
(`gitflow/finish-branch-template.yml` in `ado-pipeline-templates`), the same
one other NUCLEUS repos run after their production deploy. Branch policies
block running `git flow finish` locally.

This repo calls it from `.azure-pipelines/deploy.yaml`:

1. Create a release branch from `develop` named `release/vX.Y.Z`, for
   example `release/v1.0.2`. The leading `v` is required. The finish
   template doesn't set a tag prefix, so the tag is named exactly like the
   branch version, and `agentic-eng` only installs `vX.Y.Z` tags.
2. Pushing the branch triggers the pipeline. The `Deploy_prod` stage checks
   that the version is `vX.Y.Z`, that the tag doesn't exist yet and is
   higher than the latest one, and that every `scripts/*smoke-test.sh`
   passes.
3. The gitflow finish stage then waits for a manual approval (it times out
   after one hour; rerun the stage if it does). After approval it merges to
   `main`, creates and pushes the tag, merges back to `develop` and deletes
   the release branch.

Hotfixes work the same way with a `hotfix/vX.Y.Z` branch cut from `main`.

The pipeline needs one-time setup in Azure DevOps: create a pipeline from
the existing YAML file `/.azure-pipelines/deploy.yaml`.

Deleting a wrong tag is manual: `git push origin --delete vX.Y.Z`.

## Day-to-day commands

The two that matter:

```sh
agentic-eng init                               # once per machine, once per repo (idempotent, safe to re-run)
agentic-eng init --ci-feed <Project/Feed>       # same, and also wire up this repo's publish pipeline
agentic-eng update                              # keep the toolkit and this repo's setup current; never asks anything new
```

Doing actual work with a skill, from a terminal instead of Kiro's chat:

```sh
agentic-eng plan gather  <id-or-url> [--repo <path>] [--consumer-repo <path>] [--symbol <name>]...
agentic-eng plan record  <id-or-url> [--repo <path>] [--consumer-repo <path>] --content-file <path>
agentic-eng plan approve <id-or-url> [--repo <path>] [--consumer-repo <path>]
agentic-eng plan reject  <id-or-url> [--repo <path>] [--consumer-repo <path>]
agentic-eng plan show    <id-or-url> [--repo <path>] [--consumer-repo <path>]
agentic-eng plan list    [--repo <path>]
```

`--repo` defaults to the current directory's enclosing git repository when
omitted. `--consumer-repo` is only for a verified provider/consumer
dependency across two repositories (PBI 298238); it's never auto-detected,
since naming the second repository is a deliberate choice, not something to
guess from the current directory. This is `solution-planning`'s whole
command surface, reachable this way specifically so a plan can be driven
from a terminal without needing Kiro's chat at all. `work-status` is the
other skill with its own subcommand, `agentic-eng whereis`, below.

Where is a work item in the delivery flow (Sandbox, Dev, Test, Stage, Prod)?
Read-only; needs `az login` and the `azure-devops` extension:

```sh
agentic-eng whereis <work-item-id-or-url> [--org <url>] [--project <name>] [--raw]
```

It follows the work item's linked pull request(s) to the `<repo>-build` and
`<repo>-release` pipelines and checks whether the PR's merge commit is in
each run (so it assumes that pipeline naming; `--build-suffix` and
`--release-suffix` change it). Org and project default to
`az devops configure -l`. It takes 30 to 90 seconds. Sandbox is often
reported as unknown for a merged PR, because Azure DevOps usually drops PR
builds after the PR completes. A change cherry-picked straight onto a
release branch has a different commit and isn't detected. `--raw` prints
`key:value` lines for scripts.

Work on one ready work item, from intake through an approved plan,
implementation, acceptance verification, and a PR. One command, safe to
say again any time ("work on PBI 12345"); it picks up wherever it left
off:

```sh
agentic-eng work <id-or-url> [--repo <path>] [--consumer-repo <path>] [--org <url>] [--rubric <path>] [--max-retries <n>]
```

Stages, fixed order: `intake`, `context`, `planning`, `implementation`,
`acceptance-verification`, `pr-creation`. The first three are derived from
`solution-planning`'s own plan record (via `agentic-eng plan`, never a
second call to `work-intake`/`repository-context`); the other three have no
engine of their own, acceptance verification and PR creation are future
capabilities owned by other Features, so the agent performs or attempts
each directly and reports the real outcome, including `unavailable` for a
capability not installed yet, rather than a faked success. `--max-retries`
(default 3) bounds retries per stage; a stage that exhausts it becomes
`blocked` until a deliberate reset. Every call after the first re-checks
the repository's actual Git history against the commit recorded for
`implementation` before trusting it as still done, so saying "work on it"
again after an interruption never repeats finished work or opens a
duplicate PR. The engineer never drives individual stages by hand; the
agent loops through them on its own, stopping only for the plan-approval
gate or a genuine blocker.

The lower-level primitives `work` is built from exist for recovery and
inspection, not day-to-day use:

```sh
agentic-eng deliver begin       <id-or-url> [--repo <path>] [--consumer-repo <path>] [--org <url>] [--rubric <path>] [--max-retries <n>]
agentic-eng deliver status      <id-or-url> [--repo <path>] [--consumer-repo <path>] [--raw]
agentic-eng deliver advance     <id-or-url> [--repo <path>] [--consumer-repo <path>] --stage <name> --outcome <success|failure|unavailable> [--reason <text>] [--evidence-file <path>] [--criterion "<n>=<verified|failed|unavailable>"]... [--pr-url <url>] [--force]
agentic-eng deliver resume      <id-or-url> [--repo <path>] [--consumer-repo <path>]
agentic-eng deliver reset-stage <id-or-url> [--repo <path>] [--consumer-repo <path>] --stage <name>
agentic-eng deliver list        [--repo <path>]
```

Recovery commands, not part of normal use:

```sh
agentic-eng version     # show installed version, and latest available if reachable
agentic-eng rollback    # restore the previously installed release (works offline)
agentic-eng uninstall   # remove everything agentic-eng has installed
```

Nothing here runs automatically — no background checks, no cron, no Kiro
hook. You decide when to run `update`, and every engineer can be on a
different installed version with no coordination required.

## Verify

Run the automated smoke test. It's fully offline (builds its own throwaway
git fixtures instead of touching the real GitHub remote) and never touches
your real `~/.kiro`:

```sh
./scripts/smoke-test.sh
./scripts/repo-context-smoke-test.sh
./scripts/work-intake-smoke-test.sh
./scripts/solution-planning-smoke-test.sh
./scripts/work-status-smoke-test.sh
./scripts/pbi-delivery-smoke-test.sh
```

The first confirms: install, idempotent re-install, version reporting (both
reachable and simulated-offline), a normal update, a *rejected* update
(invalid release, prior install stays usable), rollback (including fully
offline), uninstall, the `install.sh` bootstrap path, and a clean failure
when the release source is unreachable.

The second exercises `repository-context`'s `repo-context.sh` directly
(no install needed): correct file:line evidence on a fresh index, an
uncommitted/staged edit visible without a reindex, revision drift flagged
without an unnecessary rebuild, a missing or corrupted cache recovering via
a bounded rebuild, a forced direct-source fallback clearly labeled as such,
the file-count and timeout bounds on rebuilding, and a clean failure outside
a git repository. It passes meaningfully whether or not Universal Ctags is
actually installed on the machine running it, since it branches on which
indexer `repo-context.sh` itself reports using. It also exercises the
cross-repository `relate`/`relate-status` commands: a real provider/consumer
dependency found with evidence on both sides, an unsupported relationship
reported as unknown rather than invented, a missing relationship record
reported as such, and the stored record going stale — then being correctly
updated — once the consumer repo removes the call site. It also exercises
Git lifecycle integration: installing the `post-commit`/`post-merge`/
`post-checkout` hooks and a read-only status check agreeing with it,
reinstalling never duplicating the managed block, coexisting with a
pre-existing hook (preserving its content and confirming it still actually
runs), a real commit staying fast with the hook installed, `refresh-async`
never failing even against a non-Git path, a committed symbol move being
picked up automatically by the installed hook with nobody running
`rebuild` by hand, and `refresh` correctly no-op'ing when the cache is
already current. It also exercises `fetch-baseline`: adopting a verified,
matching published artifact as the local cache and immediately returning
`confidence=confirmed` lookups from it; skipping adoption when the local
cache is already current rather than discarding a good index; rejecting
(and never touching the local cache for) an artifact published for a
different repository, a corrupted one, and one with a mismatched schema
version; reporting a specific, actionable reason rather than failing
opaquely when nothing is retrievable at all; an uncommitted local change
still surfacing on top of an adopted baseline, never hidden by it; and
the whole thing working with zero flags, auto-detecting the feed,
package, and organization straight from a repository's own committed
pipeline and `origin` remote.

The third exercises `work-intake`'s `work-intake.sh` directly (no install
needed), against a fake `az` CLI backed by flat-file fixtures rather than
a live Azure DevOps connection: a real PBI, Bug, and Task each assessed
through the same shared retrieval-and-reporting path and recognized as
their own type; type-specific missing/empty fields reported as findings
(a Bug's missing Environment field, a Task's empty Description); a
linked item reported accessible with real evidence when it resolves, and
explicitly flagged (with Azure DevOps's own error text, never a
fabricated reason) when it doesn't; an unsupported work item type
reported as such rather than evaluated against a guessed-at rubric; a
relation-backed criterion (e.g. a Task's Prerequisites) with zero
matching links reported as `missing` without a fabricated finding, since
having no prerequisites can be entirely legitimate; `show` reporting the
same facts as `assess` but never a finding judgment; a pasted work item
URL (both the on-prem Azure DevOps Server form and the `dev.azure.com`
cloud form) resolving its organization and id with no `--org` flag
needed; HTML field content sanitized to plain text; the Azure CLI
missing entirely, and its `azure-devops` extension missing both when it
can and can't be added automatically, each reported with a specific,
actionable reason; a static check that the script contains no
work-item write/update/create/delete call anywhere; and, for QA Effort
(PBI 297924): a positive value with non-Gherkin Acceptance Criteria
text flagged with a suggested Given/When/Then example, the same text
left unflagged once it already has that structure, a zero value never
imposing the check at all, a non-numeric value classified as invalid
rather than silently treated as zero, a value absent from the item
classified as missing for the same reason, and the bundled default
rubric (QA Effort not yet mapped to a real field) reporting that plainly
rather than guessing one.

The fourth exercises `solution-planning`'s `solution-plan.sh` directly (no
install needed), against the same fake `az` CLI and fake Universal Ctags
fixtures rather than live Azure DevOps or a real indexer, and deliberately
against the real `work-intake.sh`/`repo-context.sh` scripts rather than a
second mock layer on top of them: a full gather-record-approve-show cycle
ending in `executable=yes`; a symbol lookup returning a real `confirmed`
result from the fixture repository; a rejected plan staying
`executable=no` even when nothing else changed; a never-recorded
item/repository pair reported as `not_found`; drift in the item's
requirement text, its state, and the repository's commit each detected and
reported individually rather than collapsed into one flag; recovering
`executable=yes` after drift by recording and approving again; recording a
revised narrative always resetting status back to pending even over a
prior approval; `list` enumerating known records with their real status; a
non-existent work item's `item:status=unavailable` relayed verbatim with
the plan store left untouched; a missing or empty `--content-file`
refused; `approve`/`reject` both succeeding with neither the fake `az` nor
the fake indexer anywhere on `PATH`, proving they make no such call at
all; sibling auto-discovery working from a copied `~/.kiro/skills/`-shaped
tree, and reported with a specific, actionable reason when a sibling
script is missing and no override is given; explicit
`--work-intake-script`/`--repo-context-script` overrides working with no
sibling present at all; and a static check that the script contains no
direct `az`/`ctags` invocation anywhere. It also exercises `--consumer-repo`
(PBI 298238): a verified provider/consumer relationship reported with
evidence on both sides; an absent symbol reported as `unknown` without
failing the command; a bad or self-referential `--consumer-repo` rejected
with a specific reason before any relationship check runs; a single-repo
and a cross-repo plan for the same item and provider stored as two
distinct records; `approve`/`reject --consumer-repo` still succeeding with
neither the fake `az` nor the fake indexer on `PATH`; drift isolated to the
consumer repository alone reported as such; and a full cross-repo cycle
reaching `executable=yes`.

The fifth exercises `work-status`'s `work-status.sh` and `agentic-eng
whereis` against a fake `az` serving a JSON fixture (no live Azure DevOps):
a PBI in a develop build and a release run (Test deployed, Stage
in-progress, Prod pending); a PBI merged to develop but missing from the
latest release, reported as not deployed with that release named; the
human-readable report versus `--raw` `key:value` output; a PBI with no
linked PR; an active PR; several linked PRs; a non-existent work item;
a missing `az login` (readable message and non-zero exit, versus
`item:status=unavailable` and exit 0 under `--raw`); a check that every
`az` call across all scenarios was a read; and `agentic-eng whereis`
failing clearly before the skill is installed, printing help without it,
and running the installed skill.

The sixth exercises `pbi-delivery`'s `deliver-pbi.sh` against the real
`solution-plan.sh` (and, through it, the real `work-intake.sh`/
`repo-context.sh`), using the same fake `az`/Universal Ctags fixtures, no
mock of `deliver-pbi.sh`'s own single subprocess call: `begin` deriving
intake/context/planning as complete from an approved, executable plan and
capturing the item's real Acceptance Criteria as individually tracked
criteria, exactly once; computing this delivery's one branch name, once,
from the item's own type and title (`feature/<id>-<slug>`, or
`bugfix/<id>-<slug>` for a Bug, punctuation stripped from the slug);
`implementation` refusing to record `success` before planning (engineer
approval) is complete, without `--force`, so code changes can never be
recorded as begun ahead of approval; `advance --stage implementation
--outcome success` recording the repository's actual HEAD and current
branch rather than trusting a claimed outcome, and refusing to record
success at all when the repository's current branch does not match that
computed branch name, without `--force`, so work can never be recorded as
landed somewhere other than its own delivery's branch;
`pr-creation` refusing to run ahead of a complete
acceptance-verification stage without `--force`; acceptance-verification
only reaching `complete` once every criterion is `verified`, and a single
`failed` criterion returning it to `pending` rather than reporting an
unqualified success; a second, different `--pr-url` refused without
`--force` and accepted with it; `resume` with nothing changed trusting
every already-`complete` stage; `resume` after a simulated interruption
(the recorded implementation commit reset away) cascading `implementation`,
`acceptance-verification`, and `pr-creation` to `stale` and pointing back
to `implementation`, never silently reusing or repeating the lost work; a
stage that exhausts `--max-retries` becoming `blocked` and refusing a
further `advance` until a deliberate `reset-stage`; an `unavailable`
outcome recorded honestly (never as a faked success) and surfaced in
overall readiness; a missing `solution-plan.sh` reported as `unavailable`
for intake/context/planning rather than a crash or a guessed pass; the
pending/in-progress/stale states for planning before any plan is recorded,
before it's approved, and after an approved plan has drifted; `list
--repo` filtering to the matching delivery record; `work` behaving exactly
like `begin` the first time and exactly like `resume` (including the
staleness cascade) every time after, so there is nothing for an engineer
to track or choose between; a static check that the script never
invokes `az`/`ctags` or `work-intake.sh`/`repo-context.sh` directly;
`implementation` refusing `success` while the repository is dirty
(uncommitted changes), without `--force`, and succeeding once the change
is actually committed; `auto_commit` defaulting to `no` and only
becoming `yes`, for the rest of that delivery, once `--commit` is passed
to `work`/`begin`; and `pr-creation` refusing `success` without
`--evidence-file`, refusing it again when that file's text does not
actually reference the originating work item, and succeeding once it
does.

Several things once listed here as unverified are now confirmed directly,
against the real thing, not a fixture or a simulation:

- `repo-context.sh`'s Universal Ctags invocation (`ctags -x -L <filelist>`)
  was run against a real Universal Ctags binary and returned correct,
  confirmed results.
- Kiro does discover and run this skill from plain conversational
  phrasing, no `/command` needed, once `agentic-eng init` has installed
  both the skill and the always-loaded steering file in that repo. The
  explicit `/repository-context <question>` form also works.
- The first-time-per-repository steering behavior (index if missing,
  install Git hooks if missing, offer to wire up CI publishing) was
  watched firing for real, unprompted, on a repo that had never been
  indexed before, exactly as designed.
- Answers grounded this way catch things a plain code search can't: real
  cross-file inconsistencies (a doc contradicting the actual code, a
  dependency-version mismatch, duplicated logic across two branches of
  the same function), not just symbol locations.

The README reflects all of this.

What neither script *can* confirm is that the real tag-based resolution
works against the real GitHub remote, since that requires the real remote,
which this repo's own dev environment doesn't have. Do this once, manually:

1. From a fresh clone, run `./install.sh`. Confirm `agentic-eng` lands on
   your PATH per the printed instructions.
2. Open two unrelated repositories in Kiro (not this one). In each, type
   `/repo-snapshot` in the chat and confirm it reports that repository's own
   branch/status/commits — proving one global install serves both, with no
   `.kiro/skills/` committed into either repo.
3. In one of those repositories, just ask a plain question (no `/command`
   needed, confirmed working this way): "where is `<some function>`
   defined?" or a broader one like "how are service clients typically
   structured?". Confirm it returns correct file:line evidence plus the
   repository's revision and dirty/stale/fallback flags. If Universal Ctags
   is installed, confirm at least one result is labeled
   `confidence=confirmed`; otherwise confirm it clearly reports
   `direct-source-fallback` rather than silently returning only inferred
   results.
4. Publish a second tag, run `agentic-eng update`, confirm it activates, then
   `agentic-eng rollback` and confirm it reverts.
5. With two unrelated real repositories where one actually calls a function
   defined in the other, type `/repository-context` and ask what consumes
   that function (naming both repos). Confirm it reports
   `rel:status=supported` with file:line evidence from both repositories.
   Ask the same question for a symbol that isn't really shared between
   them and confirm it reports `rel:status=unknown` rather than guessing a
   relationship.
6. In a real repository with Universal Ctags installed, run
   `repo-context.sh install-hooks` (or let the steering file do it the
   first time you work in that repo), confirm a result is
   `confidence=confirmed`, then rename or move a function and commit.
   Without running `rebuild` yourself, type `/repository-context` with the
   same symbol question again a moment later and confirm it reflects the
   new location, sourced from
   the index, not just the always-on diff overlay. If that repo already
   has its own Git hooks (Husky or otherwise), confirm they still run
   afterward too.
7. In a repository that already has `ci-setup` configured and at least
   one published baseline, with the Azure CLI installed and logged in,
   delete that repository's local cache (or just use a fresh clone) and
   run `repo-context.sh fetch-baseline "<repo-root>"` with no flags.
   Confirm it reports `fetch:status=adopted` and that a subsequent
   `status` reports `ctx:cache_source=published`. This is the one piece
   of the whole feature neither smoke test can exercise, since it's the
   actual network call to Azure Artifacts.
8. With the Azure CLI installed and logged in against a real Azure
   DevOps organization, pick one real Product Backlog Item/User Story,
   one real Bug, and one real Task you have access to and, for each, run
   `work-intake.sh assess <id-or-link>` directly from this skill's
   installed directory (an id plus `--org`, or just the item's own
   link). Confirm each reports
   `item:type_supported=yes` with the matching `item:canonical_type`, the
   item's real title/state/url, and a `CRITERION`/`FIELD-TEXT`/`FINDING`
   breakdown that actually reflects that item's real field content, not a
   fixture. If any of the three has a parent, predecessor, or related
   link, confirm it's reported with that linked item's real
   type/title/state. This is the one piece of the whole feature neither
   smoke test can exercise, since it's the actual network call to Azure
   DevOps's Work Item Tracking REST API.
9. Once a real QA Effort field is confirmed for your organization (PBI
   297924 leaves this unmapped by default; the bundled `rubric.conf`
   ships `QA_EFFORT_FIELD|Product Backlog Item|-`), point `--rubric` at
   a copy with that field filled in and, against one real Product
   Backlog Item with a positive QA Effort set and non-Gherkin
   Acceptance Criteria text, confirm `work-intake.sh assess` reports
   `item:qa_effort_status=positive` with the real value, `gherkin=no` on
   the Acceptance Criteria `CRITERION` line, and a matching
   `untestable-gherkin` finding with a suggested example. This can only
   be exercised against a real field mapping, never the bundled default.
10. With the Azure CLI installed and logged in, pick one real, ready work
    item and one real repository, run `solution-plan.sh gather`, compose a
    narrative from its output, `record` it, `approve` it, and confirm
    `show` reports `plan:comparison=unchanged` and `plan:executable=yes`.
    Then make a real edit to that item's description in Azure DevOps and
    confirm `show` now reports `plan:comparison=changed` with
    `plan:changed_requirement_text=yes`. This is the one piece of the
    whole feature neither smoke test can exercise, since it's the actual
    network calls to Azure DevOps and the real work item being edited.
11. With two real repositories where one actually calls a function defined
    in the other (the same pair used for step 5's `relate` check works),
    run `solution-plan.sh gather` with `--consumer-repo` and the real
    symbol name, confirm `rel:status=supported` with evidence on both
    sides, then `record`/`approve` and confirm `show --consumer-repo`
    reports `plan:executable=yes`. Make a real commit in the consumer
    repository only and confirm `show` now reports
    `plan:changed_consumer_repo_head=yes` with `plan:changed_repo_head=no`.

## Uninstall

```sh
agentic-eng uninstall
```

Removes exactly what was recorded in
`~/.kiro/.um-agentic-engineering/install-manifest.txt`, the generated
version-status steering file, and the tool's entire state directory
(`~/.kiro/.um-agentic-engineering/`, including the self-installed `bin/`
copy) — nothing else in `~/.kiro/` is touched.
