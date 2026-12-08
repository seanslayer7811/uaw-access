LUA_PREP = true
-- UAW Access in a match: Z and the build menu. Everything else stays the game's own.
--
-- Runs inside the faction tactical command bar scenes (Novus_/Alien_/Masari_/Military_Tactical_Command_Bar,
-- which load Tactical_Command_Bar_Common), so it uses the command bar's own data and functions:
--   Z with no builder selected: Select_Next_Builder(), the game's own "find builder".
--   Z with only builders selected: a spoken list of the game's build buttons (BuildButtons).
--   In that list: Up / Down / Home / End move, Enter starts placing the structure the way a click on
--   its button does (On_Build_Button_Click), Escape or Z closes the list.
-- Only Z is kept from the game while the list is closed; the list's keys only while it is open.

UAWB = {open = false, items = {}, index = 1}
UAWB_VK_Z = 90

function UAWB_IsCommandBar()
	return UAW_SCRIPT ~= nil and string.find(UAW_SCRIPT, "_Tactical_Command_Bar$") ~= nil
end

function UAWB_Player()
	local ok, p = pcall(function() return Find_Player("local") end)
	if ok then return p end
	return nil
end

function UAWB_Trim(s)
	s = string.gsub(s, "^%s+", "")
	s = string.gsub(s, "%s+$", "")
	return s
end

function UAWB_Name(object_or_type)
	local ok, name = pcall(function() return object_or_type.Get_Display_Name() end)
	if ok and name ~= nil and tostring(name) ~= "" then return UAWB_Trim(tostring(name)) end
	ok, name = pcall(function() return object_or_type.Get_Type().Get_Display_Name() end)
	if ok and name ~= nil then return UAWB_Trim(tostring(name)) end
	return "unknown"
end

-- Only builders are selected (the command bar then shows their build menu).
function UAWB_BuildersSelected()
	if type(CurrentConstructorsList) ~= "table" or type(SelectedObjects) ~= "table" then return false end
	local n = table.getn(CurrentConstructorsList)
	return n > 0 and n == table.getn(SelectedObjects)
end

function UAWB_SelectionText()
	if type(SelectedObjects) ~= "table" or table.getn(SelectedObjects) == 0 then return "Nothing selected" end
	local counts, order = {}, {}
	for _, o in ipairs(SelectedObjects) do
		local name = UAWB_Name(o)
		if not counts[name] then counts[name] = 0 table.insert(order, name) end
		counts[name] = counts[name] + 1
	end
	local parts = {}
	for _, name in ipairs(order) do
		if counts[name] > 1 then table.insert(parts, counts[name] .. " " .. name) else table.insert(parts, name) end
	end
	return table.concat(parts, ", ")
end

-- F2: resources, read from the command bar's own displays (exactly what is on screen).
function UAWB_HudText(o)
	if o == nil then return nil end
	local okh, hidden = pcall(function() return o.Get_Hidden() end)
	if okh and hidden then return nil end
	local ok, t = pcall(function() return o.Get_Text() end)
	if not ok or t == nil then return nil end
	t = tostring(t)
	t = string.gsub(t, "^%s+", "")
	t = string.gsub(t, "%s+$", "")
	if t == "" then return nil end
	return (string.gsub(t, "%s*/%s*", " of "))
end

