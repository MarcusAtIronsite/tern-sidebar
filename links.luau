-- Which pull request and ticket each chat is about, and how the pull request is doing.
-- Links are kept by pane id. A chat's branch is read with git, and GitHub is asked through `gh`.

local LINEAR = "https://linear.app/ironsite/issue/"
local TEAM = "SW" -- the ticket prefix, in upper case

local GIT_S = 5
local GITHUB_S = 60
local STALE_S = 15 -- a hover asks again after this
local BUSY_S = 12 -- a chat that worked this recently may be the one that switched the branch

-- kind: "manual" (set by hand), "branch" (it switched the shared checkout to it), "worktree",
-- or "title" (its name has a ticket). kind "manual" with no targets means no link at all.
-- A manual link may name several PRs and tickets; targets holds them. Older manual links
-- kept a single repo/pr/ticket directly on the link and are still read.
type Target = { repo: string?, pr: number?, ticket: string? }
type Link = {
	kind: string, repo: string?, branch: string?, oid: string?, ticket: string?, pr: number?,
	targets: { Target }?,
}
type Repo = { repo: string?, top: string, main: boolean, branch: string?, oid: string }

local links: { [string]: Link } = tern.kv.get("links") or {}
-- Branches each pane's omp session (or its subagents) committed to, as the pr-watch
-- extension records them. Not saved: read again from pr-watch's registry.
local worked: { [string]: { { repo: string, branch: string } } } = {}
local repos: { [string]: Repo } = {} -- by folder
local last_branch: { [string]: string } = {} -- of each shared checkout
local busy_at: { [string]: number } = {}
local found: { [string]: any } = {} -- a request's key → its pull request, or false
local titles: { [string]: string } = {} -- of tickets, as Linear's comments on pull requests give them
local asked = "" -- the requests of the last answer
local git_at, github_at = 0, 0
local git_busy, github_busy = false, false

local M = {}

local function same_targets(a: { Target }?, b: { Target }?): boolean
	local na, nb = if a then #a else 0, if b then #b else 0
	if na ~= nb then
		return false
	end
	for i = 1, na do
		local x, y = a[i], b[i]
		if x.repo ~= y.repo or x.pr ~= y.pr or x.ticket ~= y.ticket then
			return false
		end
	end
	return true
end

local function same(a: Link?, b: Link): boolean
	return a ~= nil and a.kind == b.kind and a.repo == b.repo and a.branch == b.branch
		and a.oid == b.oid and a.ticket == b.ticket and a.pr == b.pr and same_targets(a.targets, b.targets)
end

local function set(pane: string, link: Link?)
	if link and same(links[pane], link) then
		return
	end
	links[pane] = link
	tern.kv.set("links", links)
end

local function ticket_in(text: string?): string?
	local n = string.match(" " .. string.upper(text or ""), "%W" .. TEAM .. "%-(%d+)")
	return if n then TEAM .. "-" .. n else nil
end

-- A worktree's folder is often named after its ticket, like ironsite-sw5841.
local function ticket_of_folder(path: string): string?
	local name = string.upper(string.match(path, "([^/]+)/*$") or "")
	local n = string.match(name, "%W" .. TEAM .. "%-?(%d%d+)")
	return if n then TEAM .. "-" .. n else nil
end

local function own_branch(branch: string?): boolean
	return branch ~= nil and branch ~= "main" and branch ~= "master" and branch ~= "develop"
end

-- Works out a chat's link from where it is, then from its name; otherwise it keeps the one it has.
local function detect(pane: string, cwd: string, title: string)
	local old = links[pane]
	if old and old.kind == "manual" then
		return
	end
	local at = repos[cwd]
	if at and not at.main then
		local ticket = ticket_of_folder(at.top)
		if own_branch(at.branch) then
			set(pane, {
				kind = "worktree", repo = at.repo, branch = at.branch,
				ticket = ticket_in(at.branch) or ticket or ticket_in(title),
			})
			return
		elseif not at.branch then
			set(pane, { kind = "worktree", repo = at.repo, oid = if ticket then nil else at.oid, ticket = ticket })
			return
		end
	end
	if old and old.kind == "branch" then
		return
	end
	local ticket = ticket_in(title)
	if ticket and at then
		set(pane, { kind = "title", repo = at.repo, ticket = ticket })
	end
