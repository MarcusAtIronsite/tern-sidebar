-- The panel itself: draws the model from window.luau, one row per tab, and its menus.

type Tab = {
	id: string, label: string, color: string, state: string, path: string, keys: string,
	running: boolean, unread: boolean, active: boolean, draft: boolean,
	chat: boolean, ticket: string, ticket_title: string, pr: { number: number, title: string, state: string, badge: string, line: string }?,
}
type Group = { id: string, name: string, locked: boolean, collapsed: boolean, tabs: { Tab } }
type Model = { groups: { Group }, usage: { id: string, cpu: string, memory: string, path: string? }? }

local COLORS = { "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink" }
local COLOR_ROWS = { "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "none" }

local groups: { Group } = {}
local tabs: { [string]: { tab: Tab, group: Group, index: number } } = {} -- by row key
local heads: { [string]: Group } = {} -- by header key
local shape = ""
local usage: any = nil

-- Drawn after Linear's pull request icons, on a 14 by 14 grid. "merging" (in the merge queue)
-- is a guess: the open one in the merged one's color.
local function pr_svg(body: string): string
	return '<svg viewBox="0 0 14 14" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">'
		.. body .. "</svg>"
end
local CURVE = '<path d="M6.9 2.5H9.5a2 2 0 0 1 2 2V'
local START = '<circle cx="2.5" cy="2.5" r="1.7"/><path d="M2.5 4.4V13.2"/>'
local OPEN = pr_svg(START .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>')
local PR_ICONS = {
	open = OPEN,
	merging = OPEN,
	draft = pr_svg(START .. CURVE .. '6.8"/><path d="M8.5 9.8L6.9 11.5L8.5 13.2M11.6 9.8L13.2 11.5L11.6 13.2"/>'),
	closed = pr_svg('<path d="M.9 .9L4.1 4.1M4.1 .9L.9 4.1M2.5 7.3V13.2"/>' .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>'),
	merged = pr_svg('<circle cx="2.5" cy="2.5" r="1.7" fill="currentColor"/><path d="M2.5 4.4V13.2"/>' .. CURVE
		.. '9.6"/><circle cx="11.5" cy="11.5" r="1.7" fill="currentColor"/>'),
}
-- Linear's logo, from simple-icons.
local LINEAR = '<svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M2.886 4.18A11.982 11.982 0 0 1 11.99 0C18.624 0 24 5.376 24 12.009c0 3.64-1.62 6.903-4.18 9.105L2.887 4.18ZM1.817 5.626l16.556 16.556c-.524.33-1.075.62-1.65.866L.951 7.277c.247-.575.537-1.126.866-1.65ZM.322 9.163l14.515 14.515c-.71.172-1.443.282-2.195.322L0 11.358a12 12 0 0 1 .322-2.195Zm-.17 4.862 9.823 9.824a12.02 12.02 0 0 1-9.824-9.824Z"/></svg>'

local drawn: { [string]: string } = {} -- the icon each node has

local function draw_pr(ui, key: string, state: string)
	if drawn[key] ~= state then
		drawn[key] = state
		ui.svg(key, PR_ICONS[state])
	end
end

local TIP_MS = 350
local over: string? = nil -- the row key under the pointer
local tip_timer: number? = nil
local tip_open = false

local colors_for: string? = nil -- the row key the color menu is open for
local color_focus = "" -- the item the arrow keys are on

local function hide_colors(ui)
	if colors_for then
		ui.remove("colors")
		colors_for = nil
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
	ui.classes("tip:pr", if t.pr then "tip-pr s-" .. t.pr.state else "gone")
	ui.classes("tip:line", if t.pr and t.pr.line ~= "" then "tip-line" else "gone")
	if t.pr then
		draw_pr(ui, "tip:pr:i", t.pr.state)
		ui.text("tip:pr:v", "#" .. t.pr.number .. " " .. t.pr.title)
		ui.text("tip:line", t.pr.line)
	end
	ui.text("tip:ticket:v", t.ticket .. (if t.ticket_title ~= "" then " " .. t.ticket_title else ""))
	ui.classes("tip:ticket", if t.ticket == "" then "gone" else "tip-pr")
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
	drawn["tip:pr:i"] = nil
	ui.el("tip", "", "div")
	ui.classes("tip", "tip")
	ui.attr("tip", "role", "tooltip")
	for _, part in { { "tip:top", "tip", "div", "tip-top" }, { "tip:name", "tip:top", "span", "tip-name" },
		{ "tip:keys", "tip:top", "span", "tip-keys" }, { "tip:path", "tip", "div", "tip-path" },
		{ "tip:pr", "tip", "div", "gone" }, { "tip:pr:i", "tip:pr", "span", "tip-pr-i" }, { "tip:pr:v", "tip:pr", "span", "tip-pr-v" },
		{ "tip:line", "tip", "div", "gone" }, { "tip:ticket", "tip", "div", "gone" },
		{ "tip:ticket:i", "tip:ticket", "span", "tip-pr-i" }, { "tip:ticket:v", "tip:ticket", "span", "tip-pr-v" },
		{ "tip:draft", "tip", "div", "gone" }, { "tip:draft:i", "tip:draft", "span", "tip-pen" }, { "tip:draft:v", "tip:draft", "span", "" },
		{ "tip:use", "tip", "div", "tip-use" }, { "tip:cpu", "tip:use", "span", "tip-fig" }, { "tip:ram", "tip:use", "span", "tip-fig" },
		{ "tip:cpu:i", "tip:cpu", "span", "tip-ico" }, { "tip:cpu:v", "tip:cpu", "span", "tip-v" },
		{ "tip:ram:i", "tip:ram", "span", "tip-ico" }, { "tip:ram:v", "tip:ram", "span", "tip-v" } } do
		ui.el(part[1], part[2], part[3])
		ui.classes(part[1], part[4])
	end
	ui.svg("tip:ticket:i", LINEAR)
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
			table.insert(parts, t.id)
		end
	end
	return table.concat(parts, ",")
end

-- A working chat shows only its spinner; an unread mark waits until it stops.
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
			set_classes(ui, "tk:" .. t.id, if t.ticket ~= "" then "tk on" else "tk")
			ui.text("tkn:" .. t.id, "#" .. (string.match(t.ticket, "%d+$") or ""))
			ui.attr("tk:" .. t.id, "aria-label", "Open ticket " .. t.ticket)
			set_classes(ui, "pr:" .. t.id, if t.pr then "pr on s-" .. t.pr.state .. " b-" .. t.pr.badge else "pr")
			if t.pr then
				draw_pr(ui, "pri:" .. t.id, t.pr.state)
				ui.text("prn:" .. t.id, "#" .. t.pr.number)
				ui.attr("pr:" .. t.id, "aria-label", "Open pull request " .. t.pr.number .. ", " .. t.pr.state .. (if t.pr.line ~= "" then ", " .. t.pr.line else ""))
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
	hide_colors(ui)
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
			add(ui, "label:" .. t.id, key, "span", "label")
			add(ui, "tk:" .. t.id, key, "span")
			ui.attr("tk:" .. t.id, "role", "button")
			add(ui, "tkh:" .. t.id, "tk:" .. t.id, "span", "tk-logo")
			ui.svg("tkh:" .. t.id, LINEAR)
			add(ui, "tkn:" .. t.id, "tk:" .. t.id, "span", "tk-name")
			add(ui, "pr:" .. t.id, key, "span")
			ui.attr("pr:" .. t.id, "role", "button")
			add(ui, "pri:" .. t.id, "pr:" .. t.id, "span", "pr-i")
			add(ui, "prn:" .. t.id, "pr:" .. t.id, "span", "pr-name")
			add(ui, "prb:" .. t.id, "pr:" .. t.id, "span", "pr-b")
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

local menu_at = { x = 0, y = 0 } -- the right-click, in the window
local row_at = { 0, 0 } -- and in its row

local function lock_row(g: Group)
	return if g.locked then { id = "s:unlock", label = "Unlock session" } else { id = "s:lock", label = "Lock session" }
end

local function tab_menu(ui, key: string, row)
	local t = row.tab
	local items: { any } = {
		if row.tab.unread then { id = "read", label = "Mark as read" } else { id = "unread", label = "Mark as unread" },
		"-",
	}
	if t.pr then
		table.insert(items, { id = "pr", label = "Open PR #" .. t.pr.number })
	end
	if t.ticket ~= "" then
		table.insert(items, { id = "ticket", label = "Open " .. t.ticket })
	end
	if t.chat then
		table.insert(items, { id = "link", label = "Link PR or ticket…" })
		table.insert(items, "-")
	end
	for _, item in {
		{ id = "rename", label = "Rename tab…" },
		{ id = "colors", label = "Color…" },
		{ id = "move", label = "Move…" },
		"-",
		{ id = "s:new", label = "New tab" },
		lock_row(row.group),
		"-",
		{ id = "ask-close", label = "Close tab", destructive = true, disabled = row.group.locked },
	} :: { any } do
		table.insert(items, item)
	end
	ui.menu(key, items, menu_at)
end

-- Tern's menus only take text, so the colors get a small menu of their own, with dots.
local function color_menu(ui, key: string, row)
	hide_colors(ui)
	colors_for = key
	add(ui, "colors", "", "div", "colors")
	ui.attr("colors", "role", "menu")
	ui.attr("colors", "aria-label", "Tab color")
	ui.bind("colors", "dismiss")
	add(ui, "colors:back", "colors", "div", "colors-back") -- a click outside closes it
	ui.bind("colors:back", "pointerdown")
	ui.bind("colors:back", "contextmenu")
	ui.shortcut("colors", "escape", "close")
	ui.shortcut("colors", "up", "up")
	ui.shortcut("colors", "down", "down")
	color_focus = "color:" .. (if row.tab.color ~= "" then row.tab.color else COLORS[1])
	for _, color in COLOR_ROWS do
		if color ~= "none" or row.tab.color ~= "" then
			local item = "color:" .. color
			local on = color == row.tab.color
			add(ui, item, "colors", "button", "color c-" .. color)
			ui.attr(item, "role", "menuitemradio")
			ui.attr(item, "aria-checked", if on then "true" else "false")
			ui.bind(item, "click")
			add(ui, item .. ":dot", item, "span", "swatch")
			add(ui, item .. ":name", item, "span", "color-name")
			ui.text(item .. ":name", if color == "none" then "No color" else string.upper(string.sub(color, 1, 1)) .. string.sub(color, 2))
			if on then
				add(ui, item .. ":on", item, "span", "color-on")
				ui.icon(item .. ":on", "check")
			end
		end
	end
	-- "modal", because only then does it take the keyboard from the terminal.
	ui.layer("colors", "menu", { focus = color_focus, trap = "modal" })
	ui.anchor("colors", key, { side = "below", gap = 0, point = row_at })
end

local function color_event(ui, ev)
	local key = colors_for
	local row = key and tabs[key]
	if ev.ev == "click" and key and row then
		local color = string.sub(ev.key, #"color:" + 1)
		hide_colors(ui)
		ui.send(key, "color", row.tab.id .. "\t" .. color)
	elseif ev.key == "colors:back" or ev.ev == "dismiss" or ev.value == "close" then
		hide_colors(ui)
	elseif ev.ev == "shortcut" and row then
		local count = if row.tab.color ~= "" then #COLOR_ROWS else #COLORS
		local at = table.find(COLOR_ROWS, string.sub(color_focus, #"color:" + 1)) or 1
		at = (at - 1 + (if ev.value == "up" then -1 else 1)) % count + 1
		color_focus = "color:" .. COLOR_ROWS[at]
		ui.focus(color_focus)
	end
end

local function move_menu(ui, key: string, row)
	local items: { any } = {
		{ id = "up", label = "Move up", disabled = row.index == 1 },
		{ id = "down", label = "Move down", disabled = row.index == #row.group.tabs },
	}
	local first = true
	for _, g in groups do
		if g.id ~= row.group.id then
			if first then
				table.insert(items, "-")
				first = false
			end
			table.insert(items, { id = "send=" .. g.id, label = "To " .. g.name })
		end
	end
	ui.menu(key, items, menu_at)
end

-- A menu opened while the one before it is still answering never answers itself.
local function next_menu(ui, key: string, open)
	ui.after(60, function(later)
		if tabs[key] then
			open(later, key, tabs[key])
		end
	end, key)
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
		elseif row.tab.ticket ~= "" and (ev.target == "tk:" .. id or ev.target == "tkh:" .. id or ev.target == "tkn:" .. id) then
			ui.send(ev.key, "ticket", id)
		elseif row.tab.pr and (ev.target == "pr:" .. id or ev.target == "pri:" .. id or ev.target == "prn:" .. id or ev.target == "prb:" .. id) then
			ui.send(ev.key, "pr", id)
		else
			ui.send(ev.key, "open", id)
		end
	elseif ev.ev == "contextmenu" then
		menu_at = { x = ev.clientX, y = ev.clientY }
		row_at = { ev.x, ev.y }
		tab_menu(ui, ev.key, row)
	elseif ev.ev == "confirm" then
		if ev.value == "confirm" then
			ui.send(ev.key, "close", id)
		end
	elseif ev.ev == "menu" and ev.value ~= "" then
		local choice, arg = string.match(ev.value, "^([^=]+)=?(.*)$")
		if choice == "colors" then
			color_menu(ui, ev.key, row) -- in this event, so it can take the keyboard
		elseif choice == "move" then
			next_menu(ui, ev.key, move_menu)
		elseif choice == "ask-close" then
			ask_close(ui, ev.key, row)
		elseif string.sub(choice, 1, 2) == "s:" then
			ui.send(ev.key, choice, row.group.id)
		else
			ui.send(ev.key, choice, id .. "\t" .. arg)
		end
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
		elseif string.sub(ev.key, 1, 6) == "colors" or string.sub(ev.key, 1, 6) == "color:" then
			color_event(ui, ev)
		elseif heads[ev.key] then
			head_event(ui, ev, heads[ev.key])
		end
	end,
}
