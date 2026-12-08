LUA_PREP = true
-- UAW Access in a match: R, the research menu.
-- The research tree as the game's own tree scene shows it, from the same data: the player script's
-- "CachedTreeDataForGUI" / "CachedPointsDataForGUI" (Research_Common.lua Update_Nodes_State).
-- Each entry: [1] path "A"/"B"/"C", [2] suite 1..4, [3] enabled, [4] completed, [5]..[11] what it unlocks
-- (tables with TitleTextID / DescriptionTextID), [12] start time (-1 when not under way),
-- [13] research time, [15] name ("Branch: Suite"), [16] cost.
-- Buying is what a click on the suite's button does (Generic_Packaged_Research_Scene.lua
-- On_Suite_Button_Clicked): Send_GUI_Network_Event("Network_Start_Research", {player, path, index}).
--   Up / Down: previous / next suite. Left / Right: previous / next branch. Home / End: first / last.
--   Tab: what the suite does (the descriptions of what it unlocks). Enter: research it. Escape or R: close.

UAWR = {open = false, items = {}, index = 1}
UAWR_VK_R = 82

function UAWR_PlayerScript()
	local player = UAWB_Player()
	if not player then return nil, nil end
	local ok, ps = pcall(function() return player.Get_Script() end)
	if ok then return player, ps end
	return player, nil
end

function UAWR_Async(ps, name)
	local ok, v = pcall(function() return ps.Get_Async_Data(name) end)
	if ok then return v end
	return nil
end

function UAWR_Now()
	local ok, t = pcall(function() return GetCurrentTime.Frame() end)
	if ok and type(t) == "number" then return t end
	return nil
end

function UAWR_Seconds(t)
	t = UAW_Floor((t or 0) + 0.5)
	if t < 60 then return t .. " seconds" end
	local m, s = UAW_Floor(t / 60), t % 60
	local out = m .. (m == 1 and " minute" or " minutes")
	if s > 0 then out = out .. " " .. s .. " seconds" end
	return out
end

-- The names (or descriptions) of everything a suite unlocks.
function UAWR_Unlocks(node, field)
	local out = {}
	for i = 5, 11 do
		if i ~= 10 and type(node[i]) == "table" then
			for _, u in pairs(node[i]) do
				if type(u) == "table" then
					local t = UAWO_Text(u[field])
					if t then table.insert(out, t) end
				end
			end
		end
	end
	return out
end

-- The tree, sorted by branch and suite.
function UAWR_Collect()
	local player, ps = UAWR_PlayerScript()
	if not ps then return nil end
	local tree = UAWR_Async(ps, "CachedTreeDataForGUI")
	if type(tree) ~= "table" then return nil end
	local items = {}
	for _, node in pairs(tree) do
		if type(node) == "table" and node[1] and node[2] then
			table.insert(items, {path = tostring(node[1]), index = node[2], enabled = node[3] == true,
				completed = node[4] == true, start = node[12], time = node[13], cost = node[16],
				name = UAWB_Trim(tostring(node[15] or ("Suite " .. node[2]))), node = node})
		end
	end
	table.sort(items, function(a, b)
		if a.path ~= b.path then return a.path < b.path end
		return a.index < b.index
	end)
	local busy = nil
	for _, e in ipairs(items) do
		if not e.completed and type(e.start) == "number" and e.start ~= -1 then e.busy = true busy = e end
	end
	UAWR.points = UAWR_Async(ps, "CachedPointsDataForGUI")
	UAWR.busy = busy
	return items
end

function UAWR_Find(path, index)
	for i, e in ipairs(UAWR.items) do
		if e.path == path and e.index == index then return i, e end
	end
	return nil
end

function UAWR_Progress(e)
	local now = UAWR_Now()
	if not now or type(e.time) ~= "number" or e.time <= 0 then return nil end
	local p = (now - e.start) / e.time
	if p < 0 then p = 0 end
	if p > 1 then p = 1 end
	return UAW_Floor(p * 100 + 0.5), e.time - (now - e.start)
end

function UAWR_Credits()
	local player = UAWB_Player()
	local ok, c = pcall(function() return player.Get_Credits() end)
	if ok and type(c) == "number" then return c end
	return nil
end