end

-- The shared checkout's branch says nothing about the chats in it, except to the one that
-- was working when it changed.
local function branch_changed(top: string, at: Repo, chats)
	local worked = nil
	for _, chat in chats do
		local there = repos[chat.cwd]
		if there and there.top == top and os.time() - (busy_at[chat.pane] or 0) <= BUSY_S then
			if worked then
				return -- two could have done it
			end
			worked = chat.pane
		end
	end
	if worked and not (links[worked] and links[worked].kind == "manual") then
		set(worked, { kind = "branch", repo = at.repo, branch = at.branch, ticket = ticket_in(at.branch) })
	end
end

local GIT = [[for d in "$@"; do
	r=$(/usr/bin/git -C "$d" rev-parse --path-format=absolute --show-toplevel --git-dir --git-common-dir HEAD --abbrev-ref HEAD 2>/dev/null) || continue
	u=$(/usr/bin/git -C "$d" config --get remote.origin.url)
	printf '%s\n%s\n%s\n\n' "$d" "$r" "$u"
done]]

local function read_git(chats)
	local command, seen = { "/bin/sh", "-c", GIT, "git" }, {}
	for _, chat in chats do
		if chat.cwd ~= "" and not seen[chat.cwd] then
			seen[chat.cwd] = true
			table.insert(command, chat.cwd)
		end
	end
	if #command == 4 then
		return
	end
	git_busy = true
	tern.process.run(command, { timeout_ms = 10000 }, function(result)
		git_busy = false
		local now = {}
		for block in string.gmatch(result.stdout or "", "(.-)\n\n") do
			local dir, top, git, common, oid, branch, url = string.match(
				block, "^\n*([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]+)\n?([^\n]*)"
			)
			if dir then
				local repo = string.match(url, "github%.com[:/]+([%w%-_.]+/[%w%-_.]+)")
				now[dir] = {
					repo = if repo then string.gsub(repo, "%.git$", "") else nil,
					top = top, main = git == common, oid = oid,
					branch = if branch == "HEAD" then nil else branch,
				}
			end
		end
		repos = now
		local checked = {}
		for _, at in now do
			if at.main and not checked[at.top] then
				checked[at.top] = true
				local before, branch = last_branch[at.top], at.branch or ""
				last_branch[at.top] = branch
				if before and before ~= branch and own_branch(at.branch) then
					branch_changed(at.top, at, chats)
				end
			end
		end
	end)
end

