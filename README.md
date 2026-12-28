# tern-sidebar

A [Tern](https://stencil.so/tern) plugin that adds its own list of tabs to the sidebar, grouped by session.

- Spinner: working
- Blue dot: something finished there that you haven't looked at, or you marked it unread. It shows once the chat stops working.
- Orange dot: an agent is waiting on you
- A tab's color goes on its name, blue dot and spinner
- Click a row to go to its tab, or a session's name to fold it. A folded session keeps its dot if something inside is unread.
- Hover a session for **+** (new tab), or a tab for **×** (close) and a card with its full name, folder, shortcut, CPU and RAM.
- Right-click a tab: mark unread, rename, color (picked by dot), move, new tab, lock session, close.
- Right-click a session: new tab, rename, lock, collapse.

Closing asks first when something is running, and a locked session's tabs can't be closed from here.

## Install

```sh
tern plugin link ~/Documents/git/tern-sidebar
```

After an edit: `tern plugin reload tern-sidebar`. To turn it off: `tern plugin unlink tern-sidebar`.

CPU and RAM cover the tab's programs and everything they started. 100% CPU is one full core. They are measured only while you hover.

## Files

| File | What it does |
| --- | --- |
| `window.luau` | Reads tabs, panes and agents once a second, keeps unread marks and folds, acts on clicks |
| `side.luau` | Draws the rows and the right-click menus |
| `side.css` | How it looks |
| `frame.css` | Where the panel sits in Tern's sidebar |

Errors show as toasts in Tern and in `~/Library/Logs/Tern/tern.log`.
