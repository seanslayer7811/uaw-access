LUA_PREP = true
-- UAW Access in a match: the scanner.
--   Ctrl+Page Down / Ctrl+Page Up: next / previous category, with how many it holds (empty ones skipped).
--   Page Down / Page Up: next / previous result, nearest your base first:
--     "Architect, 25 north east, 1 of 3" (health when damaged).
--   End: the camera jumps to the result at once and the mouse goes to the middle of the screen.
--   Enter: selects the result and opens its options (UAWOptions.lua).
-- Fog of war: anything not yours is listed only while the game shows it to you (its own tooltip
-- test, Is_Fogged), and a result that has gone back into the fog is not jumped to or selected.
-- Runs in the tactical command bar scene, driven from UAW_Match_Update (UAWBuild.lua).

UAWS2 = {cat = 1, index = 0, list = nil, built_frame = -1000}

-- What every category leaves out: map decoration, bridges, walker hardpoints.
UAWS2_BASE = "~Insignificant + ~Bridge + ~Hardpoint"
UAWS2_CATEGORIES = {
	{name = "Your units", filter = "~Stationary + ~Resource + ~Resource_INST + " .. UAWS2_BASE, owner = "mine"},
	{name = "Your buildings", filter = "Stationary + ~Resource + ~Resource_INST + " .. UAWS2_BASE, owner = "mine"},
	{name = "Enemy units", filter = "~Stationary + ~Resource + ~Resource_INST + " .. UAWS2_BASE, owner = "enemy"},
	{name = "Enemy buildings", filter = "Stationary + ~Resource + ~Resource_INST + " .. UAWS2_BASE, owner = "enemy"},
	{name = "Neutral structures", filter = "Stationary + ~Resource + ~Resource_INST + " .. UAWS2_BASE, owner = "neutral"},
}

-- The game's Lua has no math library.
function UAWS2_Sqrt(v)
	if v <= 0 then return 0 end
	local x = v
	if x < 1 then x = 1 end
	for _ = 1, 25 do x = (x + v / x) / 2 end
	return x
end

function UAWS2_XY(obj)
	local ok, x, y = pcall(function()
		local p = obj.Get_Position()
		return p.Get_Position_X(), p.Get_Position_Y()
	end)
	if ok and type(x) == "number" and type(y) == "number" then return x, y end
	return nil
end

-- Where distances are measured from, for the whole battle: your main structure, the first building of
-- yours the mod saw (the one you start with, or the first you build). Should it be destroyed, the next
-- oldest. Before you have any building: where your first unit stood at the start.
-- (The faction's Headquarters_Type is the campaign map's headquarters, not a battle building.)
UAWS2_BASES = {}

function UAWS2_Home(player)
	local okb, buildings = pcall(Find_All_Objects_Of_Type, "Stationary + " .. UAWS2_BASE, player)
	if okb and type(buildings) == "table" then
		for _, b in ipairs(buildings) do
			local known = false
			for _, k in ipairs(UAWS2_BASES) do if k == b then known = true break end end
			local okh, h = pcall(function() return b.Get_Health() end)
			-- Not a Hierarchy walker still being carved (its glyph turns into a unit).
			local okt, tn = pcall(function() return b.Get_Type().Get_Name() end)
			local glyph = okt and tn and string.find(string.upper(tostring(tn)), "GLYPH") ~= nil
			if not known and not glyph and (TestValid == nil or TestValid(b)) and okh and type(h) == "number" and h > 0 then
				table.insert(UAWS2_BASES, b)
			end
		end
	end
	for _, b in ipairs(UAWS2_BASES) do
		if TestValid == nil or TestValid(b) then
			local x, y = UAWS2_XY(b)
			if x then return x, y end
		end
	end
	if not UAWS2.start_x then
		local oku, units = pcall(Find_All_Objects_Of_Type, "~Stationary + " .. UAWS2_BASE, player)
		if oku and type(units) == "table" then
			for _, u in ipairs(units) do
				local okh, h = pcall(function() return u.Get_Health() end)
				local x, y = UAWS2_XY(u)
				if okh and type(h) == "number" and h > 0 and x and not (x > -1 and x < 1 and y > -1 and y < 1) then
					UAWS2.start_x, UAWS2.start_y = x, y
					break
				end
			end
		end
	end
	return UAWS2.start_x, UAWS2.start_y
