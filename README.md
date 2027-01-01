# tern-sidebar

A [Tern](https://stencil.so/tern) plugin that replaces Tern's list of tabs in the sidebar with its own, grouped by session.

- Three moving dots, and a light passing over the name: working (Carly chats too, while the last message is yours)
- Blue dot: something finished there that you haven't looked at, or you marked it unread. It shows once the chat stops working.
- Orange dot: an agent is waiting on you
- Pencil: you typed a message there and haven't sent it. It is hidden in the tab you are in, and while you hover (the card says "Unsent draft"). A sleeping chat keeps the pencil it had. Only Tern's own chats have it, not `claude` in a plain terminal.
- Pull request icon: one per tab, for the tab's PR that is easiest to unblock, in GitHub's colors: its shape and color are the PR's state (green open, gray draft, yellow queued, purple merged, red closed). A dot on an open PR's icon gives its status: green ready to merge, yellow checks running, red checks failing or merge conflicts, orange comments to resolve, blue needs approval. A pink dot on a draft means the review minions labeled it `ready-for-human-review`: it is your turn to look. A tab with several PRs gets a thin bar under the icon, split by how many PRs are in each state. Click it to open the list of the tab's PRs; the hover card lists their statuses too. See [Pull requests and tickets](#pull-requests-and-tickets).
- Linear logos: the tickets the tab's panes are about. Each opens up to its number under the pointer; click one to open the ticket in Linear. Up to two show on the row, with `+N` for the rest.
- Diff, while you hover a tab with a PR: opens the diff of the PR the icon shows, where **Open PRs in** (right-click menu) says. Right-click > **Show Diff button** turns it off for every tab.
- PR links: clicking a GitHub PR link anywhere in Tern (an agent's reply, an omp-refs chip, a terminal) opens it where **Open PRs in** says. With Tern chosen, the PR opens in Tern's GitHub view as a floating card over the chat, and choosing Tern also turns on Tern's own **Open GitHub pages in Tern**, which the view needs. ⌥-click opens it Tern's own way.
- A tab's color goes on its name, blue dot and working dots
- Click a row to go to its tab, or a session's name to fold it. A folded session keeps its dot if something inside is unread.
- Drag a tab to reorder it, or into another session. Dropping it on a session's name puts it first there.
- Drag a split onto a tab to join it, or onto a session's name to give it its own tab there.
- Middle-click a tab to close it.
- Hover a session for **+** (new tab), or a tab for **×** (close) and a card with its full name, folder, shortcut, CPU and RAM. For a running Claude chat, that is the folder Claude is really in, even if Tern has it wrong.
- Right-click a tab: mark unread, rename, color (picked by dot), move, new tab, lock session, close.
- Right-click a session: new tab, rename, set folder, lock, collapse. With a folder set, new tabs in that session (⌘T or **+**) always start there. Without one they start in the current tab's folder, as in Tern.

Closing asks first when a program is running (not for an idle shell or chat), and a locked session's tabs can't be closed from here.

## Install

```sh
tern plugin link ~/Documents/git/tern-sidebar
```

After an edit: `tern plugin reload tern-sidebar`. To turn it off and get Tern's list back: `tern plugin unlink tern-sidebar`.

CPU and RAM cover the tab's programs and everything they started. 100% CPU is one full core. They are measured only while you hover.

## Pull requests and tickets

A chat is linked to PRs and tickets by the first of these that fits, and keeps its link until a better one turns up:

1. What you set with right-click > **Link PR or ticket…**: one or more PR links or numbers and tickets like `SW-1234`, separated by spaces or commas. Empty goes back to automatic, and `none` means no link.
2. The branch of the worktree it is in, or a ticket in the worktree's folder name (`ironsite-sw5841`) or the chat's name.
3. The branch it switched the main checkout to. Only the chat that was working at that moment gets it. If two were, neither does.
4. A ticket in the chat's name.

An omp chat also shows the PRs of every branch it or its subagents committed to (such as a stack it worked on from another branch), as recorded by the pr-watch omp extension in `~/.omp/state/pr-watch/<session id>.jsonl`. Without pr-watch, only the link above counts. A manual link is the final word and turns these off for that pane.

GitHub is asked about all linked PRs and worked-on branches in one request, once a minute, when a link changes, and when you hover. A branch, ticket or commit can match several pull requests (a stack), and all of them are shown. It uses the [GitHub CLI](https://cli.github.com), so `gh auth login` has to be done once. Linear is never asked: the ticket is only a link, and its title comes from the comment Linear's bot leaves on the PR, so a ticket without a PR shows just its number. Its workspace and the ticket prefix are at the top of `links.luau`.

A tab shows the PRs and tickets of all its chat panes, with duplicates removed, easiest to unblock first: ready to merge, approved with checks running, approved with failing checks, approved with merge conflicts, comments to resolve (unresolved review threads or changes requested), needs approval, ready for your review (a draft labeled `ready-for-human-review`), draft, queued, merged, closed. A failing **Approvals** check (Ironsite's own approval rules) counts as needing approval, so that failure alone doesn't count as failing checks. The hover card lists the first several PRs with their statuses and every ticket. Click the PR icon (or right-click > **Pull requests (N)…**) for the full list: each PR shows its status, merge conflicts, checks, reviews and unresolved comments, and the checks failing on an open PR with what each says (the Approvals check names who it waits on). Clicking a PR, or a row's **Diff** button, opens it where **Open PRs in** says: its diff on Linear's review page (`linear.review`, the default) or GitHub's files page in your browser, or Tern's own GitHub view in a split next to the chat that owns it. Right-click > **Show PRs** hides open, draft, queued, merged or closed PRs from every tab.

Clicking a ticket logo opens the ticket in your browser. Right-click shows a submenu for each ticket to open it in your browser or in Tern. Right-click > **Show Linear tickets** turns tickets off for every tab, leaving PRs only.

## Following Claude into a worktree

When a Claude chat switches to another git worktree, Tern doesn't notice: it keeps showing the old folder, and its Git view (⌥⌘G) opens the old checkout. `claude/tern-worktree.py` is a Claude Code hook that tells Tern about the move. It is separate from the plugin, and works without it.

1. Link it into Claude's hooks folder:

   ```sh
   mkdir -p ~/.claude/hooks
   ln -s ~/Documents/git/tern-sidebar/claude/tern-worktree.py ~/.claude/hooks/tern-worktree.py
   ```

2. Add this to `~/.claude/settings.json`, merging it with any `hooks` already there:

   ```json
   {
     "hooks": {
       "PostToolUse": [
         {
           "matcher": "EnterWorktree|ExitWorktree",
           "hooks": [
             { "type": "command", "command": "python3 -I ~/.claude/hooks/tern-worktree.py", "timeout": 10 }
           ]
         }
       ]
     }
   }
   ```

3. Claude only switches when it uses its EnterWorktree tool, not after a plain `git worktree add`. To make it do that, add a rule to `~/.claude/CLAUDE.md`:

   ```md
   - When I ask for a worktree, create it next to the main checkout as `../<repo>-<ticket or short name>` with `git worktree add`, then switch this session into it with the EnterWorktree tool, passing its `path`.
   - If I don't mention a worktree, work in the current checkout.
   ```

Then start a new chat. Claude asks before it enters a worktree outside the repo's `.claude/worktrees/`.

## Files

| File | What it does |
| --- | --- |
| `window.luau` | Reads tabs, panes and agents once a second, keeps unread marks and folds, acts on clicks |
| `links.luau` | Works out each chat's PR and ticket, and asks GitHub about the PRs |
| `side.luau` | Draws the rows and the right-click menus |
| `side.css` | How it looks |
| `claude/tern-worktree.py` | The Claude Code hook above |
| `frame.css` | Hides Tern's list and filter box, and fills the sidebar with the panel |

Errors show as toasts in Tern and in `~/Library/Logs/Tern/tern.log`.
