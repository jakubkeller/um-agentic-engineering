# AGENTS.md

This file provides guidance to AI agents (Claude Code, Kiro, and others that
read this file) when working with code in this repository.

## What this repo is

A shared [Kiro](https://kiro.dev) toolkit: skills and steering that install once per workstation (via `agentic-eng`) and are then available from every repository on that machine, without being copied into those repositories. This repo is bash throughout; nothing here is compiled or built.

## Commands

No build step. No configured linter; syntax-check any shell script you touch with `bash -n <path>` before considering it done, that's the closest thing to a lint pass this repo has.

Tests are six smoke-test scripts, each fully offline and self-contained (throwaway git fixtures, a fake `az` CLI, a fake Universal Ctags, never the real `~/.kiro` or GitHub). None takes arguments or supports running a single scenario; each runs every scenario top to bottom.

```sh
./scripts/smoke-test.sh                    # agentic-eng itself: install/update/rollback/uninstall
./scripts/repo-context-smoke-test.sh       # repository-context skill's repo-context.sh
./scripts/work-intake-smoke-test.sh        # work-intake skill's work-intake.sh
./scripts/solution-planning-smoke-test.sh  # solution-planning skill's solution-plan.sh
./scripts/work-status-smoke-test.sh        # work-status skill's work-status.sh/.py
./scripts/pbi-delivery-smoke-test.sh       # pbi-delivery skill's deliver-pbi.sh
```

All six must pass before a release tag can be cut (`.azure-pipelines/deploy.yaml` gates on it); a change to a skill's script without its smoke test passing isn't done.

## Architecture

### Two-tier repo structure, and what that means for testing

`toolkit/` is the only thing that ever reaches an engineer's machine: `agentic-eng init`/`update` resolve the highest `vX.Y.Z` git tag and `git archive <tag> -- toolkit` it, then copy `skills/` into `~/.kiro/skills/` and `steering/` into `~/.kiro/steering/`. Everything else in this repo (`docs/`, `scripts/`, the `agentic-eng` CLI itself) is repo-owned project context and never installed. The practical consequence: editing a file under `toolkit/` has no effect on a real install until it's tagged and released, so the smoke tests deliberately bypass install and invoke each skill's companion script directly from the working tree (e.g. `toolkit/skills/repository-context/repo-context.sh`) to verify behavior without needing a release.

### Layered reuse: each skill-script calls only the one below it

`repo-context.sh` and `work-intake.sh` are the two retrieval primitives (Git/ctags-based codebase lookup; Azure DevOps work-item lookup). `solution-plan.sh` (solution-planning skill) calls those two for intake/context but never touches `az` or an indexer itself. `deliver-pbi.sh` (pbi-delivery skill) calls only `solution-plan.sh`, never `work-intake.sh`/`repo-context.sh` directly, since intake/context/planning are `solution-plan.sh`'s job. This no-duplicate-retrieval rule is enforced by static checks inside the smoke tests (grep assertions that a given script contains no literal `az`/`ctags` invocation, or no direct call to a lower-level script it shouldn't need). When extending any of these scripts, preserve this layering rather than adding a shortcut call to a lower primitive.

### `agentic-eng` CLI dispatch

A flat `case "$ACTION"` at the bottom of `agentic-eng` maps each top-level command to a `do_<name>` function defined earlier in the file. Most skills have no CLI entry point at all (reached only by asking Kiro in chat); `plan`, `whereis`, `deliver`/`work` are the three exceptions, each a `do_<name>` function that locates its skill's companion script under `$SKILLS_DIR/<skill>/<script>.sh` and dispatches subcommands to it. `plan_dispatch_with_repo` is a shared helper both `plan` and `deliver`/`work` use for auto-detecting `--repo` from the current directory's enclosing git repo when it isn't passed explicitly; reuse it rather than re-deriving that detection for a new terminal-reachable skill.

### Skill folder convention

Each skill is `toolkit/skills/<name>/SKILL.md` (YAML frontmatter `name:` + `description:`, then markdown instructions for Kiro). `name:` must match the folder name and `description:` must be non-empty, or `agentic-eng` rejects the whole release at install time rather than installing a broken skill silently. A skill's logic lives in prose alone only when it doesn't need to be independently testable (`repo-snapshot` is the only one like this); every other skill has a companion deterministic script alongside `SKILL.md` in the same folder (`repo-context.sh`, `work-intake.sh`, `solution-plan.sh`, `deliver-pbi.sh`, `work-status.sh`/`.py`), which is what each skill's smoke test actually exercises.

### State storage

Every skill-script that keeps state writes under `~/.kiro/.um-agentic-engineering/<kind>/<sha256-key>/` as flat `key: value` text files, never JSON, and never anything inside the repository being analyzed. The key is a SHA-256 digest of a canonical string (e.g. `org=<org>|id=<id>|repo_root=<root>`), so lookups are content-addressed rather than name-addressed. `AGENTIC_TOOLKIT_HOME` overrides the home-directory root this all lives under; it exists solely so the smoke tests can point at a disposable directory instead of a real `~/.kiro`, never set it for a real install.

### Confirmed vs. inferred, and `unknown` vs. guessed

A recurring convention across `repository-context`, `solution-planning`, and `pbi-delivery`: every piece of repository evidence is labeled `confidence=confirmed` (a verified definition, e.g. from a real ctags index) or `confidence=inferred` (a text match), and a relationship or fact that can't actually be confirmed is reported as `unknown`/`missing` rather than invented. Preserve this distinction in any new capability built on these skills; don't collapse it to a single boolean or silently guess when evidence is thin.

### Write boundaries

Five of the six skills are read-only against both Azure DevOps and the repositories they examine; their only writes anywhere are to their own local state directory above. `pbi-delivery` is the one exception, it drives real changes to a target repository (implementation, and eventually a PR), but only behind an engineer-approved plan, and its own script still only ever writes to its local delivery-record directory, never performing the repo write itself (that's the agent acting on the repo directly, which the script's `advance` subcommand then records).