end

-- The main structure itself (for the snapshot), or nil.
function UAWS2_MainStructure()
	for _, b in ipairs(UAWS2_BASES) do
		if TestValid == nil or TestValid(b) then return b end
	end
	return nil
end

function UAWS2_Owner(obj, player, kind)
	if kind == "any" then return true end
	local ok, owner = pcall(function() return obj.Get_Owner() end)
	if not ok or owner == nil then return false end
	if kind == "mine" then return owner == player end
	if kind == "enemy" then
		local oke, e = pcall(function() return obj.Is_Enemy(player) end)
		return oke and e == true
	end
	if kind == "neutral" then
		local okn, n = pcall(function() return owner.Is_Neutral() end)
		if okn and n == true then return true end
		local oke, e = pcall(function() return obj.Is_Enemy(player) end)
		local oka, a = pcall(function() return obj.Is_Ally(player) end)
		return owner ~= player and oke and not e and oka and not a
	end
	return false
end

-- Hidden from the player: the game's own test for whether a tooltip may show an object
-- (Tooltip_Scene.lua: Is_Fogged(Find_Player("local"), object)), which also covers unexplored ground.
function UAWS2_Fogged(obj, player)
	local ok, f = pcall(function() return Is_Fogged(player, obj) end)
	if ok and type(f) == "boolean" then return f end
	ok, f = pcall(function() return obj.Is_Fogged(player, true) end)
	return ok and f == true
end

-- Only things a player would recognise: a real name, not the game's internal helper objects
-- (AI markers, radar filters, proxies, research-tree icons, untranslated "[TBL]" / "[MISSING]").
function UAWS2_Usable(obj, name)
	if name == nil or name == "" or name == "unknown" or string.sub(name, 1, 1) == "[" then return false end
	local ok, tn = pcall(function() return obj.Get_Type().Get_Name() end)
	if ok and tn then
		tn = string.upper(tostring(tn))
		if string.find(tn, "PIP_ONLY") or string.find(tn, "PROXY") or string.find(tn, "MARKER") or string.find(tn, "DUMMY") then
			return false
		end
	end
	-- Helper objects have no health.
	local okh, health = pcall(function() return obj.Get_Health() end)
	if okh and type(health) == "number" and health <= 0 then return false end
	-- Reserves the game keeps off the map, at 0,0. (Units that came out of production also belong to a
	-- STRATEGIC_FLEET, so that alone does not mean off the map.)
	local x, y = UAWS2_XY(obj)
	if x and y and x > -1 and x < 1 and y > -1 and y < 1 then return false end
	return true
end

function UAWS2_Build(c)
	local player = UAWB_Player()
	if not player then return {} end
	local ok, found
	if c.owner == "mine" then ok, found = pcall(Find_All_Objects_Of_Type, c.filter, player)
	else ok, found = pcall(Find_All_Objects_Of_Type, c.filter) end
	if not ok or type(found) ~= "table" then
		UAW_LogOnce("scanner search " .. c.name .. ": " .. tostring(found))
		return {}
	end
	local hx, hy = UAWS2_Home(player)
	local list = {}
	for _, obj in ipairs(found) do
		local valid = TestValid == nil or TestValid(obj)
		local name = valid and UAWB_Name(obj)
		if valid and UAWS2_Usable(obj, name) and UAWS2_Owner(obj, player, c.owner) then
			-- Fog of war: anything not yours only while the game shows it to you.
			local hidden = (c.owner ~= "mine") and UAWS2_Fogged(obj, player)
			if not hidden then
				local e = {obj = obj, name = name}
				local x, y = UAWS2_XY(obj)
				if x and hx then
					e.dx, e.dy = x - hx, y - hy
					e.dist = UAWS2_Sqrt(e.dx * e.dx + e.dy * e.dy)
				else
					e.dist = 0
				end
				table.insert(list, e)
			end
		end
	end
	table.sort(list, function(a, b) return a.dist < b.dist end)
	return list
end

