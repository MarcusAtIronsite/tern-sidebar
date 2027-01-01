-- The panel itself: draws the model from window.luau, one row per tab, and its menus.

type Check = { name: string, title: string }
type Pr = { number: number, title: string, state: string, status: string, line: string, failed: { Check }? }
type Ticket = { id: string, title: string }
type Tab = {
	id: string, label: string, color: string, state: string, path: string, keys: string,
	running: boolean, unread: boolean, active: boolean, draft: boolean,
	chat: boolean, prs: { Pr }, tickets: { Ticket },
}
type Group = { id: string, name: string, locked: boolean, collapsed: boolean, tabs: { Tab } }
type Model = {
	groups: { Group }, usage: { id: string, cpu: string, memory: string, path: string? }?, diff: string?, tickets: boolean?,
	diff_button: boolean?, hidden: { [string]: boolean }?,
}

local COLORS = { "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink" }

local groups: { Group } = {}
local tabs: { [string]: { tab: Tab, group: Group, index: number } } = {} -- by row key
local heads: { [string]: Group } = {} -- by header key
local shape = ""
local usage: any = nil
local diff_pref = "linear" -- where a clicked PR opens: "linear", "github" or "tern"
local show_tickets = true
local show_diff = true
local hidden_states: { [string]: boolean } = {} -- PR states no tab shows
local MAX_TICKETS = 2
local MAX_TIP_PRS = 8 -- tooltip rows; the PR list has them all
local MAX_FAILED = 3 -- failing checks listed under a PR
-- What each status (links.luau's status_of) says.
local STATUS_NAMES = {
	ready = "Ready to merge", waiting = "Approved, checks running", ci = "Approved, checks failing", conflicts = "Approved, has conflicts",
	comments = "Comments to resolve", review = "Needs approval", yours = "Ready for your review", draft = "Draft", queued = "Queued",
	merged = "Merged", closed = "Closed",
}
local SHOWN_STATES = { { "open", "Open" }, { "draft", "Draft" }, { "merging", "Queued" }, { "merged", "Merged" }, { "closed", "Closed" } }

-- A PR's failing checks, each with what the check says about itself (the Approvals check
-- names who it waits on).
local function failed_lines(pr: Pr): { string }
	local lines = {}
	for i, check in pr.failed or {} do
		if i > MAX_FAILED then
			table.insert(lines, "+" .. (#(pr.failed :: { Check }) - MAX_FAILED) .. " more failing")
			break
		end
		table.insert(lines, "✕ " .. check.name .. (if check.title ~= "" then " — " .. check.title else ""))
	end
	return lines
end

-- Drawn after Linear's pull request icons, on a 14 by 14 grid. "merging" (in the merge queue)
-- follows GitHub's merge queue octicon: commits trailing toward the ring they join.
local function pr_svg(body: string): string
	return '<svg viewBox="0 0 14 14" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">'
		.. body .. "</svg>"
end
local CURVE = '<path d="M6.9 2.5H9.5a2 2 0 0 1 2 2V'
local START = '<circle cx="2.5" cy="2.5" r="1.7"/><path d="M2.5 4.4V13.2"/>'
local OPEN = pr_svg(START .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>')
local PR_ICONS = {
	open = OPEN,
	merging = pr_svg('<circle cx="3" cy="2.6" r="1.1" fill="currentColor" stroke="none"/><path d="M3 6.6V9.6"/><circle cx="3" cy="11.5" r="1.7"/>'
		.. '<circle cx="6.7" cy="5" r="1.1" fill="currentColor" stroke="none"/><circle cx="11" cy="7.2" r="1.9"/>'),
	draft = pr_svg(START .. CURVE .. '6.8"/><path d="M8.5 9.8L6.9 11.5L8.5 13.2M11.6 9.8L13.2 11.5L11.6 13.2"/>'),
	closed = pr_svg('<path d="M.9 .9L4.1 4.1M4.1 .9L.9 4.1M2.5 7.3V13.2"/>' .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>'),
	merged = pr_svg('<circle cx="2.5" cy="2.5" r="1.7" fill="currentColor"/><path d="M2.5 4.4V13.2"/>' .. CURVE
		.. '9.6"/><circle cx="11.5" cy="11.5" r="1.7" fill="currentColor"/>'),
}
-- Linear's logo, from simple-icons.
local LINEAR = '<svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M2.886 4.18A11.982 11.982 0 0 1 11.99 0C18.624 0 24 5.376 24 12.009c0 3.64-1.62 6.903-4.18 9.105L2.887 4.18ZM1.817 5.626l16.556 16.556c-.524.33-1.075.62-1.65.866L.951 7.277c.247-.575.537-1.126.866-1.65ZM.322 9.163l14.515 14.515c-.71.172-1.443.282-2.195.322L0 11.358a12 12 0 0 1 .322-2.195Zm-.17 4.862 9.823 9.824a12.02 12.02 0 0 1-9.824-9.824Z"/></svg>'
local GITHUB = '<svg viewBox="0 0 16 16" width="13" height="13" fill="currentColor"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>'

local drawn: { [string]: string } = {} -- the icon each node has

local function draw_pr(ui, key: string, state: string)
	if drawn[key] ~= state then
		drawn[key] = state
		ui.svg(key, PR_ICONS[state])
	end
end

-- Under a tab's PR icon when it has several: each state's share of a 16 by 2 bar, colored by
-- side.css's .s- rules.
local function state_bar(prs: { Pr }): string
	local counts = {}
	for _, pr in prs do
		counts[pr.state] = (counts[pr.state] or 0) + 1
	end
	local parts, at = {}, 0
	for _, s in SHOWN_STATES do
		local c = counts[s[1]]
		if c then
			local w = 16 * c / #prs
			table.insert(parts, string.format('<rect class="s-%s" x="%g" width="%g" height="2" rx="1"/>', s[1], at, math.max(w - 1, 1)))
			at += w
		end
	end
	return '<svg viewBox="0 0 16 2" width="16" height="2">' .. table.concat(parts) .. "</svg>"
end

local TIP_MS = 350
local SUB_MS = 250
local over: string? = nil -- the row key under the pointer
local tip_timer: number? = nil
local tip_open = false

-- The open right-click menu of a tab: its row, its items, and the item whose submenu is open.
local menu: { key: string, items: { any }, sub: number?, focus: string, left: {}? }? = nil
local sub_timer: number? = nil

local function hide_menu(ui)
	if sub_timer then
		ui.cancel(sub_timer)
		sub_timer = nil
	end
	if menu then
		ui.remove("menu")
		menu = nil
	end
end

local function hide_tip(ui)
	if tip_timer then
		ui.cancel(tip_timer)
		tip_timer = nil
	end
	if tip_open then
		ui.remove("tip")
		tip_open = false
	end
end

local function fill_tip(ui)
	local row = over and tabs[over]
	if not tip_open or not row then
		return
	end
	local t = row.tab
	ui.text("tip:name", t.label)
	ui.text("tip:keys", t.keys)
	ui.classes("tip:keys", if t.keys == "" then "gone" else "tip-keys")
	local mine = if usage and usage.id == t.id then usage else nil
	local path = if mine and mine.path then mine.path else t.path
	ui.text("tip:path", path)
	ui.classes("tip:path", if path == "" then "gone" else "tip-path")
	ui.classes("tip:draft", if t.draft then "tip-draft" else "gone")
	for name, value in { cpu = if mine then mine.cpu else "–", ram = if mine then mine.memory else "–" } do
		ui.text("tip:" .. name .. ":v", value)
		ui.attr("tip:" .. name, "aria-label", string.upper(name) .. " " .. value)
	end
end

local function show_tip(ui, key: string)
	tip_timer = nil
	if over ~= key or not tabs[key] then
		return
	end
	tip_open = true
	local stale = {}
	for k in drawn do
		if string.sub(k, 1, 4) == "tip:" then
			table.insert(stale, k)
		end
	end
	for _, k in stale do
		drawn[k] = nil
	end
	local t = tabs[key].tab
	ui.el("tip", "", "div")
	ui.classes("tip", "tip")
	ui.attr("tip", "role", "tooltip")
	for _, part in { { "tip:top", "tip", "div", "tip-top" }, { "tip:name", "tip:top", "span", "tip-name" },
		{ "tip:keys", "tip:top", "span", "tip-keys" }, { "tip:path", "tip", "div", "tip-path" } } do
		ui.el(part[1], part[2], part[3])
		ui.classes(part[1], part[4])
	end
	ui.el("tip:prs", "tip", "div")
	ui.classes("tip:prs", if #t.prs > 0 then "tip-prs" else "gone")
	local shown_prs = math.min(#t.prs, MAX_TIP_PRS)
	for i = 1, shown_prs do
		local pr = t.prs[i]
		local block = "tip:pr:" .. i
		ui.el(block, "tip:prs", "div")
		ui.classes(block, "tip-pr-block")
		local row_key = block .. ":row"
		ui.el(row_key, block, "span")
		ui.classes(row_key, "tip-pr s-" .. pr.state)
		local icon = row_key .. ":i"
		ui.el(icon, row_key, "span")
		ui.classes(icon, "tip-pr-i")
		draw_pr(ui, icon, pr.state)
		ui.el(row_key .. ":st", row_key, "span")
		ui.classes(row_key .. ":st", "pr-dot u-" .. pr.status)
		local value = row_key .. ":v"
		ui.el(value, row_key, "span")
		ui.classes(value, "tip-pr-v")
		ui.text(value, "#" .. pr.number .. " " .. pr.title)
		local line = block .. ":line"
		ui.el(line, block, "div")
		ui.classes(line, "tip-line")
		ui.text(line, STATUS_NAMES[pr.status] .. (if pr.line ~= "" then " · " .. pr.line else ""))
		for j, text in failed_lines(pr) do
			local line = block .. ":f" .. j
			ui.el(line, block, "div")
			ui.classes(line, "tip-line bad")
			ui.text(line, text)
		end
	end
	if #t.prs > shown_prs then
		ui.el("tip:pr-more", "tip:prs", "div")
		ui.classes("tip:pr-more", "tip-line")
		ui.text("tip:pr-more", "+" .. (#t.prs - shown_prs) .. " more; click the PR icon for the list")
	end
	ui.el("tip:tks", "tip", "div")
	ui.classes("tip:tks", if #t.tickets > 0 then "tip-tks" else "gone")
	for i, ticket in t.tickets do
		local row_key = "tip:tk:" .. i
		ui.el(row_key, "tip:tks", "div")
		ui.classes(row_key, "tip-pr tip-ticket")
		local icon = row_key .. ":i"
		ui.el(icon, row_key, "span")
		ui.classes(icon, "tip-pr-i")
		ui.svg(icon, LINEAR)
		local value = row_key .. ":v"
		ui.el(value, row_key, "span")
		ui.classes(value, "tip-pr-v")
		ui.text(value, ticket.id .. (if ticket.title ~= "" then " " .. ticket.title else ""))
	end
	for _, part in { { "tip:draft", "tip", "div", "gone" }, { "tip:draft:i", "tip:draft", "span", "tip-pen" },
		{ "tip:draft:v", "tip:draft", "span", "" },
		{ "tip:use", "tip", "div", "tip-use" }, { "tip:cpu", "tip:use", "span", "tip-fig" }, { "tip:ram", "tip:use", "span", "tip-fig" },
		{ "tip:cpu:i", "tip:cpu", "span", "tip-ico" }, { "tip:cpu:v", "tip:cpu", "span", "tip-v" },
		{ "tip:ram:i", "tip:ram", "span", "tip-ico" }, { "tip:ram:v", "tip:ram", "span", "tip-v" } } do
		ui.el(part[1], part[2], part[3])
		ui.classes(part[1], part[4])
	end
	ui.icon("tip:draft:i", "pen")
	ui.text("tip:draft:v", "Unsent draft")
	ui.icon("tip:cpu:i", "cpu")
	ui.icon("tip:ram:i", "ram")
	fill_tip(ui)
	ui.layer("tip", "tooltip")
	ui.anchor("tip", key, { side = "right", gap = 10 })
end

-- What decides which nodes exist; anything else only updates them in place. A folded
-- session keeps its rows, so side.css can animate it.
local function shape_of(model: Model): string
	local parts = {}
	for _, g in model.groups do
		table.insert(parts, "g" .. g.id)
		for _, t in g.tabs do
			table.insert(parts, t.id .. ":" .. #t.tickets)
		end
	end
	return table.concat(parts, ",")
end

-- A working chat shows only its moving dots; an unread mark waits until it stops.
local function shows_unread(t: Tab): boolean
	return t.unread and t.state ~= "working"
end

local function dot_classes(t: Tab): string
	return (if shows_unread(t) then " unread" else "") .. (if t.state ~= "" then " " .. t.state else "")
end

-- Only sends classes that changed: Tern adds its own to a row while it is dragged.
local classes_of: { [string]: string } = {}
local function set_classes(ui, key: string, classes: string)
	if classes_of[key] ~= classes then
		classes_of[key] = classes
		ui.classes(key, classes)
	end
end

local function fill(ui, model: Model)
	groups, tabs, heads, usage = model.groups, {}, {}, model.usage
	diff_pref = model.diff or "linear"
	show_tickets = model.tickets ~= false
	show_diff = model.diff_button ~= false
	hidden_states = model.hidden or {}
	for _, g in model.groups do
		heads["head:" .. g.id] = g
		ui.text("name:" .. g.id, g.name)
		set_classes(ui, "group:" .. g.id, if g.collapsed then "group collapsed" else "group")
		ui.classes("lock:" .. g.id, if g.locked then "lock on" else "lock")
		-- A folded session still shows that something inside wants you.
		local unread, waiting = false, false
		for i, t in g.tabs do
			unread = unread or shows_unread(t)
			waiting = waiting or t.state == "waiting"
			local key = "tab:" .. t.id
			tabs[key] = { tab = t, group = g, index = i }
			set_classes(
				ui,
				key,
				"row" .. dot_classes(t) .. (if t.active then " active" else "")
					.. (if t.color ~= "" then " tint c-" .. t.color else "")
			)
			ui.text("label:" .. t.id, t.label)
			for i, ticket in t.tickets do
				if i <= MAX_TICKETS then
					local prefix = t.id .. ":" .. i
					set_classes(ui, "tk:" .. prefix, "tk on")
					ui.text("tkn:" .. prefix, "#" .. (string.match(ticket.id, "%d+$") or ""))
				end
			end
			if #t.tickets > MAX_TICKETS then
				ui.text("tkm:" .. t.id, "+" .. (#t.tickets - MAX_TICKETS))
			end
			local has_prs = #t.prs > 0
			set_classes(ui, "df:" .. t.id, if has_prs and show_diff then "df on" else "df")
			if has_prs then
				local first = t.prs[1] -- the easiest to unblock
				set_classes(ui, "pr:" .. t.id, "pr on s-" .. first.state)
				draw_pr(ui, "pri:" .. t.id, first.state)
				set_classes(ui, "prdot:" .. t.id, "pr-dot u-" .. first.status)
				local several = #t.prs > 1
				set_classes(ui, "prbar:" .. t.id, if several then "pr-bar" else "pr-bar gone")
				local bar = if several then state_bar(t.prs) else ""
				if several and drawn["prbar:" .. t.id] ~= bar then
					drawn["prbar:" .. t.id] = bar
					ui.svg("prbar:" .. t.id, bar)
				end
				-- Hidden text, not aria-label: Tern shows an aria-label as a tooltip over the hover card.
				ui.text("prl:" .. t.id, if several then
					"Open list of " .. #t.prs .. " pull requests, first #" .. first.number .. ", " .. STATUS_NAMES[first.status]
				else
					"Open pull request " .. first.number .. ", " .. STATUS_NAMES[first.status] .. (if first.line ~= "" then ", " .. first.line else ""))
			else
				set_classes(ui, "pr:" .. t.id, "pr")
			end
			set_classes(ui, "draft:" .. t.id, if t.draft then "draft on" else "draft")
			ui.attr(key, "aria-label", t.label .. (if t.state == "working" then ", working" elseif t.unread then ", unread" else "")
				.. (if t.draft then ", unsent draft" else ""))
		end
		set_classes(
			ui,
			"head:" .. g.id,
			"head" .. (if g.collapsed and unread then " unread" else "")
				.. (if g.collapsed and waiting then " waiting" else "")
		)
		ui.attr("head:" .. g.id, "aria-expanded", if g.collapsed then "false" else "true")
	end
end

local function add(ui, key: string, parent: string, tag: string, class: string?)
	ui.el(key, parent, tag)
	if class then
		ui.classes(key, class)
	end
end

local function build(ui, model: Model)
	hide_tip(ui)
	hide_menu(ui)
	classes_of = {}
	drawn = {}
	if shape ~= "" then
		ui.remove("root")
	end
	shape = shape_of(model)
	if shape == "" then
		return
	end
	add(ui, "root", "", "div", "chats")
	for _, g in model.groups do
		add(ui, "group:" .. g.id, "root", "div")
		local head = "head:" .. g.id
		add(ui, head, "group:" .. g.id, "button")
		ui.bind(head, "click")
		ui.bind(head, "contextmenu")
		ui.bind(head, "drop")
		add(ui, "chev:" .. g.id, head, "span", "chev")
		ui.icon("chev:" .. g.id, "chev-r")
		add(ui, "name:" .. g.id, head, "span", "name")
		add(ui, "lock:" .. g.id, head, "span")
		ui.icon("lock:" .. g.id, "lock")
		add(ui, "gdot:" .. g.id, head, "span", "dot")
		add(ui, "new:" .. g.id, head, "span", "act new")
		ui.icon("new:" .. g.id, "plus")
		ui.attr("new:" .. g.id, "role", "button")
		ui.attr("new:" .. g.id, "aria-label", "New tab in " .. g.name)
		add(ui, "items:" .. g.id, "group:" .. g.id, "div", "items")
		add(ui, "rows:" .. g.id, "items:" .. g.id, "div", "rows")
		ui.bind("rows:" .. g.id, "drop")
		ui.attr("rows:" .. g.id, "data-drop-accept", "tab:")
		for _, t in g.tabs do
			local key = "tab:" .. t.id
			add(ui, key, "rows:" .. g.id, "button")
			ui.bind(key, "click")
			ui.bind(key, "contextmenu")
			ui.bind(key, "pointerenter")
			ui.bind(key, "pointerleave")
			ui.bind(key, "pointerdown")
			ui.bind(key, "pointerup")
			ui.drag(key, "tab:" .. t.id, { axis = "y" })
			ui.bind(key, "drop") -- splits land on a row, tabs between rows
			ui.attr(key, "data-drop-accept", "tern-pane:")
			add(ui, "dot:" .. t.id, key, "span", "dot")
			for i = 1, 3 do -- seen while it works
				add(ui, "dot" .. i .. ":" .. t.id, "dot:" .. t.id, "i")
			end
			add(ui, "label:" .. t.id, key, "span", "label")
			add(ui, "df:" .. t.id, key, "span")
			ui.attr("df:" .. t.id, "role", "button")
			add(ui, "dfi:" .. t.id, "df:" .. t.id, "span", "df-icon")
			ui.icon("dfi:" .. t.id, "diff")
			add(ui, "dfn:" .. t.id, "df:" .. t.id, "span", "df-name")
			ui.text("dfn:" .. t.id, "Diff")
			add(ui, "tks:" .. t.id, key, "span", "tickets")
			for i = 1, math.min(#t.tickets, MAX_TICKETS) do
				local prefix = t.id .. ":" .. i
				add(ui, "tk:" .. prefix, "tks:" .. t.id, "span")
				ui.attr("tk:" .. prefix, "role", "button")
				add(ui, "tkh:" .. prefix, "tk:" .. prefix, "span", "tk-logo")
				ui.svg("tkh:" .. prefix, LINEAR)
				add(ui, "tkn:" .. prefix, "tk:" .. prefix, "span", "tk-name")
			end
			if #t.tickets > MAX_TICKETS then
				add(ui, "tkm:" .. t.id, "tks:" .. t.id, "span", "tk-more")
			end
			add(ui, "pr:" .. t.id, key, "span")
			ui.attr("pr:" .. t.id, "role", "button")
			add(ui, "pri:" .. t.id, "pr:" .. t.id, "span", "pr-i")
			add(ui, "prbar:" .. t.id, "pr:" .. t.id, "span", "pr-bar gone")
			add(ui, "prdot:" .. t.id, "pr:" .. t.id, "span", "pr-dot")
			add(ui, "prl:" .. t.id, "pr:" .. t.id, "span", "sr")
			add(ui, "draft:" .. t.id, key, "span")
			ui.icon("draft:" .. t.id, "pen")
			add(ui, "close:" .. t.id, key, "span", "act close")
			ui.icon("close:" .. t.id, "x")
			ui.attr("close:" .. t.id, "role", "button")
			ui.attr("close:" .. t.id, "aria-label", "Close tab")
		end
	end
end

local function draw(ui, model: Model)
	if shape_of(model) ~= shape then
		build(ui, model)
	end
	fill(ui, model)
	fill_tip(ui)
end

local row_at = { 0, 0 } -- the right-click, in its row

local function lock_row(g: Group)
	return if g.locked then { id = "s:unlock", label = "Unlock session" } else { id = "s:lock", label = "Lock session" }
end

local function open_items(kind: string, what: string, index: number): { any }
	return {
		{ id = kind .. "=tern:" .. index, label = "Open " .. what .. " in Tern" },
		{ id = kind .. "=browser:" .. index, label = "Open " .. what .. " in browser" },
	}
end

local function target_items(): { any }
	return {
		{ id = "diff-target=linear", label = "Linear (diff in browser)", logo = LINEAR, checked = diff_pref == "linear" },
		{ id = "diff-target=github", label = "GitHub (diff in browser)", logo = GITHUB, checked = diff_pref == "github" },
		{ id = "diff-target=tern", label = "Tern (GitHub view)", checked = diff_pref == "tern" },
	}
end

-- The list a tab's PR icon opens: each PR with its state, checks and reviews; a click opens
-- it where "Open PRs in" says.
local function pr_list_items(t: Tab): { any }
	local items: { any } = {}
	for i, pr in t.prs do
		local lines = { { text = STATUS_NAMES[pr.status] .. (if pr.line ~= "" then " · " .. pr.line else "") } }
		for _, text in failed_lines(pr) do
			table.insert(lines, { text = text, bad = true })
		end
		table.insert(items, { id = "pr=" .. i, label = "#" .. pr.number .. "  " .. pr.title, state = pr.state, status = pr.status, lines = lines })
	end
	if #t.prs > 0 then
		table.insert(items, "-")
		table.insert(items, { label = "Open PRs in", items = target_items() })
	end
	return items
end

local function color_items(current: string)
	local items = {}
	for _, color in COLORS do
		table.insert(items, {
			id = "color=" .. color, color = color, checked = color == current,
			label = string.upper(string.sub(color, 1, 1)) .. string.sub(color, 2),
		})
	end
	if current ~= "" then
		table.insert(items, { id = "color=none", color = "none", label = "No color" })
	end
	return items
end

local function move_items(row)
	local items: { any } = {
		{ id = "up", label = "Move up", disabled = row.index == 1 },
		{ id = "down", label = "Move down", disabled = row.index == #row.group.tabs },
	}
	if #groups > 1 then
		table.insert(items, "-")
	end
	for _, g in groups do
		if g.id ~= row.group.id then
			table.insert(items, { id = "send=" .. g.id, label = "To " .. g.name })
		end
	end
	return items
end

local function menu_items(row): { any }
	local t = row.tab
	local items: { any } = {
		if t.unread then { id = "read", label = "Mark as read" } else { id = "unread", label = "Mark as unread" },
		"-",
	}
	if #t.prs > 0 then
		table.insert(items, { id = "pr-list", label = "Pull requests (" .. #t.prs .. ")…", logo = GITHUB })
	end
	for i, ticket in t.tickets do
		table.insert(items, { label = ticket.id, logo = LINEAR, items = open_items("ticket", "ticket", i) })
	end
	if #t.prs > 0 then
		table.insert(items, { label = "Open PRs in", items = target_items() })
	end
	if t.chat then
		table.insert(items, { id = "link", label = "Link PR or ticket…" })
	end
	table.insert(items, { id = "tickets", label = "Show Linear tickets", checked = show_tickets, toggle = true })
	table.insert(items, { id = "diff-button", label = "Show Diff button", checked = show_diff, toggle = true })
	local states: { any } = {}
	for _, s in SHOWN_STATES do
		table.insert(states, { id = "pr-state=" .. s[1], label = s[2], checked = not hidden_states[s[1]], toggle = true })
	end
	table.insert(items, { label = "Show PRs", items = states })
	if #items > 2 then
		table.insert(items, "-")
	end
	for _, item in {
		{ id = "rename", label = "Rename tab…" },
		{ label = "Color", items = color_items(t.color) },
		{ label = "Move", items = move_items(row) },
		"-",
		{ id = "s:new", label = "New tab" },
		lock_row(row.group),
		"-",
		{ id = "ask-close", label = "Close tab", destructive = true, disabled = row.group.locked },
	} :: { any } do
		table.insert(items, item)
	end
	return items
end

-- Item keys are "mi:<n>" in the menu and "ms:<n>" in its submenu.
local function add_items(ui, parent: string, prefix: string, items: { any })
	for i, item in items do
		local key = prefix .. i
		if item == "-" then
			add(ui, key, parent, "div", "menu-line")
		else
			add(ui, key, parent, "button", "menu-item" .. (if item.destructive then " bad" else "") .. (if item.disabled then " off" else "")
				.. (if item.lines then " tall" else ""))
			ui.attr(key, "role", if item.toggle then "menuitemcheckbox" elseif item.checked ~= nil then "menuitemradio" else "menuitem")
			ui.bind(key, "pointerenter")
			ui.bind(key, "click")
			if item.disabled then
				ui.attr(key, "aria-disabled", "true")
			end
			if item.color then
				add(ui, key .. ":dot", key, "span", "swatch c-" .. item.color)
			end
			if item.state then
				add(ui, key .. ":logo", key, "span", "menu-logo pr-state s-" .. item.state)
				ui.svg(key .. ":logo", PR_ICONS[item.state])
				add(ui, key .. ":st", key, "span", "pr-dot u-" .. item.status)
			elseif item.logo then
				add(ui, key .. ":logo", key, "span", "menu-logo")
				ui.svg(key .. ":logo", item.logo)
			end
			local text = key
			if item.lines then
				text = key .. ":col"
				add(ui, text, key, "span", "menu-col")
			end
			add(ui, key .. ":name", text, "span", "menu-name")
			ui.text(key .. ":name", item.label)
			for j, line in item.lines or {} do
				add(ui, key .. ":l" .. j, text, "span", "menu-sub" .. (if line.bad then " bad" else ""))
				ui.text(key .. ":l" .. j, line.text)
			end
			if item.checked ~= nil then
				ui.attr(key, "aria-checked", if item.checked then "true" else "false")
			end
			if item.checked ~= nil or item.items then
				-- an unchecked toggle keeps its check, hidden, to show it when clicked
				add(ui, key .. ":end", key, "span", if item.checked == false then "menu-end unchecked" else "menu-end")
				ui.icon(key .. ":end", if item.items then "chev-r" else "check")
			end
			if item.items then
				ui.attr(key, "aria-haspopup", "menu")
			end
		end
	end
end

local function focus_item(ui, key: string)
	if menu then
		menu.focus = key
		ui.focus(key)
	end
end

local function claim_keys(ui, key: string)
	for _, chord in { "escape", "up", "down", "left", "right" } do
		ui.shortcut(key, chord, chord)
	end
end

local function close_sub(ui)
	if menu and menu.sub then
		ui.classes("mi:" .. menu.sub, "menu-item")
		ui.remove("menu:sub")
		menu.sub = nil
	end
end

local function open_sub(ui, i: number)
	if not menu or menu.sub == i then
		return
	end
	close_sub(ui)
	menu.sub = i
	ui.classes("mi:" .. i, "menu-item open")
	add(ui, "menu:sub", "menu", "div", "menu")
	ui.attr("menu:sub", "role", "menu")
	ui.attr("menu:sub", "aria-label", menu.items[i].label)
	add_items(ui, "menu:sub", "ms:", menu.items[i].items)
	claim_keys(ui, "menu:sub") -- a layer of its own, so the menu's keys don't reach it
	ui.bind("menu:sub", "focusin")
	ui.bind("menu:sub", "focusout")
	ui.layer("menu:sub", "menu", { trap = "none" })
	ui.anchor("menu:sub", "mi:" .. i, { side = "right", gap = 2, dismiss = false })
end

-- Tern's own menus have no submenus here, so this one is drawn to match them.
local function show_menu(ui, key: string, row, items: { any }?, cls: string?, point: boolean?)
	hide_menu(ui)
	items = items or menu_items(row)
	menu = { key = key, items = items, sub = nil, focus = "mi:1" }
	add(ui, "menu", "", "div", "menu" .. (if cls then " " .. cls else ""))
	ui.attr("menu", "role", "menu")
	ui.attr("menu", "aria-label", row.tab.label)
	ui.bind("menu", "dismiss") -- only for presses inside the sidebar
	ui.bind("menu", "focusin")
	ui.bind("menu", "focusout")
	add(ui, "menu:back", "menu", "div", "menu-back") -- a click outside closes it
	ui.bind("menu:back", "pointerdown")
	ui.bind("menu:back", "contextmenu")
	claim_keys(ui, "menu")
	add_items(ui, "menu", "mi:", items)
	-- "modal", because only then does it take the keyboard from the terminal.
	ui.layer("menu", "menu", { focus = "mi:1", trap = "modal" })
	if point then
		ui.anchor("menu", key, { side = "below", gap = 0, point = row_at })
	else
		ui.anchor("menu", key, { side = "below", gap = 0 })
	end
end

-- The next item up or down from the one in focus, skipping lines and disabled ones.
local function step(ui, by: number)
	local prefix, at = string.match(menu.focus, "^(m[is]:)(%d+)$")
	local items = if prefix == "ms:" then menu.items[menu.sub].items else menu.items
	local i = tonumber(at) :: number
	for _ = 1, #items do
		i = (i - 1 + by) % #items + 1
		if items[i] ~= "-" and not items[i].disabled then
			if prefix == "mi:" then
				close_sub(ui)
			end
			focus_item(ui, prefix .. i)
			return
		end
	end
end

local function enter_sub(ui, i: number)
	open_sub(ui, i)
	for n, item in menu.items[i].items do
		if item ~= "-" and not item.disabled then
			focus_item(ui, "ms:" .. n)
			return
		end
	end
end

local choose -- below

local function menu_event(ui, ev)
	local row = menu and tabs[menu.key]
	if not menu or not row or ev.key == "menu:back" or ev.ev == "dismiss" then
		hide_menu(ui)
		return
	end
	if ev.ev == "focusin" then
		menu.left = nil
		return
	elseif ev.ev == "focusout" then
		-- Focus moving between items comes straight back; a press in a pane takes it away.
		local left = {}
		menu.left = left
		ui.after(0, function(later)
			if menu and menu.left == left then
				hide_menu(later)
			end
		end)
		return
	end
	local prefix, at = string.match(if ev.ev == "shortcut" then menu.focus else ev.key, "^(m[is]:)(%d+)$")
	local i = tonumber(at)
	if not i then
		return
	end
	local in_sub = prefix == "ms:"
	local item = if in_sub then menu.sub and menu.items[menu.sub].items[i] else menu.items[i]
	if not item then
		return
	end
	if ev.ev == "pointerenter" then
		if sub_timer then
			ui.cancel(sub_timer)
			sub_timer = nil
		end
		if not item.disabled then
			focus_item(ui, ev.key)
		end
		if in_sub or menu.sub == i then
			return
		end
		local function follow(later)
			sub_timer = nil
			if item.items then
				open_sub(later, i)
			else
				close_sub(later)
			end
		end
		if menu.sub then
			sub_timer = ui.after(SUB_MS, follow) -- time to cross other items on the way to the submenu
		else
			follow(ui)
		end
	elseif ev.ev == "click" and not item.disabled then
		if item.items then
			open_sub(ui, i)
		elseif item.toggle then
			-- A checkbox flips in place, so several can change before the menu closes.
			item.checked = not item.checked
			ui.attr(ev.key, "aria-checked", if item.checked then "true" else "false")
			ui.classes(ev.key .. ":end", if item.checked then "menu-end" else "menu-end unchecked")
			choose(ui, menu.key, row, item.id)
		else
			local key = menu.key
			hide_menu(ui)
			choose(ui, key, row, item.id)
		end
	elseif ev.ev == "shortcut" then
		if ev.value == "up" or ev.value == "down" then
			step(ui, if ev.value == "up" then -1 else 1)
		elseif ev.value == "right" and not in_sub and item.items then
			enter_sub(ui, i)
		elseif in_sub and (ev.value == "left" or ev.value == "escape") then
			local parent = menu.sub
			close_sub(ui)
			focus_item(ui, "mi:" .. parent)
		elseif ev.value == "escape" then
			hide_menu(ui)
		end
	end
end

local function ask_close(ui, key: string, row)
	if not row.tab.running or row.group.locked then -- a locked session refuses with a toast
		ui.send(key, "close", row.tab.id)
		return
	end
	ui.confirm(key, {
		title = "Close “" .. row.tab.label .. "”?",
		message = "Something is still running in it, and closing ends it.",
		confirm = "Close tab",
		destructive = true,
		default = "cancel",
	})
end

local middle_down: string? = nil -- the row a middle press began on

local function tab_event(ui, ev, row)
	local id = row.tab.id
	if ev.ev == "pointerenter" then
		hide_tip(ui)
		over = ev.key
		tip_timer = ui.after(TIP_MS, function(later)
			show_tip(later, ev.key)
		end)
		ui.send(ev.key, "hover", id)
		return
	elseif ev.ev == "pointerleave" then
		if over == ev.key then
			hide_tip(ui)
			over = nil
		end
		ui.send(ev.key, "unhover", id)
		return
	end
	if ev.ev == "click" or ev.ev == "contextmenu" or ev.ev == "pointerdown" then
		hide_tip(ui) -- a press may start a drag
	end
	if ev.ev == "pointerdown" then
		middle_down = if ev.button == "middle" then ev.key else nil
	elseif ev.ev == "pointerup" then
		if ev.button == "middle" and middle_down == ev.key then
			ask_close(ui, ev.key, row)
		end
	elseif ev.ev == "click" then
		if ev.target == "close:" .. id then
			ask_close(ui, ev.key, row)
		elseif #row.tab.prs > 0 and (ev.target == "df:" .. id or ev.target == "dfi:" .. id or ev.target == "dfn:" .. id) then
			ui.send(ev.key, "pr", id .. "\t1")
		elseif string.match(ev.target, "^tk:" .. id .. ":%d+$") or string.match(ev.target, "^tkh:" .. id .. ":%d+$")
			or string.match(ev.target, "^tkn:" .. id .. ":%d+$") then
			local index = tonumber(string.match(ev.target, ":(%d+)$")) or 1
			ui.send(ev.key, "ticket", id .. "\tbrowser:" .. index)
		elseif ev.target == "pr:" .. id or ev.target == "pri:" .. id or ev.target == "prbar:" .. id then
			if #row.tab.prs > 0 then
				local at_point = ev.x ~= nil and ev.y ~= nil
				if at_point then
					row_at = { ev.x, ev.y }
				end
				show_menu(ui, ev.key, row, pr_list_items(row.tab), "pr-menu", at_point)
			else
				ui.send(ev.key, "open", id)
			end
		else
			ui.send(ev.key, "open", id)
		end
	elseif ev.ev == "contextmenu" then
		row_at = { ev.x, ev.y }
		show_menu(ui, ev.key, row, nil, nil, true)
	elseif ev.ev == "confirm" then
		if ev.value == "confirm" then
			ui.send(ev.key, "close", id)
		end
	end
end

function choose(ui, key: string, row, value: string)
	local choice, arg = string.match(value, "^([^=]+)=?(.*)$")
	if choice == "pr-list" then
		show_menu(ui, key, row, pr_list_items(row.tab), "pr-menu", false)
	elseif choice == "ask-close" then
		ask_close(ui, key, row)
	elseif string.sub(choice, 1, 2) == "s:" then
		ui.send(key, choice, row.group.id)
	else
		ui.send(key, choice, row.tab.id .. "\t" .. arg)
	end
end

-- A tab was dropped among a session's rows, or on its name: that puts it first. Or a split
-- was, from Tern's main area: on a row it joins that tab, on a name it gets its own tab.
local function drop_event(ui, ev)
	local zone, session = string.match(ev.key, "^(%a+):(%d+)$")
	local pane = string.match(ev.value, "^tern%-pane:(%d+)")
	if pane and session and zone ~= "rows" then
		ui.send(ev.key, if zone == "tab" then "join" else "own", pane .. "\t" .. session)
		return
	end
	local id, before = string.match(ev.value, "^tab:(%d+)\t%-?%d*\t(.*)$")
	if not id or not session or zone == "tab" then
		return
	end
	if zone == "head" then
		before = "first"
	else
		before = string.match(before, "^tab:(%d+)$") or "last"
	end
	if before ~= id then
		ui.send(ev.key, "place", id .. "\t" .. session .. " " .. before)
	end
end

local function head_event(ui, ev, g: Group)
	if ev.ev == "click" then
		ui.send(ev.key, if ev.target == "new:" .. g.id then "s:new" else "s:fold", g.id)
	elseif ev.ev == "contextmenu" then
		ui.menu(ev.key, {
			{ id = "s:new", label = "New tab" },
			{ id = "s:rename", label = "Rename session…" },
			{ id = "s:folder", label = "Set folder…" },
			lock_row(g),
			"-",
			{ id = "s:fold", label = if g.collapsed then "Expand" else "Collapse" },
		}, { x = ev.clientX, y = ev.clientY })
	elseif ev.ev == "menu" and ev.value ~= "" then
		ui.send(ev.key, ev.value, g.id)
	end
end

return {
	mount = draw,
	update = draw,
	event = function(ui, ev)
		if ev.ev == "drop" then
			drop_event(ui, ev)
		elseif tabs[ev.key] then
			tab_event(ui, ev, tabs[ev.key])
		elseif ev.key == "menu" or string.find(ev.key, "^menu:") or string.find(ev.key, "^m[is]:") then
			menu_event(ui, ev)
		elseif heads[ev.key] then
			head_event(ui, ev, heads[ev.key])
		end
	end,
}
