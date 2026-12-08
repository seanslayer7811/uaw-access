LUA_PREP = true
-- UAW Access in a match: the test log (game.log), so problems found while playing can be traced.
-- Written as things change, never spoken:
--   "units: Architect, 2 Disciple (found 3, listed 3)"  your units whenever they change; "found" is what
--      the game's search returns, "listed" what the scanner keeps, so a unit the scanner drops shows up.
--   "buildings: ..."      the same for your buildings.
--   "selected: ..."       whenever your selection changes (type names too).
--   "resources: ..."      credits and population, every 15 seconds when they changed.
-- Ctrl+F11: a snapshot of everything into the log ("Snapshot written to the log"): selection with each
--   object's type, owner, health, position; every object the game finds for you, and why the scanner
--   would leave one out; the scanner's category and result; the open menu with each entry; what the mod
--   is watching (production, hard points, upgrades, placement).

UAWD = {units = nil, buildings = nil, sel = nil, res = nil, next_res = 0}

local function try(f)
	local ok, v = pcall(f)
	if ok then return tostring(v) end
	return "?"
end

-- "Architect, 2 Disciple", in a stable order.
local function summary(list)
	local counts, order = {}, {}
	for _, e in ipairs(list) do
		local n = e.name or "?"
		if not counts[n] then counts[n] = 0 table.insert(order, n) end
		counts[n] = counts[n] + 1
	end
	table.sort(order)
	local parts = {}
	for _, n in ipairs(order) do
		if counts[n] > 1 then table.insert(parts, counts[n] .. " " .. n) else table.insert(parts, n) end
	end
	if table.getn(parts) == 0 then return "none" end
	return table.concat(parts, ", ")
end

local function raw_count(c)
	local ok, found = pcall(Find_All_Objects_Of_Type, c.filter, UAWB_Player())
	if ok and type(found) == "table" then return table.getn(found) end
	return -1
end

function UAWD_Watch()
	if UAW.frame % 60 ~= 0 then return end
	if UAWS2_CATEGORIES and UAWS2_Build then
		for i, key in ipairs({"units", "buildings"}) do
			local c = UAWS2_CATEGORIES[i]
			local ok, list = pcall(UAWS2_Build, c)
			if ok and type(list) == "table" then
				local s = summary(list)
				local line = s .. " (found " .. raw_count(c) .. ", listed " .. table.getn(list) .. ")"
				if line ~= UAWD[key] then
					UAWD[key] = line
					UAW_Log(key .. ": " .. line)
				end
			end
		end
	end
	if UAW.frame >= UAWD.next_res then
		UAWD.next_res = UAW.frame + 450
		local ok, r = pcall(UAWB_Resources)
		if ok and r ~= UAWD.res then
			UAWD.res = r
			UAW_Log("resources: " .. tostring(r))
		end
	end
end

function UAWD_Selection()
	local sel = type(SelectedObjects) == "table" and SelectedObjects or {}
	local parts = {}
	for _, o in ipairs(sel) do
		table.insert(parts, UAWB_Name(o) .. " [" .. try(function() return o.Get_Type().Get_Name() end) .. "]")
	end
	local s = table.getn(parts) > 0 and table.concat(parts, ", ") or "nothing"
	if s ~= UAWD.sel then
		UAWD.sel = s
		UAW_Log("selected: " .. s)
	end
end

function UAWD_Update()
	local ok, err = pcall(UAWD_Watch)
	if not ok then UAW_LogOnce("diag watch: " .. tostring(err)) end
	ok, err = pcall(UAWD_Selection)
	if not ok then UAW_LogOnce("diag selection: " .. tostring(err)) end
end

local function describe_object(o)
	return UAWB_Name(o) ..
		" type=" .. try(function() return o.Get_Type().Get_Name() end) ..
		" owner=" .. try(function() return o.Get_Owner().Get_Faction_Name() end) ..
		" health=" .. try(function() return o.Get_Health() end) ..
		" pos=" .. try(function() local p = o.Get_Position() return UAW_Floor(p.Get_Position_X()) .. "," .. UAW_Floor(p.Get_Position_Y()) end) ..
		" parent=" .. try(function() local p = o.Get_Parent_Object() if p then return p.Get_Type().Get_Name() end return "none" end) ..
		" stationary=" .. try(function() return o.Is_Category("Stationary") end)
end