-- What to ask GitHub for a link: each request has a key, its query, and the link to match
-- the answer with. A link can ask about several things at once (a worktree's branch and its
-- ticket, or each of a manual link's targets), so a stack of PRs all show up.
local function request(link: Link): { { key: string, query: string, link: Link } }
	local out: { { key: string, query: string, link: Link } } = {}
	local seen: { [string]: boolean } = {}
	local q = tern.json.encode
	local function add(key: string, query: string, one: Link)
		if not seen[key] then
			seen[key] = true
			table.insert(out, { key = key, query = query, link = one })
		end
	end
	local function ask(one: Link)
		local owner, name = string.match(one.repo or "", "^([^/]+)/(.+)$")
		if not owner then
			return
		end
		local repo = "repository(owner:" .. q(owner) .. ",name:" .. q(name) .. ")"
		if one.pr then
			add("pr " .. one.repo .. " " .. one.pr, repo .. "{pullRequest(number:" .. one.pr .. "){...P}}",
				{ repo = one.repo, pr = one.pr })
		end
		if one.branch then
			add("branch " .. one.repo .. " " .. one.branch, repo .. "{pullRequests(headRefName:" .. q(one.branch)
				.. ",first:10,orderBy:{field:CREATED_AT,direction:DESC}){nodes{...P}}}",
				{ repo = one.repo, branch = one.branch })
		end
		if one.ticket then
			add("ticket " .. one.repo .. " " .. one.ticket, "search(type:ISSUE,first:10,query:"
				.. q("repo:" .. one.repo .. " is:pr " .. one.ticket) .. "){nodes{...P}}",
				{ repo = one.repo, ticket = one.ticket })
		end
		if one.oid then
			add("commit " .. one.repo .. " " .. one.oid, repo .. "{object(oid:" .. q(one.oid)
				.. "){...on Commit{associatedPullRequests(first:10){nodes{...P}}}}}",
				{ repo = one.repo, oid = one.oid })
		end
	end
	if link.targets then
		for _, target in link.targets do
			ask({ repo = target.repo or link.repo, pr = target.pr, ticket = target.ticket })
		end
	elseif link.pr or link.branch or link.ticket or link.oid then
		ask({
			repo = link.repo, pr = link.pr, branch = link.branch, ticket = link.ticket, oid = link.oid,
		})
	end
	return out
end

-- Every request for a pane: its link, plus the branches its session worked on unless
-- the user set that link by hand (a manual link is the final word).
local function pane_requests(pane: string)
	local out, seen = {}, {}
	local function push(list)
		for _, item in list do
			if not seen[item.key] then
				seen[item.key] = true
				table.insert(out, item)
			end
		end
	end
	local link = links[pane]
	if link then
		push(request(link))
	end
	if not (link and link.kind == "manual") then
		for _, one in worked[pane] or {} do
			push(request({ repo = one.repo, branch = one.branch }))
		end
	end
	return out
end

local FIELDS = [[fragment P on PullRequest{id number title url state isDraft isInMergeQueue reviewDecision mergeable headRefName headRefOid baseRefName
latestOpinionatedReviews(first:20){nodes{state}} comments(first:20){nodes{body}} reviewThreads(first:50){nodes{isResolved}} labels(first:20){nodes{name}}
commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:1){
checkRunCountsByState{state count} statusContextCountsByState{state count}}}}}}}]]

local FAILED = { FAILURE = true, ERROR = true, TIMED_OUT = true, STARTUP_FAILURE = true, ACTION_REQUIRED = true }

local function is_map(value): boolean
	return type(value) == "table"
end

-- reviewDecision is empty in a repo that doesn't require reviews, so then read them.
local function review_of(p): (string?, number)
	local decision, approvals = nil, 0
	for _, review in if is_map(p.latestOpinionatedReviews) then p.latestOpinionatedReviews.nodes else {} do
		if review.state == "CHANGES_REQUESTED" then
			decision = decision or review.state
		elseif review.state == "APPROVED" then
			approvals += 1
		end
	end
	if type(p.reviewDecision) == "string" then
		return p.reviewDecision, approvals
	end
	return decision or (if approvals > 0 then "APPROVED" else nil), approvals
end

local ENTITIES = { ["&lt;"] = "<", ["&gt;"] = ">", ["&quot;"] = '"', ["&#39;"] = "'", ["&amp;"] = "&" }

-- Linear's bot comments on a pull request with a link to each of its tickets: "SW-1234 Title".
local function read_titles(p)
	for _, comment in if is_map(p.comments) then p.comments.nodes else {} do
		if string.find(comment.body, "<!-- linear-linkback -->", 1, true) then
			for ticket, title in string.gmatch(comment.body, '<a href="https://linear%.app/[^"]+">(%u+%-%d+) ([^<]+)</a>') do
				titles[ticket] = string.gsub(title, "&#?%w+;", ENTITIES)
			end
		end
	end
end