-- Why a suite cannot be researched yet (the same cases the tree scene's Update_Tree_Scene tells apart).
function UAWR_Reason(e)
	if UAWR.busy then return "wait for " .. UAWR.busy.name .. " to finish" end
	local points = UAWR.points
	if type(points) == "table" and points[0] and points[2] and points[0] >= points[2] then
		return UAWO_Text("TEXT_RESEARCH_CAPACITY_REACHED") or "research limit reached"
	end
	if type(points) == "table" and points[0] and points[1] and points[0] >= points[1] then
		return "needs more research facilities"
	end
	local _, before = UAWR_Find(e.path, e.index - 1)
	if before and not before.completed then return "needs " .. before.name .. " first" end
	return "locked"
end

function UAWR_State(e)
	if e.completed then return "researched" end
	if e.busy then
		local pct, left = UAWR_Progress(e)
		if pct then return "researching, " .. pct .. " percent, " .. UAWR_Seconds(left) .. " left" end
		return "researching"
	end
	if e.enabled then return "available" end
	return "locked, " .. UAWR_Reason(e)
end

function UAWR_Describe(i)
	local e = UAWR.items[i]
	if not e then return "" end
	local s = e.name .. ", " .. UAWR_State(e)
	if not e.completed and not e.busy then
		if type(e.cost) == "number" and e.cost > 0 then
			s = s .. ", " .. UAW_Floor(e.cost + 0.5) .. " credits"
			local credits = UAWR_Credits()
			if credits and credits < e.cost then s = s .. ", need " .. UAWB_Need(e.cost, credits) .. " more" end
		end
		if type(e.time) == "number" then s = s .. ", " .. UAWR_Seconds(e.time) end
	end
	local unlocks = UAWR_Unlocks(e.node, "TitleTextID")
	if table.getn(unlocks) > 0 then s = s .. ". Unlocks " .. table.concat(unlocks, ", ") end
	return s .. ". " .. i .. " of " .. table.getn(UAWR.items)
end

-- Tab: what the suite's unlocks do.
function UAWR_Details()
	local e = UAWR.items[UAWR.index]
	if not e then return end
	local parts = {}
	for i = 5, 11 do
		if i ~= 10 and type(e.node[i]) == "table" then
			for _, u in pairs(e.node[i]) do
				if type(u) == "table" then
					local title = UAWO_Text(u.TitleTextID)
					local desc = UAWO_Text(u.DescriptionTextID)
				if desc then desc = string.gsub(desc, "[%.%s]+$", "") end
					if title and desc then table.insert(parts, title .. ": " .. desc)
					elseif title or desc then table.insert(parts, title or desc) end
				end
			end
		end
	end
	if table.getn(parts) == 0 then UAW_Say(e.name .. ", no details") return end
	UAW_Say(table.concat(parts, ". "))
end

-- No tree: the Military have none (Military_Player.lua EnableTree = false); the game also keeps it
-- shut while the command bar is off or there is no science officer (Can_Toggle_Research_Tree_Display).
function UAWR_Available()
	if UAW_SCRIPT and string.find(UAW_SCRIPT, "^Military_") then return false, "No research for this faction" end
	if type(Can_Toggle_Research_Tree_Display) == "function" then
		local ok, can = pcall(Can_Toggle_Research_Tree_Display)
		if ok and can == false then return false, "Research not available now" end
	end
	return true
end

function UAWR_Open()
	local can, why = UAWR_Available()
	if not can then UAW_Say(why) return end
	local items = UAWR_Collect()
	if not items or table.getn(items) == 0 then UAW_Say("Research not available") return end
	if UAWB.open then UAWB_Close() end
	if UAWO and UAWO.open then UAWO_Close() end
	UAWR.items = items
	-- Start on what is under way, else the first suite that can be researched, else the first.
	UAWR.index = 1
	for i, e in ipairs(items) do if e.busy then UAWR.index = i end end
	if not UAWR.busy then
		for i, e in ipairs(items) do if e.enabled and not e.completed then UAWR.index = i break end end
	end
	UAWR.open = true
	UAWB_SetKeys()
	local head = "Research"
	local p = UAWR.points
	if type(p) == "table" and p[0] and p[1] then head = head .. ", " .. p[0] .. " of " .. p[1] .. " points used" end
	UAW_Say(head .. ". " .. UAWR_Describe(UAWR.index))
end

function UAWR_Close(message)
	UAWR.open = false
	UAWR.items = {}
	UAWB_SetKeys()
	if message then UAW_Say(message) end
end

function UAWR_Buy()
	local e = UAWR.items[UAWR.index]
	if not e then return end
	if e.completed then UAW_Say(e.name .. " is already researched") return end
	if e.busy then UAW_Say(e.name .. ", " .. UAWR_State(e)) return end
	if not e.enabled then UAW_Say(e.name .. ", locked, " .. UAWR_Reason(e)) return end
	local credits = UAWR_Credits()
	if credits and type(e.cost) == "number" and credits < e.cost then
		UAW_Say("Need " .. UAWB_Need(e.cost, credits) .. " more credits for " .. e.name)
		return
	end
	local player = UAWB_Player()
	local ok, err = pcall(Send_GUI_Network_Event, "Network_Start_Research", {player, e.path, e.index})
	if not ok then UAW_Log("research: " .. tostring(err)) UAW_Say("Cannot research " .. e.name) return end
	UAWR.watch = {path = e.path, index = e.index, name = e.name, at = UAW.frame}
	UAWR_Close("Researching " .. e.name)
end

-- Keys while the research menu is open (and R). Returns true when the key was used.
function UAWR_Key(k)
	local vk = k % 256
	if vk == UAWR_VK_R and k >= 256 then return false end  -- R with a modifier is the game's
	if vk == UAWR_VK_R then
		if UAWR.open then UAWR_Close("Research closed") else UAWR_Open() end
		return true
	end
	if not UAWR.open then return false end
	-- Fresh data on every key: research finishes, credits change.
	local cur = UAWR.items[UAWR.index]
	local items = UAWR_Collect()
	if items and table.getn(items) > 0 then
		UAWR.items = items
		if cur then UAWR.index = UAWR_Find(cur.path, cur.index) or UAWR.index end
	end
	local n = table.getn(UAWR.items)
	if n == 0 then UAWR_Close("Research not available") return true end
	local e = UAWR.items[UAWR.index]
	if vk == UAW_VK.DOWN then UAWR.index = UAWR.index + 1
	elseif vk == UAW_VK.UP then UAWR.index = UAWR.index - 1
	elseif vk == UAW_VK.HOME then UAWR.index = 1
	elseif vk == UAW_VK.END then UAWR.index = n
	elseif vk == UAW_VK.RIGHT or vk == UAW_VK.LEFT then
		-- The first suite of the next / previous branch.
		local paths = {}
		for _, x in ipairs(UAWR.items) do if x.path ~= paths[table.getn(paths)] then table.insert(paths, x.path) end end
		local at = 1
		for i, p in ipairs(paths) do if e and p == e.path then at = i end end
		at = at + ((vk == UAW_VK.RIGHT) and 1 or -1)
		if at < 1 then at = table.getn(paths) end
		if at > table.getn(paths) then at = 1 end
		UAWR.index = UAWR_Find(paths[at], 1) or 1
		for i, x in ipairs(UAWR.items) do if x.path == paths[at] then UAWR.index = i break end end
	elseif vk == UAW_VK.TAB then UAWR_Details() return true
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then UAWR_Buy() return true
	elseif vk == UAW_VK.ESC then UAWR_Close("Research closed") return true
	elseif vk == UAW_VK.F1 then UAWR_Details() return true
	elseif vk == UAW_VK.PGUP or vk == UAW_VK.PGDN then UAWR_Close() return false -- back to the scanner
	else return false end
	if UAWR.index < 1 then UAWR.index = n end
	if UAWR.index > n then UAWR.index = 1 end
	UAW_Say(UAWR_Describe(UAWR.index))
	return true
end

function UAWR_Keys()
	-- Plain R only; Shift / Ctrl / Alt + R stay the game's.
	local keys = UAWR_VK_R .. ":0"
	if UAWR.open then
		keys = keys .. "," .. UAW_VK.UP .. "," .. UAW_VK.DOWN .. "," .. UAW_VK.LEFT .. "," .. UAW_VK.RIGHT .. "," ..
			UAW_VK.HOME .. "," .. UAW_VK.END .. "," .. UAW_VK.TAB .. "," .. UAW_VK.ENTER .. "," ..
			UAW_VK.SPACE .. "," .. UAW_VK.ESC
	end
	return keys
end

-- Every second: says when research that was started finishes.
function UAWR_Update()
	if not UAWR.watch or UAW.frame % 30 ~= 0 then return end
	local _, ps = UAWR_PlayerScript()
	local tree = ps and UAWR_Async(ps, "CachedTreeDataForGUI")
	if type(tree) ~= "table" then return end
	for _, node in pairs(tree) do
		if type(node) == "table" and tostring(node[1]) == UAWR.watch.path and node[2] == UAWR.watch.index then
			if node[4] == true then
				UAW_Say("Research complete, " .. UAWR.watch.name)
				UAWR.watch = nil
			elseif UAW.frame - UAWR.watch.at > 90 and (node[12] == nil or node[12] == -1) then
				-- Never started (the game turned it down) or cancelled.
				UAW_Say("Research stopped, " .. UAWR.watch.name)
				UAWR.watch = nil
			end
			return
		end
	end
end
