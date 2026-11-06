#!/usr/bin/env python3
"""Fuzzy-pick a branch of the current repo and go to its worktree space.

Lists local branches plus the origin branches with no local copy, most recently
committed first. Picking one focuses the space that already holds its
worktree. Otherwise it mounts the branch with `sdf worktree mount` (which also
copies the .gitignored files), opens that worktree as a Herdr space and nests it
directly under the repo's main space (ragnarok, for ragnarok branches).

The branch's postCheckoutCommand is not run, so a fresh mount still needs its
bootstrap (`just setup init` in ragnarok) before the stack runs.

Bound from config.toml as the prefix+b popup.
Herdr provides HERDR_ACTIVE_PANE_CWD for the pane the chord was pressed in.
"""

import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.realpath(__file__))


def pause():
    try:
        input("\npress enter to close ")
    except EOFError:
        pass


def fail(message):
    print(message, file=sys.stderr)
    pause()
    sys.exit(1)


def git(*args, cwd):
    result = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        fail(f"git {' '.join(args)}: {result.stderr.strip()}")
    return result.stdout


def herdr(*args):
    result = subprocess.run(["herdr", *args], capture_output=True, text=True)
    # Herdr can report an API error as JSON with a zero exit status.
    if result.returncode != 0 or '"error"' in result.stdout:
        fail(f"herdr {' '.join(args)}: {(result.stderr or result.stdout).strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else {}


def worktrees(main):
    """branch -> checkout path, for every worktree of the repo (main included)."""
    found, path = {}, None
    for line in git("worktree", "list", "--porcelain", cwd=main).splitlines():
        if line.startswith("worktree "):
            path = line.removeprefix("worktree ")
        elif line.startswith("branch refs/heads/"):
            found[line.removeprefix("branch refs/heads/")] = path
    return found


def open_spaces():
    """realpath -> workspace id, for every path a space is rooted at or has a pane in."""
    snap = herdr("api", "snapshot")["result"]["snapshot"]
    spaces = {}
    # Sidebar order, so a path open in several spaces resolves to the topmost one.
    for workspace in snap.get("workspaces", []):
        checkout = (workspace.get("worktree") or {}).get("checkout_path")
        if checkout:
            spaces.setdefault(os.path.realpath(checkout), workspace["workspace_id"])
    for pane in snap.get("panes", []):
        if pane.get("cwd"):
            spaces.setdefault(os.path.realpath(pane["cwd"]), pane["workspace_id"])
    return spaces


def branches(main):
    """(branch, when, author) rows: local first, then origin-only, newest commit first."""
    rows = git(
        "for-each-ref", "--sort=-committerdate",
        "--format=%(refname)%09%(committerdate:relative)%09%(authorname)",
        "refs/heads", "refs/remotes/origin",
        cwd=main,
    )
    seen, out = set(), []
    for row in rows.splitlines():
        ref, when, author = row.split("\t")
        if ref.startswith("refs/heads/"):
            name, remote = ref.removeprefix("refs/heads/"), False
        else:
            name, remote = ref.removeprefix("refs/remotes/origin/"), True
        # origin/HEAD is an alias, and gh-readonly-queue/* are GitHub merge-queue
        # refs that come and go on their own.
        if name == "HEAD" or name.startswith("gh-readonly-queue/"):
            continue
        out.append((name, remote, when, author))
    # A branch that exists locally is listed once, as the local one, even when
    # origin's copy sorts first.
    local = {name for name, remote, *_ in out if not remote}
    for name, remote, when, author in out:
        if (remote and name in local) or name in seen:
            continue
        seen.add(name)
        yield name, remote, when, author


def pick(main, trees, spaces):
    rows = []
    for name, remote, when, author in branches(main):
        path = trees.get(name)
        if path and os.path.realpath(path) in spaces:
            mark = "open"
        elif path:
            mark = "worktree"
        elif remote:
            mark = "origin"
        else:
            mark = "local"
        rows.append((name, mark, when, author))
    if not rows:
        fail(f"no branches in {main}")

    # Padded columns for display; the first tab field is the bare branch name,
    # hidden from view and handed back on selection.
    width = min(max(len(name) for name, *_ in rows), 60)
    lines = [f"{name}\t{name:<{width}}  {mark:<8}  {when:<16}  {author}"
             for name, mark, when, author in rows]
    result = subprocess.run(
        ["fzf", "--height=100%", "--reverse", "--delimiter=\t", "--with-nth=2",
         "--prompt=branch > ",
         f"--header={os.path.basename(main)}: open = has a space, worktree = mounted, origin = remote only"],
        input="\n".join(lines), stdout=subprocess.PIPE, text=True,
    )
    return result.stdout.split("\t", 1)[0].strip()


def open_worktree(main, path, branch):
    opened = herdr("worktree", "open", "--cwd", main, "--path", path, "--label", branch, "--focus")
    workspace = opened.get("result", {}).get("root_pane", {}).get("workspace_id")
    # worktree open appends to the end of the sidebar, so put the space where it
    # belongs: directly under the repo. Best effort, since a misplaced space is
    # cosmetic and prefix+alt+shift+r sweeps the rest.
    if workspace:
        subprocess.run(
            [sys.executable, os.path.join(HERE, "herdr-nest-workspace.py"), workspace, main],
            capture_output=True,
        )


def main():
    for tool in ("git", "herdr", "fzf", "sdf"):
        if not shutil.which(tool):
            fail(f"{tool} is not on PATH")

    repo = os.environ.get("HERDR_ACTIVE_PANE_CWD") or os.getcwd()
    if subprocess.run(["git", "rev-parse", "--is-inside-work-tree"], cwd=repo,
                      capture_output=True).returncode != 0:
        fail(f"Not inside a Git work tree: {repo}")

    # Anchor on the main checkout: Herdr rejects worktree actions sourced from a
    # linked worktree ("linked_worktree_source"), and sdf names the new folder
    # after the directory it runs in.
    common = git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=repo).strip()
    main_path = os.path.dirname(common)

    print("fetching origin... ", end="", flush=True)
    if subprocess.run(["git", "fetch", "--quiet", "--prune"], cwd=main_path,
                      capture_output=True).returncode != 0:
        print("(fetch failed, using cached refs)", end="")
    print()

    trees = worktrees(main_path)
    spaces = open_spaces()
    branch = pick(main_path, trees, spaces)
    if not branch:
        return

    path = trees.get(branch)
    if path and os.path.realpath(path) in spaces:
        herdr("workspace", "focus", spaces[os.path.realpath(path)])
        return

    if path and os.path.realpath(path) == os.path.realpath(main_path):
        # Checked out in the main checkout, but no space is open on it.
        herdr("workspace", "create", "--cwd", main_path, "--label", os.path.basename(main_path), "--focus")
        return

    if not path:
        print(f"sdf worktree mount {branch}")
        # A remote-only branch gets a local tracking branch from git worktree
        # add's DWIM, which sdf mount runs underneath.
        result = subprocess.run(["sdf", "worktree", "mount", branch, "--cd"],
                                cwd=main_path, capture_output=True, text=True)
        lines = result.stdout.strip().splitlines()
        path = lines[-1] if lines else ""
        if result.returncode != 0 or not os.path.isdir(path):
            fail(f"sdf worktree mount {branch} failed: {(result.stderr or result.stdout).strip()}")

    print(f"opening {path}")
    open_worktree(main_path, path, branch)


if __name__ == "__main__":
    main()
