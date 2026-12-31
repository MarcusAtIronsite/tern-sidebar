#!/usr/bin/env python3
"""Puts what a chat is working on in the main checkout, to run it there, and puts that back after.

window.luau runs this with one JSON argument: {"top": the main checkout, "state": what
an earlier run returned, and one of "dir" (a chat's own checkout), "branch", "pr" with its "head"
branch, or "back", with a branch as "to" to go there instead}. It prints {"error"} or {"state": {top, on, was}, "name", "changed", "packages"}.

Git allows a branch in one checkout only, so when a worktree has it the main one gets its commit
without the branch. Changes that aren't committed yet come along as a commit on no branch. It never
forces: anything that could lose work stops it.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

GIT = "/usr/bin/git"
ENV = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "PATH": "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "/usr/bin:/bin")}


class Stop(Exception):
    pass


def git(folder, *args, env=None, check=True):
    done = subprocess.run([GIT, "-C", folder, *args], capture_output=True, text=True, env={**ENV, **(env or {})})
    if done.returncode != 0:
        if not check:
            return None
        lines = [line for line in done.stderr.strip().splitlines() if line.strip()]
        raise Stop("\n".join(lines[:4]) or "git " + args[0] + " failed")
    return done.stdout.strip()


def works(folder, *args):
    return git(folder, *args, check=False) is not None


def worktrees(folder):
    """The checkouts of a repo, the main one first: [folder, branch or None]."""
    found = []
    for line in git(folder, "worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            found.append([line[9:], None])
        elif line == "bare":
            found[-1][0] = None
        elif line.startswith("branch refs/heads/"):
            found[-1][1] = line[18:]
    return found


def at(folder):
    """The branch a checkout is on, or else its commit."""
    return git(folder, "symbolic-ref", "--short", "-q", "HEAD", check=False) or git(folder, "rev-parse", "HEAD")


def snapshot(folder):
    """A checkout's commit, with its uncommitted changes on top if it has any, and how many files."""
    head = git(folder, "rev-parse", "HEAD")
    changed = len(git(folder, "status", "--porcelain", "--untracked-files=all").splitlines())
    if not changed:
        return head, 0
    if git(folder, "ls-files", "--unmerged"):
        raise Stop("The chat's checkout has merge conflicts to resolve first.")
    # In an index of its own, so what is staged there stays as it is.
    with tempfile.TemporaryDirectory() as temp:
        env = {"GIT_INDEX_FILE": os.path.join(temp, "index")}
        # A copy, which knows what hasn't changed; an empty one would read every file.
        shutil.copy2(git(folder, "rev-parse", "--path-format=absolute", "--git-path", "index"), env["GIT_INDEX_FILE"])
        git(folder, "add", "--all", ":/", env=env)
        tree = git(folder, "write-tree", env=env)
    # The parent's date, so the same changes make the same commit.
    date = git(folder, "show", "-s", "--format=%cI", head)
    env = {"GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date}
    message = "Uncommitted changes of " + os.path.basename(folder) + ", to test"
    return git(folder, "commit-tree", tree, "-p", head, "-m", message, env=env), changed


def of_branch(top, branch):
    """(commit, changed files, whether no checkout has it) of a local branch, or None."""
    for folder, its in worktrees(top):
        if its == branch and folder:
            if folder == top:
                return git(top, "rev-parse", "HEAD"), 0, True
            return (*snapshot(folder), False)
    commit = git(top, "rev-parse", "-q", "--verify", "refs/heads/" + branch, check=False)
    return (commit, 0, True) if commit else None


def of_pr(top, number, head):
    ours = of_branch(top, head) if head else None
    ref = "refs/pull/%d/head" % number
    line = git(top, "ls-remote", "origin", ref, check=False)
    theirs = line.split()[0] if line else None
    if theirs and not works(top, "cat-file", "-e", theirs + "^{commit}"):
        if not works(top, "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "origin", ref):
            theirs = None
    if ours and not (theirs and theirs != ours[0] and works(top, "merge-base", "--is-ancestor", ours[0], theirs)):
        return ours
    if not theirs:
        raise Stop("Couldn't get it from GitHub.")
    return theirs, 0, False


def check_safe(top, now, state):
    if git(top, "status", "--porcelain", "--untracked-files=no"):
        raise Stop("It has uncommitted changes. Commit or stash them first.")
    detached = git(top, "symbolic-ref", "-q", "HEAD", check=False) is None
    if detached and now != (state or {}).get("on"):
        if not git(top, "for-each-ref", "--count=1", "--contains", now):
            raise Stop("It has commits that are on no branch. Give them one first.")


def run(ask):
    top = git(ask["top"], "rev-parse", "--show-toplevel")
    now, state = at(top), ask.get("state")
    ours = state is not None and state["on"] == now
    check_safe(top, now, state)
    changed, branch = 0, None
    if ask.get("to"):
        name = target = branch = ask["to"]
        if not works(top, "show-ref", "--verify", "--quiet", "refs/heads/" + branch):
            raise Stop("It has no branch " + branch + ". The settings name it.")
    elif ask.get("back"):
        if not ours:
            raise Stop("It was switched to something else since.")
        name = target = state["was"]
        if works(top, "show-ref", "--verify", "--quiet", "refs/heads/" + target):
            branch = target
    elif ask.get("dir"):
        folder = ask["dir"]
        target, changed = snapshot(folder)
        name = git(folder, "symbolic-ref", "--short", "-q", "HEAD", check=False) or os.path.basename(folder)
        if not works(top, "cat-file", "-e", target + "^{commit}"): # another clone
            git(top, "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", folder, target)
    else:
        name = ask.get("branch") or ask.get("head") or "#%d" % ask["pr"]
        found = of_pr(top, ask["pr"], ask.get("head")) if ask.get("pr") else of_branch(top, name)
        if not found:
            raise Stop("There is no branch " + name + " any more.")
        target, changed, free = found
        branch = name if free else None
    before = git(top, "rev-parse", "HEAD")
    if branch:
        git(top, "switch", "--quiet", "--no-guess", branch)
    else:
        git(top, "switch", "--quiet", "--detach", target)
    locks = git(top, "diff", "--name-only", before, "HEAD", "--", ":(glob)**/package-lock.json", ":(glob)**/uv.lock")
    after = at(top)
    was = state["was"] if ours else now
    back = ask.get("back") or after == was
    return {
        "top": top, "name": name if branch or not ask.get("back") else name[:10],
        "changed": changed, "packages": bool(locks), "same": before == git(top, "rev-parse", "HEAD") and now == after,
        "state": None if back else {"top": top, "on": after, "was": was},
    }


if __name__ == "__main__":
    try:
        answer = run(json.loads(sys.argv[1]))
    except Stop as why:
        answer = {"error": str(why)}
    print(json.dumps(answer))
