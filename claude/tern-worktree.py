#!/usr/bin/env python3
"""Tells Tern when a chat moves into or out of a git worktree.

Claude Code runs this after EnterWorktree and ExitWorktree (see settings.json). Tern learns a
pane's folder from an OSC 7 escape sequence written to its terminal, and uses it for the
folder it shows and the repository its Git view opens. Never fails the tool call.
"""
import json
import os
import subprocess
import sys
from urllib.parse import quote


def terminal():
    """The terminal of the nearest parent that has one: `tern acp` itself."""
    pid = os.getppid()
    while pid > 1:
        out = subprocess.run(["ps", "-o", "ppid=,tty=", "-p", str(pid)], capture_output=True, text=True).stdout.split()
        if len(out) < 2:
            return None
        if out[1].startswith("tty"):
            return "/dev/" + out[1]
        pid = int(out[0])
    return None


def main():
    if not os.environ.get("TERN_PANE"):
        return
    event = json.load(sys.stdin)
    if event.get("agent_id"):  # a subagent moved, not the chat
        return
    folder = event.get("cwd")
    if event.get("tool_name") == "EnterWorktree":
        reply = event.get("tool_response")
        folder = (reply.get("worktreePath") if isinstance(reply, dict) else None) or event.get("tool_input", {}).get("path") or folder
    tty = terminal()
    if folder and os.path.isdir(folder) and tty:
        with open(tty, "w") as out:
            out.write("\033]7;file://" + quote(folder) + "\033\\")


try:
    main()
except Exception as error:
    print(f"tern-worktree: {error}", file=sys.stderr)