local function summary(p, repo)
	read_titles(p)
	local state = if p.state == "MERGED" then "merged"
		elseif p.state == "CLOSED" then "closed"
		elseif p.isInMergeQueue == true then "merging"
		elseif p.isDraft == true then "draft"
		else "open"
	local parts = {} -- the icon says the state
	local checks, approved, changes, unresolved, conflicts = nil, false, false, 0, false
	local approvals, approval_at = 0, nil -- approval_at: where the line says "Approved"
	if state ~= "merged" and state ~= "closed" then
		-- GitHub works mergeable out lazily: UNKNOWN until then, read as no conflict.
		conflicts = p.mergeable == "CONFLICTING"
		local commit = is_map(p.commits) and p.commits.nodes[1]
		local rollup = commit and commit.commit.statusCheckRollup
		local rollup_state = if is_map(rollup) then rollup.state else nil
		if rollup_state == "FAILURE" or rollup_state == "ERROR" then
			checks = "fail"
			local failed = 0
			for _, list in { rollup.contexts.checkRunCountsByState, rollup.contexts.statusContextCountsByState } do
				if is_map(list) then
					for _, c in list do
						failed += if FAILED[c.state] then c.count else 0
					end
				end
			end
			table.insert(parts, if failed == 0 then "Checks failed" else failed .. (if failed == 1 then " check failed" else " checks failed"))
		elseif rollup_state == "PENDING" or rollup_state == "EXPECTED" then
			checks = "running"
			table.insert(parts, "Checks running")
		elseif rollup_state == "SUCCESS" then
			checks = "pass"
			table.insert(parts, "Checks passed")
		end
		local review
		review, approvals = review_of(p)
		local approved_text = approvals .. (if approvals == 1 then " approval" else " approvals")
		if review == "CHANGES_REQUESTED" then
			changes = true
			table.insert(parts, "Changes requested")
		elseif review == "APPROVED" then
			approved = true
			table.insert(parts, if approvals > 1 then "Approved, " .. approved_text else "Approved")
			approval_at = #parts
		elseif review == "REVIEW_REQUIRED" then
			table.insert(parts, if approvals > 0 then "Needs review, " .. approved_text else "Needs review")
		end
		-- shortcut: counts the first 50 threads only, enough for the PRs here; page if one has more.
		for _, thread in if is_map(p.reviewThreads) then p.reviewThreads.nodes else {} do
			unresolved += if thread.isResolved == false then 1 else 0
		end
		if unresolved > 0 then
			table.insert(parts, unresolved .. (if unresolved == 1 then " unresolved comment" else " unresolved comments"))
		end
	end
	-- The review minions label a draft once it is ready for you (omp-pr-watch).
	local handed = false
	for _, label in if state == "draft" and is_map(p.labels) then p.labels.nodes else {} do
		handed = handed or label.name == "ready-for-human-review"
	end
	return {
		id = p.id, number = p.number, title = p.title, url = p.url, state = state, checks = checks,
		approved = approved, changes = changes, unresolved = unresolved, conflicts = conflicts,
		facts = parts, approvals = approvals, approval_at = approval_at, handed = handed,
		ticket = ticket_in(p.title) or ticket_in(p.headRefName),
		repo = repo, base = p.baseRefName,
	}
end

-- How close a PR is to merging, easiest to unblock first: it can merge, it waits on running
-- checks, it is approved but its checks failed or it has merge conflicts, it has comments to
-- resolve, it needs approvals, it is a draft the minions handed to you, it is a draft. Ironsite's
-- Approvals check failing means it still needs approvals, whatever the reviews say, so that failure
-- alone doesn't count as failed checks.
local STATUSES = { "ready", "waiting", "ci", "conflicts", "comments", "review", "yours", "draft", "queued", "merged", "closed" }
local STATUS_RANK = {}
for i, s in STATUSES do
	STATUS_RANK[s] = i
end

-- side.luau names these "Approved, …".
local SAYS_APPROVED = { waiting = true, ci = true, conflicts = true }

