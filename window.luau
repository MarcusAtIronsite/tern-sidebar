-- The window half: works out what the panel shows, and acts on its clicks.
-- side.luau only draws the model it is given.

local links = require("./links")

local MOUNT = "chats"
local POLL_MS = 1000

-- Tabs marked unread by hand, by tab id. Kept across reloads and restarts.
local marked: { [string]: boolean } = tern.kv.get("marked") or {}
-- Sessions folded in this panel, by session id. Tern's own list folds separately.
local collapsed: { [string]: boolean } = tern.kv.get("collapsed") or {}
-- Where new tabs start, by session id. Tern itself starts one in the focused tab's folder,
-- which is a worktree once a chat has moved into it.
local folders: { [string]: string } = tern.kv.get("folders") or {}
-- Chats with an unsent message, by pane id. Kept because a sleeping chat can't be read:
-- it holds on to what it showed last. Only whether there is one, never its text.
local drafts: { [string]: boolean } = tern.kv.get("drafts") or {}
-- Where a PR opens when clicked: its diff on Linear's review page or GitHub's files page in
-- your browser, or Tern's own GitHub view beside the chat.
local diff_target: string = tern.kv.get("diff_target") or "linear"
-- Whether tabs show their Linear tickets; off leaves PRs only.
local show_tickets: boolean = tern.kv.get("show_tickets") ~= false
-- Whether a tab with a PR shows the Diff button on hover.
local show_diff: boolean = tern.kv.get("show_diff") ~= false
-- PR states hidden from every tab (open, draft, merging, merged, closed), by right-click > Show PRs.
local hidden_prs: { [string]: boolean } = tern.kv.get("hidden_prs") or {}
local last_tab: number? = nil
local last_model = ""

-- The tab under the pointer and what its programs use, measured only while it is hovered.
local USAGE_MS = 2000
local TERN = tern.getenv("TERN_EXE") or "/Applications/Tern.app/Contents/MacOS/tern"
local HOME = tern.getenv("HOME") or ""
local hovered: number? = nil
local hover_run = 0 -- goes up with every hover, so an older one's callbacks stop
local usage: { id: string, cpu: string, memory: string, path: string? }? = nil
local pids: { [number]: number | false } = {} -- a pane's program; false when it has none

local function set_marked(tab: number, on: boolean)
	local key = tostring(tab)
	if (marked[key] == true) == on then
		return
	end
	marked[key] = if on then true else nil
	tern.kv.set("marked", marked)
end

local function label_of(tab): string
	local label = if tab.name and tab.name ~= "" then tab.name else tab.title
	label = string.gsub(label, "\u{200B}", "") -- the unread-dot plugin's tag
	if string.sub(label, 1, 1) == "/" then
		label = string.match(label, "([^/]+)/*$") or label
	end
	return if label == "" then tab.program else label
end

