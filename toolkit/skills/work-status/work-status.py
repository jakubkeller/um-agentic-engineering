#!/usr/bin/env python3
"""work-status: trace one Azure DevOps work item (PBI/Bug/Task) through
linked PR -> Sandbox -> Dev -> Test -> Stage -> Prod and print where it is.

Read-only: only `az boards work-item show`, `az repos pr show`,
`az pipelines list/runs list`, `az rest --method get`. Never writes to ADO.

Conventions this relies on (see SKILL.md):
  * <repo>-build   pipeline: PR builds deploy Sandbox; CI builds of
                   `develop` deploy Dev.
  * <repo>-release pipeline: manual run on a release/* (or hotfix/*)
                   branch, with stages for test, stage and prod.
  * A change is "in" a build/release run when the PR's merge commit is an
    ancestor of (or equal to) that run's sourceVersion. Checked through
    ADO's own commit-diff API (no local clone needed), which also works for
    squash merges.

Output is a short human-readable report by default; `--raw` prints
`key:value` lines (same style as the other toolkit skills) for Kiro and
scripts.
"""
import argparse
import json
import re
import subprocess
import sys
import urllib.parse

ADO_RESOURCE = "499b84ac-1321-427f-aa17-267ca6975798"
ENVS = ("test", "stage", "prod")


class AzError(Exception):
    pass


def az(args, ctx, as_json=True):
    cmd = ["az"] + args + ["--only-show-errors"]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode != 0:
        lines = [l for l in (p.stderr or p.stdout).strip().splitlines()
                 if l.strip() and not l.startswith(("Read more", "https://aka.ms"))]
        raise AzError(" ".join(lines) or "az failed")
    if not as_json:
        return p.stdout.strip()
    return json.loads(p.stdout) if p.stdout.strip() else None


def org_args(ctx, project=True):
    a = ["--detect", "false"]
    if ctx["org"]:
        a += ["--org", ctx["org"]]
    if project and ctx["project"]:
        a += ["--project", ctx["project"]]
    return a