-- The facts under a PR's status, less what the status already says. Built on every M.get, as
-- found keeps the summaries.
local function line_of(pr): string
	local parts = if pr.conflicts and pr.status ~= "conflicts" then { "Merge conflicts" } else {}
	for i, part in pr.facts do
		if i ~= pr.approval_at or not SAYS_APPROVED[pr.status] then
			table.insert(parts, part)
		elseif pr.approvals > 1 then
			table.insert(parts, pr.approvals .. " approvals")
		end
	end
	return table.concat(parts, " · ")
end

local function status_of(pr): string
	if pr.state == "merging" then
		return "queued"
	elseif pr.handed then
		return "yours"
	elseif pr.state ~= "open" then
		return pr.state -- draft, merged or closed
	end
	local failed = pr.failed or {}
	local needs_approval, ci_failed = not pr.approved, pr.checks == "fail" and #failed == 0 -- failures not read yet
	for _, check in failed do
		if check.name == "Approvals" then
			needs_approval = true
		else
			ci_failed = true
		end
	end
	if pr.changes then
		return "comments"
	elseif needs_approval then
		return "review"
	elseif ci_failed then
		return "ci"
	elseif pr.conflicts then
		return "conflicts"
	elseif pr.unresolved > 0 then
		return "comments"
	elseif pr.checks == "running" then
		return "waiting"
	end
	return "ready"
end

-- Sorts a list descending: easiest to unblock first, then newest.
function M.order(pr): number
	return (#STATUSES - STATUS_RANK[pr.status]) * 1e9 + pr.number
end

-- Every matching pull request; M.get sorts them.
local function pick(link: Link, answer)
	local list = answer.nodes
	if is_map(answer.pullRequest) then
		list = { answer.pullRequest }
	elseif is_map(answer.pullRequests) then
		list = answer.pullRequests.nodes
	elseif is_map(answer.object) and is_map(answer.object.associatedPullRequests) then
		list = answer.object.associatedPullRequests.nodes
	end
	local out, seen = {}, {}
	for _, p in if is_map(list) then list else {} do
		local fits = if link.pr then p.number == link.pr
			elseif link.branch then p.headRefName == link.branch
			elseif link.ticket then ticket_in(p.title) == link.ticket or ticket_in(p.headRefName) == link.ticket
			elseif link.oid then p.headRefOid == link.oid
			else nil
		if fits and p.number and not seen[p.number] then
			seen[p.number] = true
			table.insert(out, summary(p, link.repo))
		end
	end
	return out
end

local GH = 'PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" exec gh api graphql -f query="$1"'

-- The checks failing on an open PR, by its node id: name and the check's own title (the
-- Approvals check says who it waits on there). A second request, only for PRs whose checks
-- failed, because finding them means reading every check suite; five PRs a request, as
-- GitHub refuses fifteen ("Resource limits for this query exceeded").
local FAILURE_BATCH = 5
local failures: { [string]: { { name: string, title: string } } } = {}
local FAILED_RUNS = [[{...on PullRequest{commits(last:1){nodes{commit{
checkSuites(first:100){nodes{checkRuns(first:10,filterBy:{checkType:LATEST,conclusions:[FAILURE,TIMED_OUT,STARTUP_FAILURE,ACTION_REQUIRED]}){nodes{name title}}}}
status{contexts{context state description}}}}}}}]]

