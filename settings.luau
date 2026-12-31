-- The settings window: draws the values window.luau gives it, and sends back what you change.

type Model = { open: string, linear: boolean, folder: string, found: string, bad_folder: boolean, back_to: string, drawer: boolean, groups: { { id: string, name: string, on: boolean } } }

local drawn = false

local function add(ui, key: string, parent: string, tag: string, class: string, text: string?)
	ui.el(key, parent, tag)
	ui.classes(key, class)
	if text then
		ui.text(key, text)
	end
end

local function add_switch(ui, key: string, parent: string, class: string, name: string, hint: string?)
	add(ui, key, parent, "button", class)
	ui.attr(key, "role", "switch")
	ui.attr(key, "aria-label", name)
	ui.bind(key, "click")
	add(ui, key .. ":text", key, "span", "text")
	add(ui, key .. ":name", key .. ":text", "span", "name", name)
	if hint then
		add(ui, key .. ":hint", key .. ":text", "span", "hint", hint)
	end
	add(ui, key .. ":track", key, "span", "track")
	add(ui, key .. ":knob", key .. ":track", "span", "knob")
end

local MAIN_HINT = "The folder your dev servers run from. “Test in main checkout” switches this one."

local function add_field(ui, key: string, name: string, hint: string, placeholder: string, value: string)
	add(ui, key, "box", "div", "line")
	add(ui, key .. ":text", key, "span", "text")
	add(ui, key .. ":name", key .. ":text", "span", "name", name)
	add(ui, key .. ":hint", key .. ":text", "span", "hint", hint)
	add(ui, key .. ":field", key, "input", "field")
	ui.attr(key .. ":field", "aria-label", name)
	ui.attr(key .. ":field", "placeholder", placeholder)
	ui.attr(key .. ":field", "spellcheck", "false")
	ui.field(key .. ":field", value) -- only now, not over what is being typed
	ui.bind(key .. ":field", "input")
end

local function build(ui, model: Model)
	add(ui, "shade", "", "div", "shade") -- a click outside the box closes it
	ui.bind("shade", "click")
	add(ui, "box", "shade", "div", "box")
	ui.attr("box", "role", "dialog")
	ui.attr("box", "aria-label", "Sidebar settings")
	add(ui, "top", "box", "div", "top")
	add(ui, "title", "top", "span", "title", "Sidebar settings")
	add(ui, "close", "top", "button", "close")
	ui.icon("close", "x")
	ui.attr("close", "aria-label", "Close")
	ui.bind("close", "click")

	add(ui, "links", "box", "div", "section", "Links")
	add(ui, "open", "box", "div", "line")
	add(ui, "open:text", "open", "span", "text")
	add(ui, "open:name", "open:text", "span", "name", "Open links in")
	add(ui, "open:hint", "open:text", "span", "hint", "What a click does. The buttons and menus still offer both.")
	add(ui, "open:pick", "open", "div", "pick")
	ui.attr("open:pick", "role", "radiogroup")
	ui.attr("open:pick", "aria-label", "Open links in")
	for _, way in { { "tern", "Split" }, { "browser", "Browser" } } do
		local key = "open=" .. way[1]
		add(ui, key, "open:pick", "button", "way", way[2])
		ui.attr(key, "role", "radio")
		ui.bind(key, "click")
	end

	add_switch(ui, "linear", "box", "line", "Prioritize Linear diff over GitHub diff", "PR links open in Linear instead of GitHub.")
	add(ui, "rule", "box", "div", "rule")
	add_switch(ui, "drawer", "box", "line", "Links drawer", "Tickets, PRs, links and files of the chat you are in.")
	add(ui, "groups", "box", "div", "groups")
	for _, group in model.groups do
		add_switch(ui, "group=" .. group.id, "groups", "line", group.name)
	end

	add(ui, "rule2", "box", "div", "rule")
	add(ui, "testing", "box", "div", "section", "Testing")
	add_field(ui, "folder", "Main checkout", MAIN_HINT, if model.found ~= "" then model.found else "folder", model.folder)
	add_field(ui, "back_to", "After testing, go back to", "The branch it returns to. Leave empty for the one it was on before.",
		"previous branch", model.back_to)
end

local function draw(ui, model: Model)
	if not drawn then
		drawn = true
		build(ui, model)
	end
	for _, way in { "tern", "browser" } do
		local on = model.open == way
		ui.classes("open=" .. way, if on then "way on" else "way")
		ui.attr("open=" .. way, "aria-checked", if on then "true" else "false")
	end
	local function switch(key: string, on: boolean)
		ui.classes(key, if on then "line on" else "line")
		ui.attr(key, "aria-checked", if on then "true" else "false")
	end
	ui.text("folder:hint", if model.bad_folder then "That folder isn’t a git checkout." else MAIN_HINT)
	ui.classes("folder:hint", if model.bad_folder then "hint bad" else "hint")
	switch("linear", model.linear)
	switch("drawer", model.drawer)
	ui.classes("groups", if model.drawer then "groups" else "groups off")
	for _, group in model.groups do
		switch("group=" .. group.id, group.on)
		ui.attr("group=" .. group.id, "aria-disabled", if model.drawer then "false" else "true")
	end
end

return {
	mount = draw,
	update = draw,
	event = function(ui, ev)
		if ev.key == "shade" then
			if ev.target == "shade" then
				ui.send(ev.key, "set", "close")
			end
		elseif ev.ev == "input" then
			ui.send(ev.key, "set", string.gsub(ev.key, ":field$", "=") .. (ev.value or ""))
		elseif ev.ev == "click" then
			ui.send(ev.key, "set", ev.key)
		end
	end,
}