local function short_path(path: string): string
	return if HOME ~= "" and string.sub(path, 1, #HOME) == HOME then "~" .. string.sub(path, #HOME + 1) else path
end

-- Whether anything is in a chat's message box, text or attachments; nil when it can't be read.
local function has_draft(cx, pane: number): boolean?
	local ok, surface = pcall(function()
		return cx.session:surface(pane, { root = "dock.composer.editor" })
	end)
	if not ok or type(surface) ~= "table" then
		return nil
	end
	local found, read = false, false
	local function walk(node)
		local props = node.p or {}
		if node.k == "editor" then
			read = true
			found = found or string.find(props.text or "", "%S") ~= nil
		elseif props.composerPart == "attachments" then
			found = found or #(node.c or {}) > 0
		end
		for _, child in node.c or {} do
			walk(child)
		end
	end
	for _, region in { "main", "dock", "layer" } do
		if surface[region] then
			walk(surface[region])
		end
	end
	return if read then found else nil
end

local function read_drafts(cx, panes)
	if #panes == 0 then
		return -- still starting
	end
	local now, changed = {}, false
	for _, p in panes do
		if p.kind == "agent" then
			local key = tostring(p.pane)
			local draft = has_draft(cx, p.pane)
			if draft == nil then
				draft = drafts[key] == true
			end
			if draft then
				now[key] = true
				changed = changed or not drafts[key]
			end
		end
	end
	for key in drafts do
		changed = changed or not now[key]
	end
	if changed then
		drafts = now
		tern.kv.set("drafts", drafts)
	end
end

-- Branches each chat's omp session and its subagents committed to, as the pr-watch
-- extension records them in ~/.omp/state/pr-watch/<root session id>.jsonl, so a pane
-- that worked on a stack shows those PRs even when its current branch has none.
local READ_S = 5
local REGISTRY_MAX = 1024 * 1024
local REGISTRY_DIR = (tern.getenv("HOME") or "") .. "/.omp/state/pr-watch/"
local last_read = 0
local worked: { [string]: { { repo: string, branch: string } } } = {}

-- A subagent's session file sits in its root's folder, so the root id is the first
-- path segment named <timestamp>_<uuid>.
local function root_session(file: string): string?
	for segment in string.gmatch(file, "[^/]+") do
		local id, rest = string.match(segment, "^%d%d%d%d%-%d%d%-%d%dT[%d%-]+Z_([%x%-]+)(.*)$")
		if id and #id == 36 and (rest == "" or rest == ".jsonl") then
			return id
		end
	end
	return nil
end

local function read_worked(files: { [string]: string })
	local now = os.time()
	if now - last_read < READ_S then
		return
	end
	last_read = now
	worked = {}
	for pane, file in files do
		local root = root_session(file)
		local ok, text = false, nil
		if root then
			ok, text = pcall(tern.fs.read, REGISTRY_DIR .. root .. ".jsonl", REGISTRY_MAX)
		end
		if ok then
			local list, seen = {}, {}
			for line in string.gmatch(text, "[^\n]+") do
				-- A line still being appended fails to decode and is skipped until the next read.
				local fine, record = pcall(tern.json.decode, line)
				if fine and type(record) == "table" and type(record.repo) == "string" and type(record.branch) == "string" then
					local key = record.repo .. "#" .. record.branch
					if not seen[key] then
						seen[key] = true
						table.insert(list, { repo = record.repo, branch = record.branch })
					end
				end
			end
			worked[pane] = list
		end
	end
end

-- A Carly pane has no agent state in cx.session:panes(). It is working while the last
-- message in its chat is the user's, before Carly's reply lands.
local function carly_working(cx, pane: number): boolean
	local ok, block = pcall(function()
		return cx.session:read(pane, { lines = 1, scrollback = false, max_chars = 8000 })
	end)
	if ok and type(block) == "table" and type(block.messages) == "table" then
		local last = block.messages[#block.messages]
		return last ~= nil and last.from == "you"
	end
	return false
end

local refresh -- below

-- Every chat pane in a tab, the one in front first.
local function chats_of(tab, panes)
	local front, rest = nil, {}
	for _, p in panes do
		if p.tab == tab.id and p.kind == "agent" then
			if p.pane == tab.pane then
				front = p
			else
				table.insert(rest, p)
			end
		end
	end
	if front then
		table.insert(rest, 1, front)
	end
	return rest
end

-- What a tab shows: every pane's PRs and tickets, deduplicated, focused pane first.
local function links_of(tab, panes)
	local prs, tickets, seen_pr, seen_ticket = {}, {}, {}, {}
	for _, chat in chats_of(tab, panes) do
		local chat_prs, chat_tickets = links.get(chat.pane)
		for _, pr in chat_prs do
			local id = (pr.repo or "") .. "#" .. pr.number
			if not seen_pr[id] and not hidden_prs[pr.state] then
				seen_pr[id] = true
				table.insert(prs, {
					number = pr.number, title = pr.title, state = pr.state, status = pr.status, failed = pr.failed,
					line = pr.line, repo = pr.repo or "", url = pr.url, base = pr.base, pane = chat.pane,
				})
			end
		end
		for _, ticket in chat_tickets do
			if not seen_ticket[ticket.id] then
				seen_ticket[ticket.id] = true
				table.insert(tickets, { id = ticket.id, title = ticket.title or "", pane = chat.pane })
			end
		end
	end
	table.sort(prs, function(a, b)
		return links.order(a) > links.order(b)
	end)
	return prs, tickets
end

local function build(cx)
	local agent: { [number]: string } = {}
	local session_files: { [string]: string } = {}
	for _, a in cx.agents:list() do
		agent[a.pane] = a.state
		if type(a.omp_session_file) == "string" then
			session_files[tostring(a.pane)] = a.omp_session_file
		end
	end

	local panes = cx.session:panes()
	read_drafts(cx, panes)
	read_worked(session_files)
	local info: { [number]: { alert: boolean, state: string, running: boolean, draft: boolean } } = {}
	for _, p in panes do
		if p.tab then
			local t = info[p.tab] or { alert = false, state = "", running = false, draft = false }
			info[p.tab] = t
			t.draft = t.draft or drafts[tostring(p.pane)] == true
			t.alert = t.alert or p.alert == true
			-- Like Tern, closing asks unless it is an idle shell or an idle chat.
			local program = p.at_prompt == false and p.exited == nil
			t.running = t.running or p.running ~= nil or program
			local state = agent[p.pane]
			if p.kind == "carly" then
				if carly_working(cx, p.pane) then
					t.state = "working"
				end
			elseif state == "waiting_input" then
				t.state = "waiting"
			elseif (state == "working" or p.busy) and t.state == "" then
				t.state = "working"
			end
		end
	end

	local chats = {}
	for _, p in panes do
		if p.kind == "agent" then
			table.insert(chats, {
				pane = tostring(p.pane), cwd = p.cwd or "", title = p.title or "",
				busy = agent[p.pane] == "working" or p.busy == true,
				worked = worked[tostring(p.pane)],
			})
		end
	end
	links.update(chats, refresh)

	local focused = cx.session:focused()
	local groups, by_id = {}, {}
	for _, s in cx.sessions:list() do
		local id = tostring(s.id)
		local group = { id = id, name = s.name, locked = s.locked, current = s.current, collapsed = collapsed[id] == true, tabs = {} }
		by_id[s.id] = group
		table.insert(groups, group)
	end

	local tabs = cx.session:tabs()
	table.sort(tabs, function(a, b)
		return a.position < b.position
	end)
	for _, tab in tabs do
		local group = by_id[tab.session]
		if group then
			local t = info[tab.id] or { alert = false, state = "", running = false, draft = false }
			local chats = chats_of(tab, panes)
			local prs, tickets = links_of(tab, panes)
			local shown_prs, shown_tickets = {}, {}
			for _, pr in prs do
				table.insert(shown_prs, {
					number = pr.number, title = pr.title, state = pr.state, status = pr.status, line = pr.line, failed = pr.failed,
				})
			end
			for _, ticket in tickets do
				table.insert(shown_tickets, { id = ticket.id, title = ticket.title })
			end
			table.insert(group.tabs, {
				id = tostring(tab.id),
				label = label_of(tab),
				color = tab.color or "",
				state = t.state,
				path = short_path(tab.cwd or ""),
				keys = if group.current and tab.position <= 9 then "⌘" .. tab.position else "",
				running = t.running or t.state ~= "", -- closing asks first
				unread = t.alert or marked[tostring(tab.id)] == true,
				active = tab.pane == focused,
				draft = t.draft and tab.pane ~= focused, -- not while you are typing it
				chat = #chats > 0,
				prs = shown_prs,
				tickets = if show_tickets then shown_tickets else {},
			})
		end
	end
	return { groups = groups, usage = usage, diff = diff_target, tickets = show_tickets, diff_button = show_diff, hidden = hidden_prs }
end

function refresh(cx)
	local model = build(cx)
	local encoded = tern.json.encode(model)
	if encoded ~= last_model then
		last_model = encoded
		tern.ui.update(MOUNT, model)
	end
end

local function find(list, id: number)
	for _, item in list do
		if item.id == id then
			return item
		end
	end
	return nil
end

local function panes_of(cx, tab: number)
	local panes = {}
	for _, p in cx.session:panes() do
		if p.tab == tab then
			table.insert(panes, p)
		end
	end
	return panes
end

local function megabytes(bytes: number): string
	local mb = bytes / 1048576
	if mb >= 1024 then
		return string.format("%.1f GB", mb / 1024)
	end
	return string.format(if mb < 10 then "%.1f MB" else "%.0f MB", mb)
end

-- Adds up a tab's programs and everything they started, then again every USAGE_MS.
local function measure(cx, tab: number, run: number)
	if run ~= hover_run then
		return
	end
	local roots, missing = {}, nil
	for _, p in panes_of(cx, tab) do
		local pid = pids[p.pane]
		if pid == nil then
			missing = p.pane
		elseif pid then
			table.insert(roots, { pane = p.pane, pid = pid })
		end
	end
	if missing then
		tern.process.run({ TERN, "process", tostring(missing), "--json" }, { timeout_ms = 3000 }, function(result, later)
			local ok, info = pcall(tern.json.decode, result.stdout)
			pids[missing] = if result.status == 0 and ok and type(info.child) == "table" then info.child.pid else false
			if later then
				measure(later, tab, run)
			end
		end)
		return
	end
	if #roots == 0 then
		return
	end
	cx.procs:list({ limit = 5000 }):next(function(list, _err, later)
		if run ~= hover_run then
			return
		end
		-- Set before anything can fail, so one bad listing doesn't end the readings.
		tern.timer(USAGE_MS, function(again)
			if again then
				measure(again, tab, run)
			end
		end)
		if not list or not later then
			return
		end
		local by_pid, children = {}, {}
		for _, p in list.processes do
			by_pid[p.pid] = p
			if type(p.parent) == "number" then
				children[p.parent] = children[p.parent] or {}
				table.insert(children[p.parent], p.pid)
			end
		end
		local cpu, memory, seen, stack = 0, 0, {}, {}
		-- Claude's own folder: it can move, into a worktree say, without Tern noticing.
		local shown = find(later.session:tabs(), tab)
		local in_shown, path = {}, nil
		for _, root in roots do
			if by_pid[root.pid] then
				table.insert(stack, root.pid)
				in_shown[root.pid] = shown ~= nil and shown.pane == root.pane
			else
				pids[root.pane] = nil -- restarted: look it up again next time
			end
		end
		while #stack > 0 do
			local pid = table.remove(stack) :: number
			local p = by_pid[pid]
			if p and not seen[pid] then
				seen[pid] = true
				cpu += p.cpu
				memory += p.memory
				if in_shown[pid] and not path and p.name == "claude" and p.cwd then
					path = short_path(p.cwd)
				end
				for _, child in children[pid] or {} do
					in_shown[child] = in_shown[pid]
					table.insert(stack, child)
				end
			end
		end
		usage = { id = tostring(tab), cpu = string.format("%.1f%%", cpu), memory = megabytes(memory), path = path }
		refresh(later)
	end)
end

-- Measures at once, not after a short tern.timer: those can fire seconds late while
-- nothing else wakes the window, which left the card without numbers.
local function hover(cx, tab)
	hovered = tab.id
	hover_run += 1
	usage = nil
	links.freshen()
	measure(cx, tab.id, hover_run)
end

local function unhover(_cx, tab)
	if hovered == tab.id then
		hovered = nil
		hover_run += 1
		usage = nil
	end
end

local function mark_read(cx, tab)
	set_marked(tab.id, false)
	for _, p in panes_of(cx, tab.id) do
		if p.alert then
			cx.session:clear_alert(p.pane)
		end
	end
end

local function full_path(path: string): string
	return if path == "~" or string.sub(path, 1, 2) == "~/" then HOME .. string.sub(path, 2) else path
end

-- Opens a tab in the session's own folder, running what the new_blocks setting says. False when
-- the session has no folder, or the setting is to ask: the built-in command does those.
local function open_in_folder(cx, session): boolean
	local folder = folders[tostring(session.id)]
	local kind = cx.settings:get("new_blocks")
	if not folder or (kind ~= nil and kind ~= "Shell" and kind ~= "Agent") then
		return false
	end
	local command = if kind == "Agent" then cx.settings:get("agent_command") else nil
	if kind == "Agent" and (type(command) ~= "string" or command == "") then
		return false
	end
	return cx.layout:new_tab({ cwd = full_path(folder), command = command }) ~= nil
end

local function new_tab_in(cx, session)
	if not session.current then
		cx.sessions:switch(session.id)
	end
	if not open_in_folder(cx, session) then
		cx:command("new_tab") -- the built-in one, so it opens what your settings say
	end
end

-- ⌘T, the top bar's + and the palette
tern.override("new_tab", function(cx)
	for _, session in cx.sessions:list() do
		if session.current then
			return open_in_folder(cx, session)
		end
	end
	return false
end)

local function set_folder(cx, session)
	local key = tostring(session.id)
	cx:prompt({
		value = folders[key] or "",
		placeholder = "Folder for new tabs, like ~/code/app (empty: the current tab's)",
		icon = "folder",
		action = "set",
	}):next(function(answer, _err, later)
		if not answer or not later then
			return
		end
		local path = string.match(answer, "^%s*(.-)%s*$") or ""
		if #path > 1 then
			path = string.gsub(path, "/+$", "")
		end
		if path == "" then
			folders[key] = nil
			tern.kv.set("folders", folders)
			return
		end
		tern.process.run({ "/bin/test", "-d", full_path(path) }, { timeout_ms = 3000 }, function(result, after)
			if result.status == 0 then
				folders[key] = short_path(full_path(path))
				tern.kv.set("folders", folders)
				if after then
					after:toast("success", "New tabs in " .. session.name .. " start in " .. folders[key])
				end
			elseif after then
				after:toast("error", "No such folder", path)
			end
		end)
	end)
end

local function rename_tab(cx, tab)
	cx:prompt({ value = label_of(tab), placeholder = "Tab name (empty for automatic)", icon = "edit", action = "rename" })
		:next(function(answer, _err, later)
			if answer and later then
				later.layout:name_tab(tab.id, if answer == "" then nil else answer)
				refresh(later)
			end
		end)
end

local function open_url(url: string)
	tern.process.run({ "/usr/bin/open", url }, { timeout_ms = 5000 }, function() end)
end

-- A tab's PRs or tickets, with the pane each came from, for opening pages beside it.
local function pr_at(tab, panes, index): any
	local prs = links_of(tab, panes)
	return prs[index or 1]
end

local function ticket_at(tab, panes, index): any
	local _, tickets = links_of(tab, panes)
	return tickets[index or 1]
end

-- Linear's review address is made from GitHub's.
local function diff_url(pr): string
	if diff_target == "github" then
		return "https://github.com/" .. (pr.repo or "") .. "/pull/" .. pr.number .. "/files"
	end
	return (string.gsub(pr.url, "^https://github%.com/", "https://linear.review/"))
end

-- Tern's GitHub view of a PR as a floating card over `anchor` (the chat it came from), focused so
-- it grows to the most a float may take (70% of the block it floats over). Tern reuses a GitHub
-- view already in the tab; one that already floats is only focused.
-- shortcut: a float until Tern lets plugins open a GitHub view in a glimpse (the card a file opens
-- in); then cx.github:open(url, { how = "glimpse" }).
local function glance(cx, anchor: number?, url: string)
	if anchor then
		cx.layout:focus(anchor)
	end
	cx:open(url)
	local view = cx.session:focused()
	local info = view and view ~= anchor and cx.session:pane(view)
	if not info or info.kind ~= "github" then
		return
	end
	if not info.floating then
		cx.layout:float(view, anchor, "br", { size = { 0.7, 0.7 } })
	end
	cx.layout:focus(view)
end

-- Opens a tab's PR where "Open PRs in" says: the diff in your browser, or Tern's own GitHub
-- view (which signs in with gh) as a glance over the chat that has the PR.
local function open_pr(cx, tab, index)
	local pr = pr_at(tab, cx.session:panes(), index)
	if not pr then
		return
	elseif diff_target == "tern" then
		glance(cx, pr.pane, pr.url)
	else
		open_url(diff_url(pr))
	end
end

-- A GitHub PR link clicked anywhere (a chat, a terminal, an omp-refs chip) opens where "Open PRs
-- in" says, as the sidebar's own PRs do. ⌥-click keeps Tern's handling. omp-refs writes its links
-- as omp-refs:<url> where omp can pick links itself.
tern.route.link(function(link, cx)
	local url = string.gsub(link.url, "^omp%-refs:", "")
	local repo, number = string.match(url, "^https://github%.com/([^/]+/[^/]+)/pull/(%d+)")
	if not repo or link.mods.alt then
		return nil
	end
	local pr = { url = "https://github.com/" .. repo .. "/pull/" .. number, repo = repo, number = number }
	if diff_target == "tern" then
		glance(cx, link.pane, pr.url)
	else
		open_url(diff_url(pr))
	end
	return { handled = true }
end)

-- The browser split each page was opened in. Linear changes a page's address once it loads,
-- so the address can't tell.
local opened: { [string]: number } = {}

local function open_beside(cx, tab, chat: number, url: string)
	for _, p in panes_of(cx, tab.id) do
		if p.pane == opened[url] then
			cx.layout:focus(p.pane)
			return
		end
	end
	cx.layout:focus(chat)
	cx.browser:call({ op = "open", owner = chat, url = url, how = "beside" }):next(function(result, err, later)
		local block = result and result.ok and result.ok.block
		if block then
			opened[url] = block
		end
		if later and block then
			later.browser:call({ op = "release", block = block }) -- yours from here, not the plugin's
		elseif later then
			later:toast("error", "Couldn't open the page", result and result.error and result.error.message or err)
		end
	end)
end

local function open_ticket(cx, tab, where, index)
	local panes = cx.session:panes()
	local ticket = ticket_at(tab, panes, index)
	if not ticket then
		return
	elseif where == "tern" then
		open_beside(cx, tab, ticket.pane, links.ticket_url(ticket.id))
	else
		open_url(links.ticket_url(ticket.id))
	end
end

local function link_tab(cx, tab)
	local chats = chats_of(tab, cx.session:panes())
	local chat = chats[1]
	if not chat then
		return
	end
	cx:prompt({
		value = links.typed(chat.pane),
		placeholder = "PR links or numbers, tickets like SW-1234 (separate with spaces or commas; empty: automatic, none: no link)",
		icon = "link",
		action = "link",
	}):next(function(answer, _err, later)
		if answer and later then
			local why = links.link(chat.pane, chat.cwd or "", answer)
			if why then
				later:toast("error", "Couldn't link that", why)
			end
			refresh(later)
		end
	end)
end

local function rename_session(cx, session)
	cx:prompt({ value = session.name, placeholder = "Session name", icon = "edit", action = "rename" })
		:next(function(answer, _err, later)
			if answer and answer ~= "" and later then
				later.sessions:rename(session.id, answer)
				refresh(later)
			end
		end)
end

local function set_locked(cx, session, on: boolean)
	if on then
		cx.sessions:lock(session.id)
	else
		cx.sessions:unlock(session.id)
	end
end

-- layout:close ignores session locks and never asks, so check the lock here.
-- side.luau asks first when something is running.
local function close_tab(cx, tab)
	local session = find(cx.sessions:list(), tab.session)
	if session and session.locked then
		cx:toast("warning", session.name .. " is locked", "Unlock the session to close its tabs")
		return
	end
	for _, p in panes_of(cx, tab.id) do
		cx.layout:close(p.pane)
	end
end

-- Returns the tab's new id: Tern makes a new tab in the other session.
local function move_to_session(cx, tab, session): number?
	local panes = panes_of(cx, tab.id)
	if #panes == 0 then
		return nil
	end
	local new, why = cx.layout:move_to_new_tab(panes[1].pane, session.id, { focus = false })
	if not new then
		cx:toast("error", "Couldn't move the tab", why)
		return nil
	end
	for i = 2, #panes do
		cx.layout:move_to_tab(panes[i].pane, new, { focus = false })
	end
	cx.layout:name_tab(new, tab.name)
	cx.layout:color_tab(new, tab.color)
	if marked[tostring(tab.id)] then
		set_marked(tab.id, false)
		set_marked(new, true)
	end
	return new
end

-- Puts a tab in a session, before the tab with id `before`, or "first" or "last".
local function place(cx, tab, session_id: number, before: string)
	local session = find(cx.sessions:list(), session_id)
	if not session then
		return
	end
	local others = {}
	for _, t in cx.session:tabs() do
		if t.session == session_id and t.id ~= tab.id then
			table.insert(others, t)
		end
	end
	table.sort(others, function(a, b)
		return a.position < b.position
	end)
	local at = if before == "first" then 1 else #others + 1
	for i, t in others do
		if tostring(t.id) == before then
			at = i
		end
	end
	if tab.session == session_id then
		if at ~= tab.position then
			cx.layout:order_tab(tab.id, at)
		end
		return
	end
	local new = move_to_session(cx, tab, session)
	if new and at <= #others then
		cx.layout:order_tab(new, at)
	end
end

local on_tab = {
	open = function(cx, tab)
		set_marked(tab.id, false)
		cx.layout:focus(tab.pane)
	end,
	unread = function(_cx, tab)
		set_marked(tab.id, true)
	end,
	read = mark_read,
	rename = rename_tab,
	pr = function(cx, tab, arg)
		open_pr(cx, tab, tonumber(arg) or 1)
	end,
	ticket = function(cx, tab, arg)
		local where, index = string.match(arg or "", "^(%w*):?(%d*)$")
		open_ticket(cx, tab, where, tonumber(index) or 1)
	end,
	["diff-target"] = function(cx, _tab, arg)
		if arg == "linear" or arg == "github" or arg == "tern" then
			diff_target = arg
			tern.kv.set("diff_target", diff_target)
			if arg == "tern" then
				-- Tern's GitHub view only opens while Tern's own "Open GitHub pages in Tern" is on.
				cx.settings:set("github_links", true)
			end
		end
	end,
	tickets = function()
		show_tickets = not show_tickets
		tern.kv.set("show_tickets", show_tickets)
	end,
	["diff-button"] = function()
		show_diff = not show_diff
		tern.kv.set("show_diff", show_diff)
	end,
	["pr-state"] = function(_cx, _tab, state)
		if state == "open" or state == "draft" or state == "merging" or state == "merged" or state == "closed" then
			hidden_prs[state] = not hidden_prs[state] or nil
			tern.kv.set("hidden_prs", hidden_prs)
		end
	end,
	link = link_tab,
	close = close_tab,
	hover = hover,
	unhover = unhover,
	color = function(cx, tab, color)
		cx.layout:color_tab(tab.id, if color == "none" then nil else color)
	end,
	up = function(cx, tab)
		cx.layout:order_tab(tab.id, tab.position - 1)
	end,
	down = function(cx, tab)
		cx.layout:order_tab(tab.id, tab.position + 1)
	end,
	send = function(cx, tab, session_id)
		local session = find(cx.sessions:list(), tonumber(session_id) or -1)
		if session then
			move_to_session(cx, tab, session)
		end
	end,
	place = function(cx, tab, arg)
		local session_id, before = string.match(arg, "^(%d+) (%w+)$")
		if session_id then
			place(cx, tab, tonumber(session_id) :: number, before)
		end
	end,
}

-- A split dragged out of the main area, by pane id.
local on_pane = {
	-- onto a tab: joins it
	join = function(cx, pane, tab_id)
		if tostring(pane.tab) == tab_id then
			return
		end
		local ok, why = cx.layout:move_to_tab(pane.pane, tonumber(tab_id) or -1)
		if not ok then
			cx:toast("error", "Couldn't move the split", why)
		end
	end,
	-- onto a session: gets its own tab there
	own = function(cx, pane, session_id)
		local tab = find(cx.session:tabs(), pane.tab)
		local session = find(cx.sessions:list(), tonumber(session_id) or -1)
		if not tab or not session then
			return
		end
		if #panes_of(cx, tab.id) == 1 then
			if tab.session ~= session.id then
				move_to_session(cx, tab, session) -- the whole tab, so keep its name and color
			end
			return
		end
		local new, why = cx.layout:move_to_new_tab(pane.pane, session.id)
		if not new then
			cx:toast("error", "Couldn't move the split", why)
		end
	end,
}

local on_session = {
	["s:fold"] = function(_cx, session)
		local key = tostring(session.id)
		collapsed[key] = if collapsed[key] then nil else true
		tern.kv.set("collapsed", collapsed)
	end,
	["s:new"] = new_tab_in,
	["s:rename"] = rename_session,
	["s:folder"] = set_folder,
	["s:lock"] = function(cx, session)
		set_locked(cx, session, true)
	end,
	["s:unlock"] = function(cx, session)
		set_locked(cx, session, false)
	end,
}

tern.ui.mount(MOUNT, {
	ui = "side",
	slot = "sidebar.panel",
	model = { groups = {} },
	-- `value` is a tab, pane or session id, then a tab character and an argument for some.
	event = function(ev, cx)
		local id, arg = string.match(ev.value, "^(%d+)\t?(.*)$")
		local num = tonumber(id)
		if not num then
			return
		end
		if on_tab[ev.ev] then
			local tab = find(cx.session:tabs(), num)
			if tab then
				on_tab[ev.ev](cx, tab, arg)
			end
		elseif on_pane[ev.ev] then
			for _, pane in cx.session:panes() do
				if pane.pane == num then
					on_pane[ev.ev](cx, pane, arg)
					break
				end
			end
		elseif on_session[ev.ev] then
			local session = find(cx.sessions:list(), num)
			if session then
				on_session[ev.ev](cx, session)
			end
		end
		refresh(cx)
	end,
	closed = function(reason, err)
		print("panel closed", reason, err)
	end,
})

-- Coming to a tab reads it. Moving between panes of the same tab doesn't, so a
-- tab marked while you are in it stays marked until you leave and come back.
tern.on("focus", function(ev, cx)
	if ev.tab ~= last_tab then
		last_tab = ev.tab
		set_marked(ev.tab, false)
	end
	refresh(cx)
end)

local function tick(cx)
	tern.timer(POLL_MS, tick) -- first, so one failed refresh doesn't stop the loop
	if cx then
		if last_tab == nil then
			local focused = cx.session:focused()
			for _, tab in cx.session:tabs() do
				if tab.pane == focused then
					last_tab = tab.id
				end
			end
		end
		refresh(cx)
	end
end
tern.timer(100, tick)