-- Why the scanner would leave this object out, or "listed".
local function scanner_verdict(o, c)
	local player = UAWB_Player()
	if TestValid and not TestValid(o) then return "not valid" end
	local name = UAWB_Name(o)
	if UAWS2_Usable and not UAWS2_Usable(o, name) then return "left out: no usable name, helper object, no health or off-map reserve" end
	if UAWS2_Owner and not UAWS2_Owner(o, player, c.owner) then return "left out: owner" end
	return "listed"
end

function UAWD_Snapshot()
	local L = {}
	local function add(s) table.insert(L, s) end
	add("==== snapshot, frame " .. tostring(UAW.frame))
	add("scene: " .. tostring(UAW_SCRIPT))
	local okr, res = pcall(UAWB_Resources)
	add("resources: " .. (okr and tostring(res) or "?"))
	if UAWN_Status then
		local okn, st = pcall(UAWN_Status)
		add("orders: " .. (okn and tostring(st) or ("error " .. tostring(st))))
		local oks, vk, mods, text = pcall(UAWN_CommandKey, "COMMAND_STOP")
		add("stop key: " .. tostring(text or mods) .. " -> vk " .. tostring(vk) .. " " .. tostring(mods))
	end
	if UAWS2_MainStructure then
		local main = UAWS2_MainStructure()
		add("main structure (scanner distances): " .. (main and describe_object(main) or
			("none yet, start position " .. tostring(UAWS2.start_x) .. "," .. tostring(UAWS2.start_y))))
	end
	-- Selection.
	local sel = type(SelectedObjects) == "table" and SelectedObjects or {}
	add("selection, " .. table.getn(sel) .. ":")
	for i, o in ipairs(sel) do add("  " .. i .. ": " .. describe_object(o) ..
		" building=" .. try(function() return UAWO_IsBuilding(o) end) ..
		" builders=" .. try(function() return UAWB_BuildersSelected() end)) end
	-- Everything the game finds for you, per scanner category, and the scanner's verdict on each.
	if UAWS2_CATEGORIES then
		for i = 1, 2 do
			local c = UAWS2_CATEGORIES[i]
			local ok, found = pcall(Find_All_Objects_Of_Type, c.filter, UAWB_Player())
			add(c.name .. ", the game finds " .. ((ok and type(found) == "table") and table.getn(found) or ("error " .. tostring(found))) .. ":")
			if ok and type(found) == "table" then
				for j, o in ipairs(found) do
					if j > 80 then add("  ...") break end
					local okv, v = pcall(scanner_verdict, o, c)
					add("  " .. j .. ": " .. describe_object(o) .. " -> " .. (okv and v or ("error " .. tostring(v))))
				end
			end
		end
		local c = UAWS2_CATEGORIES[UAWS2.cat]
		add("scanner: category " .. tostring(c and c.name) .. ", result " .. tostring(UAWS2.index) ..
			" of " .. tostring(UAWS2.list and table.getn(UAWS2.list) or "no list"))
	end
	-- The open menus.
	if UAWO then
		add("smart menu open=" .. tostring(UAWO.open) .. ", level " .. tostring(UAWO.stack and table.getn(UAWO.stack) or 0) ..
			", on " .. tostring(UAWO.index) .. ", target " .. tostring(UAWO.target and UAWO.target.name))
		if UAWO.open then
			for i, e in ipairs(UAWO.items) do
				add("  " .. i .. " [" .. tostring(e.kind) .. (e.ability and (" " .. e.ability) or "") ..
					(e.action and (" " .. e.action) or "") .. "] " .. try(function() return UAWO_Describe(i) end))
			end
		end
		if UAWO.produce_watch then
			for _, w in ipairs(UAWO.produce_watch) do
				add("waiting for " .. tostring(w.name) .. ": " .. tostring(w.pending) .. " ordered, had " .. tostring(w.base))
			end
		end
		if UAWO.upgrade_watch then add("waiting for upgrade " .. tostring(UAWO.upgrade_watch.name)) end
	end
	if UAWB then
		add("build menu open=" .. tostring(UAWB.open) .. ", placing=" .. tostring(UAWB.placing and UAWB.placing.name) ..
			", mode=" .. tostring(Mode) .. ", constructors=" .. tostring(type(CurrentConstructorsList) == "table" and table.getn(CurrentConstructorsList) or 0))
	end
	if UAWR then add("research menu open=" .. tostring(UAWR.open)) end
	if UAWW and UAWW.watch then
		for _, w in ipairs(UAWW.watch) do add("waiting for hard point " .. tostring(w.name) .. " on " .. tostring(w.part)) end
	end
	add("==== end of snapshot")
	for _, s in ipairs(L) do UAW_Log(s) end
	UAW_Say("Snapshot written to the log")
end