def resolve_defaults(ctx):
    out = subprocess.run(["az", "devops", "configure", "-l"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        m = re.match(r"\s*(organization|project)\s*=\s*(\S+)", line)
        key = {"organization": "org", "project": "project"}.get(m.group(1)) if m else None
        if key and not ctx[key]:
            ctx[key] = m.group(2)
    ctx["org"] = (ctx["org"] or "").rstrip("/")


def parse_ref(ref, ctx):
    m = re.search(r"https?://[^/]+/(?:tfs/)?([^/]+)/([^/]+)/_workitems/edit/(\d+)", ref)
    if m:
        host = re.match(r"(https?://[^/]+)", ref).group(1)
        if "dev.azure.com" in host:
            ctx["org"] = ctx["org"] or f"{host}/{m.group(1)}"
        ctx["project"] = ctx["project"] or urllib.parse.unquote(m.group(2))
        return m.group(3)
    if ref.isdigit():
        return ref
    raise SystemExit("item:status=unavailable\nitem:reason=bad-reference")


def rest_get(path, ctx):
    url = f"{ctx['org']}/{ctx['project']}/_apis/{path}"
    return az(["rest", "--resource", ADO_RESOURCE, "--method", "get", "--url", url, "-o", "json"], ctx)


_contains_cache = {}


def contains(ctx, repo, commit, tip):
    """True if `commit` is an ancestor of (or equal to) `tip`."""
    if not commit or not tip:
        return None
    if commit == tip:
        return True
    key = (repo, commit, tip)
    if key not in _contains_cache:
        q = urllib.parse.urlencode({
            "api-version": "7.1", "baseVersion": commit, "targetVersion": tip,
            "baseVersionType": "commit", "targetVersionType": "commit"})
        try:
            d = rest_get(f"git/repositories/{urllib.parse.quote(repo)}/diffs/commits?{q}", ctx)
            _contains_cache[key] = d.get("commonCommit") == commit
        except AzError:
            _contains_cache[key] = None
    return _contains_cache[key]


def in_run(ctx, repo, merge, closed, run):
    """Is the merge commit in this run's source? Runs queued before the PR
    closed cannot contain it, so skip the API call for those."""
    qt = run.get("queueTime") or ""
    if closed and qt and qt[:19] < closed[:19]:
        return False
    return contains(ctx, repo, merge, run.get("sourceVersion"))


def pipeline_id(ctx, name):
    r = az(["pipelines", "list", "--name", name, "--query", "[?name=='%s'].id" % name, "-o", "json"] + org_args(ctx), ctx)
    return r[0] if r else None


def runs(ctx, pid, top, branch=None):
    a = ["pipelines", "runs", "list", "--pipeline-ids", str(pid), "--top", str(top),
         "--query-order", "FinishTimeDesc", "-o", "json"] + org_args(ctx)
    if branch:
        a += ["--branch", branch]
    return az(a, ctx) or []


def stage_results(ctx, run_id):
    d = rest_get(f"build/builds/{run_id}/timeline?api-version=7.1", ctx)
    out = {}
    for r in (d or {}).get("records", []):
        if r.get("type") != "Stage":
            continue
        ident = (r.get("identifier") or r.get("name") or "").lower()
        text = ident + " " + (r.get("name") or "").lower()
        for env in ENVS:
            if re.search(r"\b" + env + r"\b|_" + env + r"\b", text):
                out[env] = {"state": r.get("state"), "result": r.get("result"), "finish": r.get("finishTime")}
    return out


def classify(st):
    if not st:
        return "not-run"
    if st["state"] == "completed":
        return {"succeeded": "succeeded", "succeededWithIssues": "succeeded"}.get(st["result"], st["result"] or "unknown")
    if st["state"] == "inProgress":
        return "in-progress"
    if st["state"] == "pending":
        return "pending"  # queued, or waiting on an approval/check
    return "not-run"


def branch_name(ref):
    return (ref or "").replace("refs/heads/", "")


def env_row(env, status, **extra):
    row = {"env": env, "status": status}
    row.update({k: v for k, v in extra.items() if v not in (None, "")})
    return row


def release_rows(ctx, a, repo, merge, closed, rp):
    rel_runs = [r for r in runs(ctx, rp, a.top) if r["status"] in ("completed", "inProgress")]
    info = []
    # Timelines are one API call each, so fetch them only for runs that
    # contain the commit plus the newest few (for "latest release" context).
    for i, r in enumerate(rel_runs):
        inc = in_run(ctx, repo, merge, closed, r)
        st = stage_results(ctx, r["id"]) if (inc or i < 4) else {}
        info.append((r, st, inc))
    rows = []
    for env in ENVS:
        cand = [(r, st.get(env), inc) for r, st, inc in info if st.get(env)]
        ran = [x for x in cand if classify(x[1]) != "not-run"]
        ran.sort(key=lambda x: x[1].get("finish") or "9999", reverse=True)
        good = [x for x in ran if classify(x[1]) == "succeeded"]
        latest_ok = good[0] if good else None
        incl = [x for x in ran if x[2]]
        if latest_ok and latest_ok[2]:
            r, st, _ = latest_ok
            first = sorted([x for x in good if x[2]], key=lambda x: x[1].get("finish") or "")[0]
            rows.append(env_row(env, "deployed", run=r["id"], branch=branch_name(r["sourceBranch"]),
                                finished=st.get("finish"), first_run=first[0]["id"], first_finished=first[1].get("finish")))
        elif incl:
            r, st, _ = incl[0]
            state = classify(st)
            if state == "succeeded":
                rows.append(env_row(env, "deployed-earlier", run=r["id"], branch=branch_name(r["sourceBranch"]),
                                    finished=st.get("finish"),
                                    note="an earlier release had it; the newest successful one does not (rollback or older branch)"))
            else:
                rows.append(env_row(env, state, run=r["id"], branch=branch_name(r["sourceBranch"]),
                                    note="latest release run containing it is %s%s" % (
                                        state, " (queued, or waiting on an approval)" if state == "pending" else "")))
        elif latest_ok:
            r, st, _ = latest_ok
            rows.append(env_row(env, "not-deployed", latest_run=r["id"], branch=branch_name(r["sourceBranch"]),
                                latest_commit=r.get("sourceVersion"), finished=st.get("finish"),
                                reason="merge commit is not in the latest release"))
        else:
            rows.append(env_row(env, "not-deployed", reason="no successful release run seen"))
    return rows


def trace_pr(ctx, a, prid):
    try:
        pr = az(["repos", "pr", "show", "--id", prid, "-o", "json"] + org_args(ctx, project=False), ctx)
    except AzError as e:
        return {"id": prid, "status": "unavailable", "error": str(e), "envs": []}
    repo = pr["repository"]["name"]
    merge = (pr.get("lastMergeCommit") or {}).get("commitId")
    closed = pr.get("closedDate")
    out = {"id": prid, "repo": repo, "status": pr["status"], "source": pr["sourceRefName"],
           "target": pr["targetRefName"], "closed": closed, "merge_commit": merge,
           "title": pr["title"], "envs": []}
    envs = out["envs"]
    bp = pipeline_id(ctx, repo + a.build_suffix)
    rp = pipeline_id(ctx, repo + a.release_suffix)

    if bp:
        pr_runs = runs(ctx, bp, 50, branch=f"refs/pull/{prid}/merge")
        if pr_runs:
            r = pr_runs[0]
            envs.append(env_row("sandbox", "deployed" if r.get("result") == "succeeded" else (r.get("result") or r["status"]),
                                run=r["id"], build=r["buildNumber"], finished=r.get("finishTime")))
        else:
            envs.append(env_row("sandbox", "unknown", reason="no retained PR build (ADO keeps few or none after a PR completes)"))
    else:
        envs.append(env_row("sandbox", "unknown", reason=f"no pipeline named {repo}{a.build_suffix}"))

    if pr["status"] != "completed":
        for e in ("dev",) + ENVS:
            envs.append(env_row(e, "not-deployed", reason=f"PR is {pr['status']}"))
        return out

    if bp:
        ci = [r for r in runs(ctx, bp, a.top, branch=pr["targetRefName"]) if r.get("reason") != "pullRequest"]
        hits = [r for r in ci if in_run(ctx, repo, merge, closed, r)]
        ok = [r for r in hits if r.get("result") == "succeeded"]
        if ok:
            r = sorted(ok, key=lambda x: x.get("finishTime") or "")[0]
            envs.append(env_row("dev", "deployed", run=r["id"], build=r["buildNumber"], finished=r.get("finishTime"),
                                note="first successful build containing the commit"))
        elif hits:
            r = hits[0]
            envs.append(env_row("dev", r.get("result") or r["status"], run=r["id"], build=r["buildNumber"]))
        else:
            envs.append(env_row("dev", "not-found", reason="no recent build of the target branch contains the merge commit"))
    else:
        envs.append(env_row("dev", "unknown", reason=f"no pipeline named {repo}{a.build_suffix}"))

    if rp:
        envs.extend(release_rows(ctx, a, repo, merge, closed, rp))
    else:
        for e in ENVS:
            envs.append(env_row(e, "unknown", reason=f"no pipeline named {repo}{a.release_suffix}"))
    return out


def kv(**f):
    return " ".join(f"{k}={'' if v is None else str(v).replace(' ', '_')}" for k, v in f.items())


def render_raw(item, prs):
    print("item:status=ok")
    for k in ("id", "type", "title", "state"):
        print(f"item:{k}={item[k]}")
    print("item:linked_prs=" + (",".join(p["id"] for p in prs) if prs else "none"))
    for p in prs:
        print()
        if p["status"] == "unavailable":
            print(f"pr:id={p['id']} status=unavailable reason={p['error']}")
            continue
        print(kv(**{"pr:id": p["id"], "repo": p["repo"], "status": p["status"], "source": p["source"],
                    "target": p["target"], "closed": p["closed"], "merge_commit": p["merge_commit"]}))
        print(f"pr:title={p['title']}")
        for e in p["envs"]:
            e = dict(e)
            env, status = e.pop("env"), e.pop("status")
            print(kv(**{f"env:{env} status": status}, **e))


def short(ts):
    return (ts or "")[:10]


def human_env(e):
    s = e["status"]
    bits = []
    if s == "deployed":
        if e.get("build"):
            bits.append(f"build {e['build']}")
        if e.get("branch"):
            bits.append(f"run {e['run']} on {e['branch']}")
        elif e.get("run"):
            bits.append(f"run {e['run']}")
        bits.append(short(e.get("finished")))
        if e.get("first_run") and e["first_run"] != e.get("run"):
            bits.append(f"first shipped in run {e['first_run']} on {short(e.get('first_finished'))}")
    elif s == "not-deployed":
        if e.get("latest_run"):
            bits.append(f"latest in this env: run {e['latest_run']} on {e.get('branch')} ({short(e.get('finished'))}), does not contain it")
        elif e.get("reason"):
            bits.append(e["reason"])
    else:
        if e.get("run"):
            bits.append(f"run {e['run']}" + (f" on {e['branch']}" if e.get("branch") else ""))
        for k in ("reason", "note"):
            if e.get(k):
                bits.append(e[k])
    return "  ".join(b for b in bits if b)


def render_human(item, prs):
    print(f"{item['type']} {item['id']}: {item['title']}  [{item['state']}]")
    if not prs:
        print("No linked pull request, so there is no code to trace.")
        return
    for p in prs:
        print()
        if p["status"] == "unavailable":
            print(f"PR {p['id']}: could not be read ({p['error']})")
            continue
        when = f", {short(p['closed'])}" if p["status"] == "completed" else ""
        print(f"PR {p['id']} ({p['status']}{when}) {p['repo']} -> {branch_name(p['target'])}, merge commit {(p['merge_commit'] or '')[:8]}")
        for e in p["envs"]:
            print(f"  {e['env'].capitalize():<8} {e['status']:<17} {human_env(e)}".rstrip())
    print("\nNote: 'deployed' means the merge commit is in that run; a later PR may have reverted the change.")


def main():
    ap = argparse.ArgumentParser(prog="work-status")
    ap.add_argument("ref")
    ap.add_argument("--org")
    ap.add_argument("--project")
    ap.add_argument("--build-suffix", default="-build")
    ap.add_argument("--release-suffix", default="-release")
    ap.add_argument("--top", type=int, default=30, help="runs to inspect per pipeline")
    ap.add_argument("--raw", action="store_true", help="print key:value lines instead of a report")
    a = ap.parse_args()
    ctx = {"org": a.org, "project": a.project}
    wid = parse_ref(a.ref, ctx)
    resolve_defaults(ctx)

    def unavailable(reason, error=None):
        if a.raw:
            print(f"item:status=unavailable\nitem:reason={reason}" + (f"\nitem:error={error}" if error else ""))
            return 0
        fix = {"no-organization-or-project-given": "pass --org and --project, or run: az devops configure -d organization=<url> project=<name>"}.get(reason, "")
        print(f"Cannot check work item {wid}: {reason}" + (f" ({error})" if error else ""), file=sys.stderr)
        if fix:
            print(f"Fix: {fix}", file=sys.stderr)
        return 1

    if not ctx["org"] or not ctx["project"]:
        return unavailable("no-organization-or-project-given")
    try:
        wi = az(["boards", "work-item", "show", "--id", wid, "--expand", "relations", "-o", "json"] + org_args(ctx, project=False), ctx)
    except AzError as e:
        return unavailable("ado-request-failed", e)
    f = wi["fields"]
    item = {"id": wid, "type": f.get("System.WorkItemType"), "title": f.get("System.Title"), "state": f.get("System.State")}
    prids = []
    for r in wi.get("relations", []):
        if r.get("rel") == "ArtifactLink" and r.get("attributes", {}).get("name") == "Pull Request":
            prids.append(urllib.parse.unquote(r["url"].split("PullRequestId/")[1]).split("/")[-1])
    prs = [trace_pr(ctx, a, prid) for prid in prids]
    (render_raw if a.raw else render_human)(item, prs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