local function read_failures(ids: { string }, refresh)
	local parts = {}
	for i, id in ids do
		table.insert(parts, "q" .. i .. ":node(id:" .. tern.json.encode(id) .. ")" .. FAILED_RUNS)
	end
	tern.process.run({ "/bin/sh", "-c", GH, "gh", "query{" .. table.concat(parts, "\n") .. "}" }, { timeout_ms = 20000 }, function(result, later)
		local ok, answer = pcall(tern.json.decode, result.stdout)
		if not ok or not is_map(answer) or not is_map(answer.data) then
			print("GitHub didn't list failed checks", result.status, string.sub(result.stderr or "", 1, 200))
			return
		end
		for i, id in ids do
			local part = answer.data["q" .. i]
			local commit = is_map(part) and is_map(part.commits) and part.commits.nodes[1] and part.commits.nodes[1].commit
			if is_map(commit) then
				local list = {}
				for _, suite in if is_map(commit.checkSuites) then commit.checkSuites.nodes else {} do
					for _, run in if is_map(suite.checkRuns) then suite.checkRuns.nodes else {} do
						table.insert(list, { name = run.name or "", title = if type(run.title) == "string" then run.title else "" })
					end
				end
				for _, c in if is_map(commit.status) then commit.status.contexts else {} do
					if c.state == "FAILURE" or c.state == "ERROR" then
						table.insert(list, { name = c.context or "", title = if type(c.description) == "string" then c.description else "" })
					end
				end
				failures[id] = list
			end
		end
		if later then
			refresh(later)
		end
	end)
end

-- Requests per GraphQL call. A window's all at once (172 requests, 30 KB, once the worked-on
-- branches of many chats add up) times out on GitHub's side: 502, 504 or an empty body.
local GITHUB_BATCH = 20