-- Compass direction of an offset (+Y is north on the map).
function UAWS2_Direction(dx, dy)
	local ax, ay = UAW_Abs(dx), UAW_Abs(dy)
	if ax < 1 and ay < 1 then return "here" end
	local t = 0.4142 -- tan 22.5 degrees
	local ns = dy >= 0 and "north" or "south"
	local ew = dx >= 0 and "east" or "west"
	if ax < t * ay then return ns end
	if ay < t * ax then return ew end
	return ns .. " " .. ew
end

function UAWS2_Describe(i)
	local e = UAWS2.list[i]
	if not e then return "" end
	local s = e.name
	local okh, health = pcall(function() return e.obj.Get_Health() end)
	if okh and type(health) == "number" and health > 0 and health < 0.995 then
		s = s .. ", health " .. UAW_Floor(health * 100 + 0.5) .. " percent"
	end
	if e.dx then
		if e.dist < 30 then s = s .. ", at your base"
		else s = s .. ", " .. UAW_Floor(e.dist / 10 + 0.5) .. " " .. UAWS2_Direction(e.dx, e.dy) end
	end
	return s .. ", " .. i .. " of " .. table.getn(UAWS2.list)
end

-- Ctrl+Page Down / Up: the next category that holds something.
function UAWS2_Category(dir)
	local n = table.getn(UAWS2_CATEGORIES)
	local c = UAWS2.cat
	for _ = 1, n do
		c = c + dir
		if c < 1 then c = n end
		if c > n then c = 1 end
		local list = UAWS2_Build(UAWS2_CATEGORIES[c])
		if table.getn(list) > 0 then
			UAWS2.cat, UAWS2.list, UAWS2.index, UAWS2.built_frame = c, list, 0, UAW.frame
			UAW_Say(UAWS2_CATEGORIES[c].name .. ", " .. table.getn(list))
			return
		end
	end
	UAW_Say("Nothing found")
end

-- Page Down / Up: the next result. The list is made again on every press, so a unit that has just
-- come out of production is there at once, and whatever died or went back into the fog is gone.
-- You stay on the thing you were on (or, if it is gone, at the same place in the list).
function UAWS2_Result(dir)
	local keep = UAWS2.list and UAWS2.list[UAWS2.index] and UAWS2.list[UAWS2.index].obj
	local old = UAWS2.index or 0
	UAWS2.list = UAWS2_Build(UAWS2_CATEGORIES[UAWS2.cat])
	UAWS2.built_frame = UAW.frame
	UAWS2.index = 0
	for i, e in ipairs(UAWS2.list) do if keep and e.obj == keep then UAWS2.index = i end end
	if keep and UAWS2.index == 0 and old > 0 then
		local count = table.getn(UAWS2.list)
		if old > count + 1 then old = count + 1 end
		-- Next lands on what took its place; previous on the one before.
		if dir > 0 then UAWS2.index = old - 1 else UAWS2.index = old end
	end
	local n = table.getn(UAWS2.list)
	if n == 0 then UAW_Say(UAWS2_CATEGORIES[UAWS2.cat].name .. ", none") return end
	local i = UAWS2.index + dir
	local edge = ""
	if i < 1 then i = 1 edge = "closest. " end
	if i > n then i = n edge = "farthest. " end
	UAWS2.index = i
	UAWS2.picked_frame = UAW.frame
	UAW_Say(edge .. UAWS2_Describe(i))
end

-- The result the scanner is on, if it is still there and (when not yours) still in sight.
function UAWS2_Current()
	local e = UAWS2.list and UAWS2.list[UAWS2.index]
	if not e then UAW_Say("No result. Page Down first") return nil end
	if TestValid and not TestValid(e.obj) then UAW_Say(e.name .. " is gone") return nil end
	local cat = UAWS2_CATEGORIES[UAWS2.cat]
	if cat.owner ~= "mine" and UAWS2_Fogged(e.obj, UAWB_Player()) then
		UAW_Say(e.name .. " is not visible any more")
		return nil
	end
	return e
end

