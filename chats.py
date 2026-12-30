#!/usr/bin/env python3
"""Finds the pull requests and tickets each Claude chat worked on, from Claude Code's own files.

links.luau runs this with one PANE:PID:SESSION per chat; PID and SESSION (the last one known) may
be empty. It prints {"chats": {pane: {session, prs, tickets}}, "titles": {ticket: title}}. It only
reads the chats, and only what is new since the last time: what it found so far is kept in
~/Library/Caches/tern-sidebar.
"""
import glob
import json
import os
import re
import subprocess
import sys

CLAUDE = os.path.expanduser("~/.claude")
CACHE = os.path.expanduser("~/Library/Caches/tern-sidebar")
STATE = os.path.expanduser("~/Library/Application Support/Tern/daemon.state")
VERSION = 1  # another one reads every chat again

SESSION = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\Z")
TICKET = re.compile(r"[A-Z]+-\d+\Z")
ISSUE = re.compile(
    r'"id":"([0-9a-f-]{36})"(?:,"(?:type|updatedAt|url)":"[^"]*")*,'
    r'"title":"((?:[^"\\]|\\.)*)","identifier":"([A-Z]+-\d+)"'
)
# Linear tools that change a ticket. Reading one doesn't make it the chat's work.
EDITS = {"CreateIssue", "UpdateIssue", "PostComment"}


def running():
    """The chat of each running Claude, by process, and every process's children."""
    chats, children = {}, {}
    for path in glob.glob(CLAUDE + "/sessions/*.json"):
        try:
            with open(path) as f:
                entry = json.load(f)
            chats[int(entry["pid"])] = entry["sessionId"]
        except (OSError, ValueError, KeyError, TypeError):
            pass
    out = subprocess.run(["/bin/ps", "-axo", "pid=,ppid="], capture_output=True, text=True).stdout
    for line in out.splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    return chats, children


def sleeping():
    """The chat of each sleeping pane. Tern's state file has its id a little before its snapshot's name."""
    try:
        with open(STATE, "rb") as f:
            state = f.read()
    except OSError:
        return {}
    found, session = {}, None
    for m in re.finditer(rb"claude:([0-9a-f-]{36})|/hibernated/pane-(\d+)-", state):
        if m[1]:
            session = m[1].decode()
        else:
            if session:
                found[m[2].decode()] = session
            session = None
    return found


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(c.get("text") or "" for c in content or [] if isinstance(c, dict))


def read_line(line, seen):
    entry = json.loads(line)
    if entry.get("type") == "pr-link":
        repo, number = entry.get("prRepository"), entry.get("prNumber")
        if repo and number and "//github.com/" in entry.get("prUrl", "") and [repo, number] not in seen["prs"]:
            seen["prs"].append([repo, number])
        return
    content = (entry.get("message") or {}).get("content")
    for part in content if isinstance(content, list) else []:
        if part.get("type") == "tool_use":
            name = part["name"].split("__")
            if name[0] == "mcp" and name[-1] in EDITS and "linear" in part["name"].lower():
                target = part["input"].get("issue") or part["input"].get("target") or {}
                seen["pending"][part["id"]] = target.get("id", "") if isinstance(target, dict) else ""
        elif part.get("type") == "tool_result":
            text = text_of(part.get("content"))
            made = None
            for uuid, title, ticket in ISSUE.findall(text):
                seen["ids"][uuid] = made = ticket
                try:
                    seen["titles"][ticket] = json.loads('"' + title + '"')
                except ValueError:
                    pass
            target = seen["pending"].pop(part.get("tool_use_id"), None)
            if target is not None and not part.get("is_error"):
                target = target or made
                if target and target not in seen["edited"]:
                    seen["edited"].append(target)


def read_chat(path):
    """What a chat's file holds, reading on from where the last run stopped."""
    kept = os.path.join(CACHE, path.split("/")[-2] + "." + os.path.basename(path))
    seen = None
    try:
        with open(kept) as f:
            seen = json.load(f)
    except (OSError, ValueError):
        pass
    size = os.path.getsize(path)
    if not seen or seen.get("version") != VERSION or seen["at"] > size:
        seen = {"version": VERSION, "at": 0, "prs": [], "edited": [], "pending": {}, "ids": {}, "titles": {}}
    if seen["at"] == size:
        return seen
    with open(path, "rb") as f:
        f.seek(seen["at"])
        for line in f:
            if not line.endswith(b"\n"):
                break  # still being written
            seen["at"] += len(line)
            if b'"pr-link"' in line or b"inear__" in line or b"identifier" in line or any(
                p.encode() in line for p in seen["pending"]
            ):
                try:
                    read_line(line, seen)
                except (ValueError, KeyError, TypeError, AttributeError):
                    pass
    os.makedirs(CACHE, exist_ok=True)
    with open(kept + ".new", "w") as f:
        json.dump(seen, f)
    os.replace(kept + ".new", kept)
    return seen


def main():
    chats, children = running()
    asleep = sleeping()
    result, titles = {}, {}
    for arg in sys.argv[1:]:
        pane, pid, session = arg.split(":")
        todo = [int(pid)] if pid else []
        live = None
        while todo and not live:
            at = todo.pop(0)
            live = chats.get(at)
            todo += children.get(at, [])
        session = live or asleep.get(pane) or session
        if not SESSION.match(session):
            continue
        prs, tickets = [], []
        for path in sorted(glob.glob(CLAUDE + "/projects/*/" + session + ".jsonl")):
            seen = read_chat(path)
            prs += [p for p in seen["prs"] if p not in prs]
            for target in seen["edited"]:
                ticket = target if TICKET.match(target) else seen["ids"].get(target)
                if ticket and ticket not in tickets:
                    tickets.append(ticket)
            titles.update(seen["titles"])
        result[pane] = {
            "session": session,
            "prs": [{"repo": repo, "number": number} for repo, number in prs],
            "tickets": tickets,
        }
    json.dump({"chats": result, "titles": titles}, sys.stdout)


main()