local function read_github(wanted, refresh)
	local all = {}
	for key in wanted do
		table.insert(all, key)
	end
	github_busy = true
	github_at = os.time()
	local pending = math.ceil(#all / GITHUB_BATCH)
	for first = 1, #all, GITHUB_BATCH do
		local keys = table.move(all, first, math.min(first + GITHUB_BATCH - 1, #all), 1, {})
		local parts = {}
		for i, key in keys do
			table.insert(parts, "q" .. i .. ":" .. wanted[key].query)
		end
		local query = "query{" .. table.concat(parts, "\n") .. "}\n" .. FIELDS
		tern.process.run({ "/bin/sh", "-c", GH, "gh", query }, { timeout_ms = 20000 }, function(result, later)
			pending -= 1
			github_busy = pending > 0
			-- One bad part (a deleted repo, say) still answers the others.
			local ok, answer = pcall(tern.json.decode, result.stdout)
			if not ok or not is_map(answer) or not is_map(answer.data) then
				print("GitHub didn't answer", result.status, string.sub(result.stderr or "", 1, 200))
				return
			end
			for i, key in keys do
				local part = answer.data["q" .. i]
				if is_map(part) then
					local fine, prs = pcall(pick, wanted[key].link, part)
					if fine then
						found[key] = prs
					else
						print("couldn't read a pull request", prs)
					end
				end
			end
			local failing, seen_id = {}, {}
			for _, key in keys do
				for _, pr in if is_map(found[key]) then found[key] else {} do
					if pr.checks ~= "fail" then
						failures[pr.id or ""] = nil
					elseif pr.id and not seen_id[pr.id] then
						seen_id[pr.id] = true
						table.insert(failing, pr.id)
					end
				end
			end
			for i = 1, #failing, FAILURE_BATCH do
				read_failures(table.move(failing, i, math.min(i + FAILURE_BATCH - 1, #failing), 1, {}), refresh)
			end
			if later then
				refresh(later)
			end
		end)
	end
end

-- Called on every refresh with the chats there are: { pane, cwd, title, busy, worked }.
function M.update(chats, refresh)
	local now = os.time()
	for _, chat in chats do
		if chat.busy then
			busy_at[chat.pane] = now
		end
		detect(chat.pane, chat.cwd, chat.title)
		worked[chat.pane] = chat.worked
	end
	if not git_busy and now - git_at >= GIT_S then
		git_at = now
		read_git(chats)
	end
	local wanted, keys = {}, {}
	for _, chat in chats do
		for _, item in pane_requests(chat.pane) do
			if not wanted[item.key] then
				wanted[item.key] = { query = item.query, link = item.link }
				table.insert(keys, item.key)
			end
		end
	end
	table.sort(keys)
	local all = table.concat(keys, "\n")
	if #keys > 0 and not github_busy and (all ~= asked or now - github_at >= GITHUB_S) then
		asked = all
		read_github(wanted, refresh)
	end
end

-- The next update asks GitHub again, unless it just did.
function M.freshen()
	if os.time() - github_at >= STALE_S then
		github_at = 0
	end
end

-- Every pull request and ticket known for a pane, across all of its links and requests.
-- Returns { pr... }, { { id, title, url }... }.
function M.get(pane: number): (any, any)
	local pane_key = tostring(pane)
	local link = links[pane_key]
	local reqs = pane_requests(pane_key)
	if #reqs == 0 and not link then
		return {}, {}
	end
	local prs, seen_pr = {}, {}
	for _, item in reqs do
		local list = found[item.key]
		if is_map(list) then
			for _, pr in list do
				local id = (pr.repo or "") .. "#" .. pr.number
				if not seen_pr[id] then
					seen_pr[id] = true
					pr.failed = if pr.id then failures[pr.id] else nil
					pr.status = status_of(pr)
					pr.line = line_of(pr)
					table.insert(prs, pr)
				end
			end
		end
	end
	table.sort(prs, function(a, b)
		return M.order(a) > M.order(b)
	end)
	local tickets, seen_ticket = {}, {}
	local function add_ticket(ticket: string?)
		if ticket and not seen_ticket[ticket] then
			seen_ticket[ticket] = true
			table.insert(tickets, { id = ticket, title = titles[ticket] or "", url = LINEAR .. ticket })
		end
	end
	if link then
		if link.ticket then
			add_ticket(link.ticket)
		end
		for _, target in link.targets or {} do
			add_ticket(target.ticket)
		end
	end
	for _, pr in prs do
		add_ticket(pr.ticket)
	end
	return prs, tickets
end

function M.ticket_url(ticket: string): string
	return LINEAR .. ticket
end

-- What was typed for a link: one or more PR URLs/numbers or tickets separated by spaces or
-- commas, "none", or nothing for automatic. Returns why it can't be used, if it can't.
function M.link(pane: number, cwd: string, text: string): string?
	local key = tostring(pane)
	text = string.match(text, "^%s*(.-)%s*$") or ""
	local here = repos[cwd] and repos[cwd].repo
	if text == "" then
		set(key, nil)
		return nil
	end
	if string.lower(text) == "none" then
		set(key, { kind = "manual", targets = {} })
		return nil
	end
	local targets: { Target } = {}
	for token in string.gmatch(text, "[^%s,]+") do
		local repo, number = string.match(token, "github%.com/([%w%-_.]+/[%w%-_.]+)/pull/(%d+)")
		number = number or string.match(token, "^#?(%d+)$")
		local ticket = ticket_in(token)
		if repo and number then
			table.insert(targets, { repo = repo, pr = tonumber(number) })
		elseif number then
			if not here then
				return "This chat isn't in a GitHub repo, so paste the PR's full link"
			end
			table.insert(targets, { repo = here, pr = tonumber(number) })
		elseif ticket then
			table.insert(targets, { repo = here, ticket = ticket })
		elseif string.lower(token) == "none" then
			return "Use none alone to clear the link"
		else
			return "Use PR links or numbers, or tickets like " .. TEAM .. "-1234"
		end
	end
	if #targets == 0 then
		return "Use PR links or numbers, or tickets like " .. TEAM .. "-1234"
	end
	set(key, { kind = "manual", targets = targets })
	return nil
end

-- What the prompt starts with.
function M.typed(pane: number): string
	local link = links[tostring(pane)]
	if not link or link.kind ~= "manual" then
		return ""
	end
	if link.targets then
		local parts = {}
		for _, target in link.targets do
			if target.pr then
				table.insert(parts, "https://github.com/" .. (target.repo or link.repo or "") .. "/pull/" .. target.pr)
			elseif target.ticket then
				table.insert(parts, target.ticket)
			end
		end
		return if #parts == 0 then "none" else table.concat(parts, " ")
	end
	return if link.pr then "https://github.com/" .. link.repo .. "/pull/" .. link.pr else link.ticket or "none"
end

return M