-- F2. The numbers come straight from the game, from the same calls the command bar builds its
-- displays from (Update_Credits_Display), the same for every faction:
--   credits: the battle's raw materials (Get_Raw_Materials, what every build cost is paid from),
--     rounded down, so "300" always means you can pay 300;
--   storage: the player script's CachedMaximumTacticalResourcesStorage (Get_Baseline_Bank_Capacity,
--     plus each Masari Matter Engine's storage). The game treats 0 or less as no limit (Player_Common
--     Check_Maximum_Resources), so only a real limit is said, with "storage full" at it: more is not
--     collected then;
--   population: Get_Tactical_Popcap_Information Used / Total, "full" at the cap;
--   walkers (the Hierarchy): WalkerUsed / WalkerTotal. (Read from the game rather than the walker
--     display, which the game only redraws when the walkers in use change, not when the cap does.)
-- The HUD's own text is the fallback should a call fail.
-- How many more credits a cost needs: rounded up and at least 1 (credits can be fractional, and
-- 299.6 of 300 still can't pay).
function UAWB_Need(cost, credits)
	local n = cost - credits
	local f = UAW_Floor(n)
	if f < n then f = f + 1 end
	if f < 1 then f = 1 end
	return f
end

function UAWB_Storage(player)
	local cap = nil
	if type(GUI_Get_Maximum_Tactical_Resources) == "function" then
		local ok, c = pcall(GUI_Get_Maximum_Tactical_Resources)
		if ok then cap = c end
	end
	if cap == nil then
		local ok, c = pcall(function() return player.Get_Script().Get_Async_Data("CachedMaximumTacticalResourcesStorage") end)
		if ok then cap = c end
	end
	if type(cap) == "number" and cap > 0 then return cap end
	return nil
end

function UAWB_Resources()
	local scene = Scene or UAW.scene
	local player = LocalPlayer or UAWB_Player()
	local parts = {}
	local okm, m = pcall(function() return player.Get_Raw_Materials() end)
	if okm and type(m) == "number" then
		local s = "Credits " .. UAW_Floor(m)
		local cap = UAWB_Storage(player)
		if cap then
			s = s .. " of " .. UAW_Floor(cap) .. " storage"
			-- At or over storage nothing more comes in (MasariMatterEngine.lua: a Matter Engine adds
			-- nothing while your credits are above the maximum, and only up to it otherwise).
			if m >= cap then
				local ok_f, faction = pcall(function() return string.upper(tostring(player.Get_Faction_Name())) end)
				local who = (ok_f and faction == "MASARI") and "Matter Engines collect nothing" or "nothing more is collected"
				s = s .. ", storage full: " .. who .. " until you spend below " .. UAW_Floor(cap)
			end
		end
		table.insert(parts, s)
	else
		local money = UAWB_HudText(UAW_Child(scene, "MaterialsText"))
		if money then table.insert(parts, "Credits " .. money) end
	end
	local oki, info = pcall(function() return player.Get_Tactical_Popcap_Information() end)
	if oki and type(info) == "table" and type(info.Used) == "number" and type(info.Total) == "number" then
		local s = "Population " .. UAW_Floor(info.Used) .. " of " .. UAW_Floor(info.Total)
		if info.Used >= info.Total then s = s .. ", full" end
		table.insert(parts, s)
		if type(info.WalkerTotal) == "number" and type(info.WalkerUsed) == "number" and
			(info.WalkerTotal > 0 or UAW_Child(scene, "WalkerPopText") ~= nil) then
			local w = "Walkers " .. UAW_Floor(info.WalkerUsed) .. " of " .. UAW_Floor(info.WalkerTotal)
			if info.WalkerUsed >= info.WalkerTotal then w = w .. ", full" end
			table.insert(parts, w)
		end
	else
		local pop = UAWB_HudText(UAW_Child(scene, "PopText"))
		local walkers = UAWB_HudText(UAW_Child(scene, "WalkerPopText"))
		if pop then table.insert(parts, "Population " .. pop) end
		if walkers then table.insert(parts, "Walkers " .. walkers) end
	end
	if table.getn(parts) == 0 then return "Resources not available" end
	return table.concat(parts, ". ")
end

function UAWB_SetKeys()
	-- Z (builder / build menu), F2 (resources), Page Up / Page Down (scanner, with or without Ctrl).
	-- Each key only with the modifiers the mod uses ("vk:mods", 0 none, 1 Shift, 2 Ctrl, 4 Alt; see
	-- the DLL's swallow), so every other combination stays the game's own hotkey: plain Z, plain F2,
	-- Page Up / Page Down plain and with Ctrl, Ctrl+F11 only.
	local keys = UAWB_VK_Z .. ":0," .. UAW_VK.F2 .. ":0," .. UAW_VK.PGUP .. ":0+2," .. UAW_VK.PGDN .. ":0+2," .. (UAW_VK.F11 or 122) .. ":2"
	-- R: the research menu (and its keys while it is open).
	if UAWR_Keys then keys = keys .. "," .. UAWR_Keys() end
	-- Numpad 1: infinite health, campaign battles only (UAWCheat.lua).
	if UAWC_Keys then
		local c = UAWC_Keys()
		if c then keys = keys .. "," .. c end
	end
	-- End acts on the scanner's result (plain End).
	if UAWS2 and UAWS2.list and UAWS2.index > 0 then keys = keys .. "," .. UAW_VK.END .. ":0" end
	-- Enter (and Shift+Enter) opens the smart menu while something of yours is selected or a result
	-- was just picked (otherwise it is the game's: chat). Ctrl+Enter and Alt+Enter stay the game's.
	if UAWO_EnterIsOurs and UAWO_EnterIsOurs() then keys = keys .. "," .. UAW_VK.ENTER .. ":0+1" end
	if UAWO and UAWO.open then
		keys = keys .. "," .. UAW_VK.UP .. "," .. UAW_VK.DOWN .. "," .. UAW_VK.HOME .. "," .. UAW_VK.END .. "," ..
			UAW_VK.ENTER .. "," .. UAW_VK.ESC .. "," .. UAW_VK.SPACE .. "," .. UAW_VK.F1
	end
	if UAWB.open then
		keys = keys .. "," .. UAW_VK.UP .. "," .. UAW_VK.DOWN .. "," .. UAW_VK.HOME .. "," .. UAW_VK.END .. "," ..
			UAW_VK.PGUP .. "," .. UAW_VK.PGDN .. "," .. UAW_VK.ENTER .. "," .. UAW_VK.ESC .. "," .. UAW_VK.SPACE .. "," .. UAW_VK.F1
	end
	if UAWR and UAWR.open then keys = keys .. "," .. UAW_VK.F1 end
	-- F1 is always the mod's in a match: the settings (UAWSettings.lua), a menu's tooltip, and with
	-- Shift the tooltip of the scanner's result or the selection.
	keys = keys .. "," .. UAW_VK.F1 .. ":0+1"
	if UAWS and UAWS.open and UAWS_Keys then keys = keys .. "," .. UAWS_Keys() end
	-- Placing a building: Enter, Escape, and Ctrl+Up / Ctrl+Down for the free spots (plain arrows still
	-- scroll the camera).
	if UAWB.placing then
		keys = keys .. "," .. UAW_VK.ENTER .. ":0," .. UAW_VK.ESC .. ":0," .. UAW_VK.UP .. ":2," .. UAW_VK.DOWN .. ":2"
	end
	UAW_SetSwallow(keys)
end

-- The game's own build buttons for the selected builders, as it filled them.
function UAWB_Collect()
	if MODE_CONSTRUCTION ~= nil and Mode ~= MODE_CONSTRUCTION and type(Update_Mode) == "function" then
		Mode = MODE_CONSTRUCTION
		pcall(Update_Mode)
	end
	local items = {}
	local player = UAWB_Player()
	for _, button in ipairs(BuildButtons or {}) do
		local ok, hidden = pcall(function() return button.Get_Hidden() end)
		local ok2, building_type = pcall(function() return button.Get_User_Data() end)
		if ok and not hidden and ok2 and building_type then
			local e = {button = button, type = building_type, name = UAWB_Name(building_type)}
			local okc, cost = pcall(function() return building_type.Get_Tactical_Build_Cost(nil, player) end)
			if okc and type(cost) == "number" then e.cost = cost end
			local oke, enabled = pcall(function() return button.Is_Enabled() end)
			e.enabled = not oke or enabled ~= false
			table.insert(items, e)
		end
	end
	return items
end

-- The build button's tooltip data (Update_Build_Ability_Data): {type, cost, build time, -1, -1, -1,
-- lifetime cap, lifetime count, current cap, current count, pop cap category}.
function UAWB_TipData(e)
	local ok, data = pcall(function() return e.button.Get_Tooltip_Data() end)
	if ok and type(data) == "table" and data[1] == "type" and type(data[2]) == "table" then return data[2] end
	return {}
end

-- Why the game will not build it (the reasons behind a disabled build button, in the order the game
-- checks them: Can_Produce_Object covers the build limits, the walker population and the research
-- requirements), or nil. Credits come last: with too few the button stays enabled (shown red) and
-- the game itself decides when you place it.
function UAWB_Reason(e)
	local d = UAWB_TipData(e)
	local walker = d[11] ~= nil and POP_CAP_CATEGORY_WALKER ~= nil and d[11] == POP_CAP_CATEGORY_WALKER
	local function capped(count, cap)
		return type(cap) == "number" and cap >= 0 and type(count) == "number" and count >= cap
	end
	local player = UAWB_Player()
	local okp, can = pcall(function() return player.Can_Produce_Object(e.type) end)
	local blocked = (not e.enabled) or (okp and can == false)
	if blocked then
		if capped(d[10], d[9]) then
			return (walker and "walker limit reached, " or "build limit reached, ") .. UAW_Floor(d[10]) .. " of " .. UAW_Floor(d[9])
		end
		if capped(d[8], d[7]) then
			return (walker and "walker limit for this battle reached, " or "limit for this battle reached, ") .. UAW_Floor(d[8]) .. " of " .. UAW_Floor(d[7])
		end
		local req = UAWO_Requires(e.type)
		if req then return req end
		if walker then
			local ok, info = pcall(function() return player.Get_Tactical_Popcap_Information() end)
			if ok and type(info) == "table" and type(info.WalkerUsed) == "number" and type(info.WalkerTotal) == "number" and info.WalkerUsed >= info.WalkerTotal then
				return "walker population full, " .. info.WalkerUsed .. " of " .. info.WalkerTotal
			end
		end
		return "not available now"
	end
	return nil
end

function UAWB_CreditsShort(e)
	if not e.cost then return nil end
	local player = UAWB_Player()
	local ok, credits = pcall(function() return player.Get_Raw_Materials() end)
	if ok and type(credits) == "number" and credits < e.cost then return UAWB_Need(e.cost, credits) end
	return nil
end

function UAWB_Describe(i)
	local e = UAWB.items[i]
	if not e then return "" end
	local s = e.name
	if e.cost then
		-- In a battle you pay with raw materials (what the HUD shows), not the strategic credits.
		s = s .. ", " .. UAW_Floor(e.cost + 0.5) .. " credits"
		local short = UAWB_CreditsShort(e)
		if short then s = s .. ", need " .. short .. " more" end
	end
	local why = UAWB_Reason(e)
	if why then s = s .. ", unavailable: " .. why end
	return s .. ", " .. i .. " of " .. table.getn(UAWB.items)
end

-- F1 in the build menu: the build button's own tooltip.
function UAWB_Help()
	local e = UAWB.items[UAWB.index]
	if not e then return end
	local s = UAWT_Button and UAWT_Button(e.button)
	if not s then
		s = UAWO_TypeDescription(e.type)
		local req = UAWO_Requires(e.type)
		if req then s = (s and (s .. ". ") or "") .. req end
	end
	local why = UAWB_Reason(e)
	if why then s = "Unavailable: " .. why .. ". " .. (s or "") end
	UAW_Say(s or (e.name .. ", no description"))
end

function UAWB_Open()
	local items = UAWB_Collect()
	if table.getn(items) == 0 then UAW_Say(UAWB_SelectionText() .. ". Nothing to build") return end
	if UAWO and UAWO.open then UAWO_Close() end
	if UAWR and UAWR.open then UAWR_Close() end
	UAWB.items = items
	UAWB.index = 1
	UAWB.open = true
	UAWB.opened_frame = UAW.frame
	UAWB.deselected = 0
	UAWB_SetKeys()
	UAW_Say("Build menu, " .. table.getn(items) .. " structures. " .. UAWB_Describe(1))
end

function UAWB_Close(message)
	UAWB.open = false
	UAWB.items = {}
	UAWB_SetKeys()
	if message then UAW_Say(message) end
end

-- Enter: exactly what a click on the build button does (On_Build_Button_Click). If the game can't
-- build it, its click only plays the game's "no" sound and nothing else happens (no placement, no
-- builder sent anywhere); the mod says why. Otherwise the game's placement starts.
function UAWB_Place()
	local e = UAWB.items[UAWB.index]
	if not e then return end
	local builder = (type(CurrentConstructorsList) == "table" and CurrentConstructorsList[1]) or (SelectedObjects and SelectedObjects[1])
	local why = UAWB_Reason(e)
	local player = UAWB_Player()
	local okp, can = pcall(function() return player.Can_Produce_Object(e.type) end)
	local ok, err = pcall(On_Build_Button_Click, nil, e.button)
	if not ok then UAW_Log("build click: " .. tostring(err)) UAW_Say("Cannot place " .. e.name) return end
	if (okp and can == false) or (why and not okp) then
		UAW_Say("Can't build " .. e.name .. ": " .. (why or "not available now"))
		return
	end
	UAWB_Close()
	UAWB_StartPlacing(e, builder)
end

-------------------------------------------------------------------------------- placing a building
-- The game's placement mode puts the building's outline under the mouse and places it on a left click.
-- The mod points the camera at a spot the game recommends for that building (the AI's own
-- Find_Recommended_Structure_Position_And_Angle, else the nearest free spot by the builder, else the
-- builder) with the mouse in the middle of the screen, so the outline stands there.
--   Enter: left click there; the mod checks whether the building went down ("Placed", or "Can't place it here").
--   Escape: right click, the game's cancel.
--   Ctrl+Down / Ctrl+Up: the next / previous free spot, nearest first (UAWB_SpotStep).
--   End with a scanner result: the free spots by that result instead of the builder.
--   The plain arrow keys stay the game's: they scroll the camera, and with it the outline.
--
-- Free spots: the game's own spot finder (Fast_Find_Structure_Placement, what the AI places with) is
-- tried at the builder and on rings around it; each spot is kept once, and only while nothing (a
-- building, a beacon, a unit, anyone's) stands where the new building would go. The list is checked
-- again on every press, so a spot that has since been built on, or that the game turned down, is not
-- offered again. Not online: the finder is the AI's, run only on this machine (UAWNet.lua).

UAWB_SPOT_FILTER = "CanAttack | TacticalBuildableStructure | Stationary + ~Insignificant + ~Bridge + ~Resource + ~Resource_INST"
-- Unit offsets for the 8 compass directions, and the same turned by 22.5 degrees (the game's Lua has
-- no math library); the third value is the angle, for Project_Position should Create_Position fail.
UAWB_DIRS = {
	{{1, 0, 0}, {0.7071, 0.7071, 45}, {0, 1, 90}, {-0.7071, 0.7071, 135}, {-1, 0, 180}, {-0.7071, -0.7071, 225},
		{0, -1, 270}, {0.7071, -0.7071, 315}},
	{{0.9239, 0.3827, 22.5}, {0.3827, 0.9239, 67.5}, {-0.3827, 0.9239, 112.5}, {-0.9239, 0.3827, 157.5},
		{-0.9239, -0.3827, 202.5}, {-0.3827, -0.9239, 247.5}, {0.3827, -0.9239, 292.5}, {0.9239, -0.3827, 337.5}},
}
UAWB_RINGS = {120, 240, 360, 500, 650}
UAWB_SPOTS_STALE = 900 -- frames (30 seconds): the list is searched again after that

function UAWB_PosXYZ(pos)
	if pos == nil then return nil end
	local ok, x, y, z = pcall(function() return pos.Get_Position_X(), pos.Get_Position_Y(), pos.Get_Position_Z() end)
	if ok and type(x) == "number" and type(y) == "number" then return x, y, (type(z) == "number" and z or 0) end
	return nil
end

function UAWB_ObjectPos(obj)
	if obj == nil then return nil end
	local ok, pos = pcall(function() return obj.Get_Position() end)
	if ok then return pos end
	return nil
end

function UAWB_Radius(type_obj, default)
	local ok, r = pcall(function() return type_obj.Get_Hard_Coord_Radius() end)
	if ok and type(r) == "number" and r > 0 then return r end
	return default
end

-- A point dist away from center in direction dir.
function UAWB_Probe(center, cx, cy, cz, dir, dist)
	local ok, pos = pcall(Create_Position, cx + dir[1] * dist, cy + dir[2] * dist, cz)
	if ok and pos then return pos end
	ok, pos = pcall(Project_Position, center, center, dist, dir[3])
	if ok and pos then return pos end
	return nil
end

-- Something (anyone's building, beacon or unit) stands where p's building would go at pos.
function UAWB_Taken(p, pos)
	local x, y = UAWB_PosXYZ(pos)
	if not x then return false end
	local ok, objs = pcall(Find_All_Objects_Of_Type, pos, UAWB_SPOT_FILTER, p.radius + 150)
	if not ok or type(objs) ~= "table" then return false end
	for _, o in ipairs(objs) do
		if TestValid == nil or TestValid(o) then
			local ox, oy = UAWS2_XY(o)
			-- (Not the reserves the game keeps off the map, at 0,0.)
			if ox and not (ox > -1 and ox < 1 and oy > -1 and oy < 1) then
				local okt, t = pcall(function() return o.Get_Type() end)
				local r = (okt and t) and UAWB_Radius(t, 10) or 10
				-- Footprints are not round: a little less than the two radii, so a spot right beside a
				-- building is not thrown away.
				local reach = (p.radius + r) * 0.85
				local dx, dy = ox - x, oy - y
				if dx * dx + dy * dy < reach * reach then return true end
			end
		end
	end
	return false
end

-- The free spots for p's building around center (a position), nearest first.
function UAWB_FindSpots(p, center)
	local spots, seen = {}, {}
	local player = UAWB_Player()
	local cx, cy, cz = UAWB_PosXYZ(center)
	if not player or not cx then return spots end
	local sep = p.radius
	if sep < 40 then sep = 40 end
	local probes, taken = 0, 0
	local function try(pos)
		if not pos then return end
		probes = probes + 1
		local ok, s = pcall(function() return player.Fast_Find_Structure_Placement(p.type, pos, 100) end)
		if not ok or not s then return end
		local x, y = UAWB_PosXYZ(s)
		if not x then return end
		for _, o in ipairs(seen) do
			local dx, dy = o[1] - x, o[2] - y
			if dx * dx + dy * dy < sep * sep then return end
		end
		table.insert(seen, {x, y})
		if UAWB_Taken(p, s) then taken = taken + 1 return end
		local dx, dy = x - cx, y - cy
		table.insert(spots, {pos = s, x = x, y = y, dx = dx, dy = dy, dist = UAWS2_Sqrt(dx * dx + dy * dy)})
	end
	try(center)
	for ring, d in ipairs(UAWB_RINGS) do
		for _, dir in ipairs(UAWB_DIRS[(ring % 2) + 1]) do try(UAWB_Probe(center, cx, cy, cz, dir, d)) end
	end
	table.sort(spots, function(a, b) return a.dist < b.dist end)
	UAW_Log("spots for " .. p.name .. " by " .. p.origin_name .. ": " .. probes .. " tries, " .. table.getn(seen) ..
		" spots, " .. taken .. " taken, " .. table.getn(spots) .. " free")
	return spots
end

-- The spots still free (not built on since, not turned down by the game).
function UAWB_PruneSpots(p)
	local free = {}
	for _, s in ipairs(p.spots or {}) do
		if not s.bad and not UAWB_Taken(p, s.pos) then table.insert(free, s) end
	end
	p.spots = free
end

function UAWB_SpotText(p, i)
	local s = p.spots[i]
	if not s then return "" end
	local where
	if s.dist < 30 then where = "at " .. p.origin_name
	else where = UAW_Floor(s.dist / 10 + 0.5) .. " " .. UAWS2_Direction(s.dx, s.dy) .. " of " .. p.origin_name end
	return "Spot " .. i .. " of " .. table.getn(p.spots) .. ", " .. where
end

function UAWB_GoSpot(p, s)
	if not UAWB_Camera(s.pos) then return false end
	UAW_Cmd("move", "0.5000,0.5000")
	p.center_until = UAW.frame + 15
	p.cur = s
	return true
end

function UAWB_Online()
	return UAWN_Multiplayer and UAWN_Multiplayer()
end

-- Ctrl+Down / Ctrl+Up while placing: the next / previous free spot.
function UAWB_SpotStep(dir)
	local p = UAWB.placing
	if not p or p.stage then return end
	if UAWB_Online() then
		UAW_Say("Choosing a spot is not available online. Move the camera with the arrow keys")
		return
	end
	if not p.spots or UAW.frame - (p.spots_frame or 0) > UAWB_SPOTS_STALE or table.getn(p.spots) == 0 then
		p.spots = UAWB_FindSpots(p, p.spot_center)
		p.spots_frame = UAW.frame
	else
		UAWB_PruneSpots(p)
	end
	local n = table.getn(p.spots)
	if n == 0 then
		UAW_Say("No free spots by " .. p.origin_name .. ". Move the camera with the arrow keys, or pick a place with the scanner and End")
		return
	end
	-- From the spot the camera was put on; if that one is gone (taken, or a new search), by distance.
	local cur, i = p.cur, nil
	if cur then
		for j, s in ipairs(p.spots) do if s == cur then i = j + dir break end end
	end
	if not i then
		local d = cur and cur.dist or -1
		if dir > 0 then
			i = n + 1
			for j, s in ipairs(p.spots) do if s.dist > d then i = j break end end
		else
			i = 0
			for j, s in ipairs(p.spots) do if s.dist < d then i = j end end
		end
	end
	local edge = ""
	if i < 1 then i, edge = 1, "Nearest. " end
	if i > n then i, edge = n, "Farthest. " end
	if not UAWB_GoSpot(p, p.spots[i]) then UAW_Say("Cannot move the camera") return end
	UAW_Say(edge .. UAWB_SpotText(p, i))
end

-- End with a scanner result while placing: the free spots by that result.
function UAWB_SpotsNearResult()
	local p = UAWB.placing
	if not p or p.stage then return end
	local e = UAWS2_Current()
	if not e then return end
	local center = UAWB_ObjectPos(e.obj)
	if not center then UAW_Say("Cannot find " .. e.name) return end
	p.origin_name = e.name
	p.spot_center = center
	p.spots = UAWB_FindSpots(p, center)
	p.spots_frame = UAW.frame
	p.cur = nil
	if table.getn(p.spots) == 0 then
		UAW_Say("No free spots by " .. e.name .. ". Move the camera with the arrow keys")
		return
	end
	if not UAWB_GoSpot(p, p.spots[1]) then UAW_Say("Cannot move the camera") return end
	UAW_Say("Free spots by " .. e.name .. ", " .. table.getn(p.spots) .. ". " .. UAWB_SpotText(p, 1))
end

function UAWB_Count(type_name, player)
	local n = 0
	local ok, list = pcall(Find_All_Objects_Of_Type, "Stationary", player)
	if ok and type(list) == "table" then n = table.getn(list) end
	local okt, of_type = pcall(Find_All_Objects_Of_Type, type_name, player)
	if okt and type(of_type) == "table" then n = n + table.getn(of_type) end
	return n
end

function UAWB_Camera(target)
	local okt, old_yaw, old_pitch = pcall(function() return Point_Camera_At.Set_Transition_Time(0, 0) end)
	local ok, err = pcall(Point_Camera_At, target)
	if okt and old_yaw ~= nil then pcall(function() Point_Camera_At.Set_Transition_Time(old_yaw, old_pitch) end) end
	if not ok then UAW_LogOnce("placing camera: " .. tostring(err)) end
	return ok
end

function UAWB_StartPlacing(e, builder)
	local player = UAWB_Player()
	local okn, type_name = pcall(function() return e.type.Get_Name() end)
	local p = {name = e.name, type = e.type, type_name = okn and tostring(type_name) or "", cost = e.cost}
	p.count = UAWB_Count(p.type_name, player)
	local okc, credits = pcall(function() return player.Get_Raw_Materials() end)
	p.credits = okc and credits or nil
	p.radius = UAWB_Radius(e.type, 40)
	p.origin_name = "your builder"
	-- Where to put it: what the game recommends, else the nearest free spot by the builder (each only if
	-- nothing stands there). Not online: those are the AI's searches, run only on this machine, and one
	-- that drew on the battle's shared random numbers would put the players' games out of step
	-- (UAWNet.lua). Online the camera goes to the builder.
	local spot, how = nil, nil
	local online = UAWB_Online()
	if not online then
		local ok, pos = pcall(function() return player.Find_Recommended_Structure_Position_And_Angle(e.type) end)
		if ok and pos and UAWB_PosXYZ(pos) and not UAWB_Taken(p, pos) then spot, how = pos, "recommended" end
		p.spot_center = UAWB_ObjectPos(builder)
		if p.spot_center then
			p.spots = UAWB_FindSpots(p, p.spot_center)
			p.spots_frame = UAW.frame
		end
		if not spot and p.spots and table.getn(p.spots) > 0 then
			spot, how = p.spots[1].pos, "free spot"
			p.cur = p.spots[1]
		end
	end
	UAW_Log("placing " .. p.name .. ": " .. tostring(how))
	local moved = spot and UAWB_Camera(spot)
	if not moved then p.cur = nil end
	if not moved and builder then moved = UAWB_Camera(builder) end
	UAW_Cmd("move", "0.5000,0.5000")
	-- The game takes a moment to enter placement mode and the camera to settle: keep the mouse (and so
	-- the building's outline) in the middle of the screen for the first second.
	p.center_until = UAW.frame + 30
	UAWB.placing = p
	UAWB_SetKeys()
	local where = "by your builder"
	if how == "recommended" then where = "at a good spot near your base"
	elseif how == "free spot" then where = "at a free spot by your builder" end
	local short = UAWB_CreditsShort(e)
	local money = short and (" You need " .. short .. " more credits.") or ""
	local n = p.spots and table.getn(p.spots) or 0
	local choose = ""
	if n > 1 or (n == 1 and how == "recommended") then
		choose = " " .. n .. " free spots, Control Down and Up choose."
	elseif not online and n == 0 then
		choose = " No free spot found nearby, move the camera with the arrow keys."
	end
	UAW_Say("Placing " .. p.name .. " " .. where .. "." .. money .. choose .. " Enter places it, Escape cancels")
end

-- Enter: one left click in the middle of the screen, where the outline is, and nothing else. If the
-- game turns the spot down it stays in placement mode: move the camera (Ctrl+Down, the arrow keys, or
-- the scanner and End) and press Enter again.
function UAWB_PlaceHere()
	local p = UAWB.placing
	if not p or p.stage then return end
	p.center_until = nil
	p.stage = "click"
	p.next_at = UAW.frame
end

function UAWB_CancelPlacing()
	if not UAWB.placing then return end
	UAWB.placing = nil
	UAWB_SetKeys()
	UAW_Cmd("rclick", "0.5000,0.5000")
	UAW_Say("Placement cancelled")
end

-- Did the building go down? (Another of your buildings, or its cost was paid.)
function UAWB_Placed(p, player)
	if UAWB_Count(p.type_name, player) > p.count then return true end
	local okc, credits = pcall(function() return player.Get_Raw_Materials() end)
	return okc and p.credits and p.cost and p.cost > 0 and p.credits - credits >= p.cost * 0.5
end

function UAWB_PlacingUpdate()
	local p = UAWB.placing
	if not p then return end
	local player = UAWB_Player()
	if not p.stage and p.center_until and UAW.frame <= p.center_until and UAW.frame % 5 == 0 then
		UAW_Cmd("move", "0.5000,0.5000")
	end
	if not p.stage then
		-- Placed some other way (a mouse click): the mod lets go of Enter and Escape.
		if UAW.frame % 30 == 0 and UAWB_Placed(p, player) then
			UAWB.placing = nil
			UAWB_SetKeys()
			UAW_Say("Placed " .. p.name)
		end
		return
	end
	if UAW.frame < p.next_at then return end
	if p.stage == "click" then
		UAW_Cmd("click", "0.5000,0.5000")
		p.stage, p.next_at = "check", UAW.frame + 12
	elseif p.stage == "check" then
		if UAWB_Placed(p, player) then
			UAWB.placing = nil
			UAWB_SetKeys()
			UAW_Say("Placed " .. p.name)
		else
			-- The game turned the click down (it does so with its outline shown red and nothing sent):
			-- say what can be told from here, then stay in placement.
			p.stage = nil
			local short = UAWB_CreditsShort(p)
			local why
			if short then why = "you need " .. short .. " more credits"
			else
				why = "the game turned this spot down, something is in the way or the ground can't be built on"
				-- Not offered again by Control Down / Up.
				if p.cur then p.cur.bad = true end
			end
			local how = "Control Down for the next free spot, or move the camera with the arrow keys"
			if UAWB_Online() then how = "Move the camera with the arrow keys" end
			UAW_Say("Can't place " .. p.name .. " here: " .. why .. ". " .. how .. ", then Enter. Escape cancels")
		end
	end
end

function UAWB_Key(k)
	local vk = k % 256
	-- Ctrl+F11: a snapshot of the match into the log (UAWDiag.lua).
	if vk == UAW_VK.F11 and UAW_Floor(k / 512) % 2 == 1 and UAWD_Snapshot then
		local ok, err = pcall(UAWD_Snapshot)
		if not ok then UAW_Log("snapshot: " .. tostring(err)) UAW_Say("Snapshot failed, see the log") end
		return
	end
	if vk == UAW_VK.F2 and k < 256 then
		UAW_Say(UAWB_Resources())
		return
	end
	if UAWC_Key and vk == UAWC_VK and k < 256 then
		UAWC_Key()
		return
	end
	-- The mod's settings, while open, take their keys first.
	if UAWS and UAWS.open then
		if UAWS_Key(k) then return end
	end
	-- Placing a building: Enter places it, Escape cancels, Ctrl+Down / Ctrl+Up go through the free
	-- spots. The scanner keeps working (End moves the camera, and so the outline, to a free spot by its
	-- result; online, onto the result itself); Z and R open menus, so they cancel the placement.
	if UAWB.placing then
		if vk == UAW_VK.ENTER and k < 256 then UAWB_PlaceHere() return end
		if vk == UAW_VK.ESC and k < 256 then UAWB_CancelPlacing() return end
		if (vk == UAW_VK.DOWN or vk == UAW_VK.UP) and k == vk + 512 then
			UAWB_SpotStep(vk == UAW_VK.DOWN and 1 or -1)
			return
		end
		if vk == UAW_VK.END and k < 256 and not UAWB_Online() and UAWS2 and UAWS2.list and UAWS2.index > 0 then
			UAWB_SpotsNearResult()
			return
		end
		if (vk == UAWB_VK_Z or vk == UAWR_VK_R) and k < 256 then UAWB_CancelPlacing() end
	end
	-- R and the open research menu.
	if UAWR_Key and (vk == UAWR_VK_R or UAWR.open) then
		if UAWR_Key(k) then return end
	end
	-- An open smart menu takes its keys first.
	if UAWO and UAWO.open and UAWO_Key then
		if UAWO_Key(k) then return end
	end
	if vk == UAWB_VK_Z and k < 256 then
		if UAWB.open then UAWB_Close("Build menu closed") return end
		if UAWB_BuildersSelected() then UAWB_Open() return end
		if type(Select_Next_Builder) ~= "function" or not TestValid(BuilderButton) or BuilderButton.Get_Hidden() then
			UAW_Say("No builders")
			return
		end
		pcall(Select_Next_Builder)
		UAWB.announce_at = UAW.frame + 12
		return
	end
	if not UAWB.open then
		-- F1: the mod's settings. Shift+F1: the tooltip of the scanner's result or of your selection
		-- (UAWTooltip.lua).
		if vk == UAW_VK.F1 and k < 256 and UAWS_Open then
			UAWS_Open()
			return
		end
		if vk == UAW_VK.F1 and k < 512 and UAWT_Here then
			if not UAWT_Here() then UAW_Say("Nothing to describe. Select something, or pick it with the scanner") end
			return
		end
		if vk == UAW_VK.ENTER and k < 256 then
			if UAWO_Enter then UAWO_Enter() end
			return
		end
		-- Shift+Enter: orders for your selection on the scanner's result, yours or not.
		if vk == UAW_VK.ENTER and k < 512 then
			if UAWO_OrdersOnResult then UAWO_OrdersOnResult() end
			return
		end
		if UAWS2_Key then UAWS2_Key(k) end
		return
	end
	local n = table.getn(UAWB.items)
	if vk == UAW_VK.DOWN then UAWB.index = UAWB.index + 1
	elseif vk == UAW_VK.UP then UAWB.index = UAWB.index - 1
	elseif vk == UAW_VK.HOME then UAWB.index = 1
	elseif vk == UAW_VK.END then UAWB.index = n
	elseif vk == UAW_VK.PGDN then UAWB.index = UAWB.index + 5
	elseif vk == UAW_VK.PGUP then UAWB.index = UAWB.index - 5
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then UAWB_Place() return
	elseif vk == UAW_VK.ESC then UAWB_Close("Build menu closed") return
	elseif vk == UAW_VK.F1 then
		UAWB_Help()
		return
	else return end
	if UAWB.index < 1 then UAWB.index = n end
	if UAWB.index > n then UAWB.index = 1 end
	UAW_Say(UAWB_Describe(UAWB.index))
end

-- The arrow keys scroll the camera in a match. By default the game scrolls with Up / Down and turns
-- the camera with Left / Right. The DLL's keyboard hook turns each arrow into:
--   the key the game's own scroll command is set to (Keyboard Configuration: Scroll Up / Down /
--     Left / Right), held as long as the arrow is, when that key is not the arrow itself;
--   for Left / Right when the game names no scroll key for them: the game's edge scrolling (the
--     mouse held at that edge of the screen while the arrow is down, back in the middle after), so
--     they scroll instead of turning the camera. (Settings, F1: "Left and Right arrows, rotate the
--     camera" gives them back to the game.)
-- Not while a mod menu is open (the menus use the arrows), not with Ctrl or Alt held.
UAWB_SCROLL = {{vk = 38, command = "COMMAND_SCROLL_UP", edge = 259}, {vk = 40, command = "COMMAND_SCROLL_DOWN", edge = 260},
	{vk = 37, command = "COMMAND_SCROLL_LEFT", edge = 257, side = true}, {vk = 39, command = "COMMAND_SCROLL_RIGHT", edge = 258, side = true}}

function UAWB_ScrollRemap()
	if not UAWB.remap_text or UAW.frame >= (UAWB.remap_check or 0) then
		-- The game's scroll keys, looked up again every 10 seconds (Keyboard Configuration can change them).
		UAWB.remap_check = UAW.frame + 300
		local rotate = UAWS_ArrowsRotate and UAWS_ArrowsRotate()
		local list = {}
		local said = {}
		local edge_used = false
		for _, s in ipairs(UAWB_SCROLL) do
			local vk, mods, text = nil, nil, nil
			if UAWN_CommandKey then vk, mods, text = UAWN_CommandKey(s.command) end
			table.insert(said, s.command .. "=" .. tostring(text or mods))
			if s.side and rotate then
				-- left to the game: it turns the camera
			elseif vk and (mods == nil or mods == "") and not (s.side and vk == s.vk) then
				if vk ~= s.vk then table.insert(list, s.vk .. "=" .. vk) end
			elseif s.side then
				-- No scroll key for this side, or the arrow itself (which also turns the camera):
				-- edge scrolling, so the arrow only scrolls.
				table.insert(list, s.vk .. "=" .. s.edge)
				edge_used = true
			end
		end
		local t = table.concat(list, ",")
		if t ~= UAWB.remap_text then
			UAW_Log("arrow keys scroll with: " .. table.concat(said, " ") .. " -> remap " .. (t ~= "" and t or "none") ..
				(rotate and " (Left / Right rotate, as set)" or ""))
			if edge_used and UAWS_EnsureEdgeScroll then UAWS_EnsureEdgeScroll() end
		end
		UAWB.remap_text = t
	end
	local menu = UAWB.open or (UAWO and UAWO.open) or (UAWR and UAWR.open) or (UAWS and UAWS.open)
	local want = (not menu) and UAWB.remap_text or ""
	if want ~= UAWB.remap_sent or UAW.frame % 10 == 0 then
		UAWB.remap_sent = want
		UAW_Cmd("remap", want)
	end
end

-- Called every frame by UAW_Update while a match is on.
function UAW_Match_Update(scene)
	if not UAWB_IsCommandBar() then return end
	local k = UAW_Cmd("key", UAW.id)
	if k == -1 then
		-- A menu over the battle (the results screen, a save dialog) has the keys: let go of ours,
		-- and close our menus so they cannot act later.
		if UAWB.open then UAWB.open = false UAWB.items = {} end
		if UAWO and UAWO.open then UAWO.open = false UAWO.items = {} UAWO.target = nil end
		if UAWR and UAWR.open then UAWR.open = false UAWR.items = {} end
		UAW.swallowing = nil
		return
	end
	UAWB_SetKeys()
	if UAWS_FirstRun and UAW.frame > 60 then
		local okf, errf = pcall(UAWS_FirstRun)
		if not okf then UAW_LogOnce("settings first run: " .. tostring(errf)) end
	end
	local okr, errr = pcall(UAWB_ScrollRemap)
	if not okr then UAW_LogOnce("scroll remap: " .. tostring(errr)) end
	local guard = 0
	while k and k > 0 and guard < 16 do
		local ok, err = pcall(UAWB_Key, k)
		if not ok then UAW_LogOnce("build key: " .. tostring(err)) end
		guard = guard + 1
		k = UAW_Cmd("key", UAW.id)
	end
	if UAWO_Update then
		local ok, err = pcall(UAWO_Update)
		if not ok then UAW_LogOnce("smart menu update: " .. tostring(err)) end
	end
	if UAWR_Update then pcall(UAWR_Update) end
	if UAWC_Update then
		local okc, errc = pcall(UAWC_Update)
		if not okc then UAW_LogOnce("campaign trainer: " .. tostring(errc)) end
	end
	if UAWD_Update then UAWD_Update() end
	local okp, errp = pcall(UAWB_PlacingUpdate)
	if not okp then UAW_LogOnce("placing: " .. tostring(errp)) end
	if UAWB.announce_at and UAW.frame >= UAWB.announce_at then
		UAWB.announce_at = nil
		if UAWB_BuildersSelected() then
			UAW_Say(UAWB_SelectionText() .. ". Z again for the build menu")
		else
			UAW_Say(UAWB_SelectionText())
		end
	end
	-- The builders were deselected (a click, a group key): the list no longer fits. The command bar
	-- rebuilds its selection for a moment as the menu opens, so it must stay deselected a while.
	if UAWB.open and UAW.frame - (UAWB.opened_frame or 0) > 30 and not UAWB_BuildersSelected() then
		UAWB.deselected = (UAWB.deselected or 0) + 1
		if UAWB.deselected > 15 then UAWB_Close("Build menu closed") end
	else
		UAWB.deselected = 0
	end
end