-- End: the camera jumps to the result, and the mouse goes to the middle of the screen, over it.
function UAWS2_Jump()
	local e = UAWS2_Current()
	if not e then return end
	-- No glide: the camera's transition time is set to nothing for this move, then put back
	-- (DefaultStrategicScript.lua uses Point_Camera_At.Set_Transition_Time the same way).
	local okt, old_yaw, old_pitch = pcall(function() return Point_Camera_At.Set_Transition_Time(0, 0) end)
	local ok, err = pcall(Point_Camera_At, e.obj)
	if okt and old_yaw ~= nil then
		pcall(function() Point_Camera_At.Set_Transition_Time(old_yaw, old_pitch) end)
	end
	if not ok then UAW_Log("camera: " .. tostring(err)) UAW_Say("Cannot move the camera") return end
	UAW_Cmd("move", "0.5000,0.5000")
	UAW_Say(e.name)
end

-- Ctrl+F12: everything the current category's search returns, unfiltered, into the log.
function UAWS2_Dump()
	local c = UAWS2_CATEGORIES[UAWS2.cat]
	local player = UAWB_Player()
	local ok, found
	if c.owner == "mine" then ok, found = pcall(Find_All_Objects_Of_Type, c.filter, player)
	else ok, found = pcall(Find_All_Objects_Of_Type, c.filter) end
	UAW_Log("==== scanner dump " .. c.name .. ": " .. tostring(ok) .. " " .. tostring(type(found) == "table" and table.getn(found) or found))
	local shown = 0
	for i, obj in ipairs(type(found) == "table" and found or {}) do
		if shown >= 60 then break end
		local okn, nm = pcall(UAWB_Name, obj)
		if not (okn and UAWS2_Usable(obj, nm)) then obj = nil else shown = shown + 1 end
		if obj then
		local function try(f) local okf, v = pcall(f) if okf then return tostring(v) end return "ERR" end
		UAW_Log(i .. ": type=" .. try(function() return obj.Get_Type().Get_Name() end) ..
			" name=" .. try(function() return obj.Get_Type().Get_Display_Name() end) ..
			" owner=" .. try(function() return obj.Get_Owner().Get_Faction_Name() end) ..
			" enemy=" .. try(function() return obj.Is_Enemy(player) end) ..
			" gfog=" .. try(function() return Is_Fogged(player, obj) end) ..
			" fog(p,true)=" .. try(function() return obj.Is_Fogged(player, true) end) ..
			" fog(p)=" .. try(function() return obj.Is_Fogged(player) end) ..
			" fog(p,false)=" .. try(function() return obj.Is_Fogged(player, false) end) ..
			" pos=" .. try(function() local p = obj.Get_Position() return p.Get_Position_X() .. "," .. p.Get_Position_Y() .. "," .. p.Get_Position_Z() end) ..
			" parent=" .. try(function() return obj.Get_Parent_Object() end) ..
			" garrisoned=" .. try(function() return obj.Is_Garrisoned() end) ..
			" in_transport=" .. try(function() return obj.Is_In_Transport() end) ..
			" health=" .. try(function() return obj.Get_Health() end) ..
			" phased=" .. try(function() return obj.Is_Phased() end) ..
			" cloaked=" .. try(function() return obj.Is_Cloaked() end))
		end
	end
	UAW_Say("Scanner dumped to the log")
end

-- Called from UAWB_Key for Page Up / Page Down. Returns true when it used the key.
function UAWS2_Key(k)
	local vk = k % 256
	if vk == UAW_VK.F12 and UAW_Floor(k / 512) % 2 == 1 then UAWS2_Dump() return true end
	local has_result = UAWS2.list and UAWS2.index > 0
	if vk == UAW_VK.END and k < 256 and has_result then UAWS2_Jump() return true end
	if vk ~= UAW_VK.PGUP and vk ~= UAW_VK.PGDN then return false end
	-- Plain and Ctrl only: Shift and Alt with Page Up / Page Down stay the game's.
	if k >= 256 and k ~= vk + 512 then return false end
	local ctrl = UAW_Floor(k / 512) % 2 == 1
	local dir = (vk == UAW_VK.PGDN) and 1 or -1
	if ctrl then UAWS2_Category(dir) else UAWS2_Result(dir) end
	return true
end
