LUA_PREP = true
-- UAW Access in a match: Hierarchy walkers (and anything else with hard point sockets).
-- Enter on a selected walker opens its smart menu with its parts first (legs, back, head ...), each
-- saying what is on it; then what it produces, Stop and its abilities, as for any unit.
--   Enter on a part: what can go on that socket (Walker_HardPoint_Scene / HP_Configuration_Radial_Menu_Scene
--   data: socket.Get_Tactical_Hardpoint_Upgrades, sorted by Tactical_UI_Build_Queue_Order). Enter builds it
--   with the game's own Network_Build_Hard_Point event and goes back to the parts. A part being built
--   offers Cancel (Network_Cancel_Build_Hard_Point), a finished one Sell (Network_Sell_Object).
--   Escape goes back one level; from the parts it closes the menu.
-- When something the mod ordered is finished, it says so.

-- The three walkers (from their GameObject scripts, WalkerPuzzle / AssemblyPuzzle / WalkerSciencePuzzle):
--   Habitat: 4 back panels and 4 legs to build on; it falls when 2 of its 4 cooling nodes are destroyed.
--   Assembly: face cap, left and right arm, 4 legs; losing an arm opens that side's shield, and with both
--     shields down the core can be hit; it falls when the core is destroyed.
--   Science: 3 horns and 3 legs; its core sits behind a shield; it falls when the core is destroyed.
-- The menu starts with a Status line about that, then the parts, head first, then body, then legs.
-- A part that has been destroyed stays in the list as "destroyed" (the game replaces it with wreckage).
-- Once something is built on a part, the game hides that part's build menu (the walker scripts turn its
-- GUI off): it can be sold (if the game allows) but not replaced, so the mod offers the same.

UAWW = {watch = {}, known = {}}

-- The parts a walker had when the menu first saw it (game objects compare with ==, not as table keys).
function UAWW_Known(walker, create)
	for i = table.getn(UAWW.known), 1, -1 do
		local k = UAWW.known[i]
		if TestValid and not TestValid(k.walker) then
			table.remove(UAWW.known, i)
		elseif k.walker == walker then
			return k.map
		end
	end
	if not create then return nil end
	local map = {}
	table.insert(UAWW.known, {walker = walker, map = map})
	return map
end
UAWW_KINDS = {part = true, part_lost = true, walker_status = true, hardpoint = true, hp_cancel = true, hp_sell = true}

local BEHAVIOR_SOCKET = 38       -- a socket that hard points can be built on
local BEHAVIOR_UNDER_CONSTRUCTION = 39
local BEHAVIOR_BUILT = 40

function UAWW_Has(o, behavior)
	local ok, r = pcall(function() return o.Has_Behavior(behavior) end)
	return ok and r == true
end

function UAWW_TypeName(o)
	local ok, n = pcall(function() return o.Get_Type().Get_Name() end)
	if ok and n then return tostring(n) end
	return ""
end

-- Head parts first, then the body (arms, back panels), then legs.
function UAWW_Rank(type_name)
	local t = string.upper(type_name or "")
	if string.find(t, "FACE") or string.find(t, "HORN") or string.find(t, "CROWN") or string.find(t, "HEAD") then return 1 end
	if string.find(t, "LEG") then return 3 end
	return 2
end

function UAWW_Order(a, b)
	local ra, rb = UAWW_Rank(a), UAWW_Rank(b)
	if ra ~= rb then return ra < rb end
	return a < b
end

-- The customizable sockets of a walker, in that order.
function UAWW_Sockets(walker)
	local out = {}
	local ok, list = pcall(function() return walker.Get_All_Hard_Points() end)
	if not ok or type(list) ~= "table" then return out end
	for _, hp in pairs(list) do
		if (TestValid == nil or TestValid(hp)) and UAWW_Has(hp, BEHAVIOR_SOCKET) then table.insert(out, hp) end
	end
	table.sort(out, function(a, b) return UAWW_Order(UAWW_TypeName(a), UAWW_TypeName(b)) end)
	return out
end

function UAWW_Health(o)
	local ok, h = pcall(function() return o.Get_Health() end)
	if not (ok and type(h) == "number") then ok, h = pcall(function() return o.Get_Hull() end) end
	if ok and type(h) == "number" then return h end
	return nil
end

-- The walker's vital parts, from its hard points' type names.
function UAWW_Vitals(walker)
	local v = {cooling = {}, cooling_lost = 0, shields = {}, shields_lost = {}}
	local ok, list = pcall(function() return walker.Get_All_Hard_Points() end)
	if not ok or type(list) ~= "table" then return v end
	for _, hp in pairs(list) do
		if TestValid == nil or TestValid(hp) then
			local t = string.upper(UAWW_TypeName(hp))
			if string.find(t, "_COOLING_DAMAGED_HP") then v.cooling_lost = v.cooling_lost + 1
			elseif string.find(t, "_COOLING_HP%d+$") then table.insert(v.cooling, hp)
			elseif string.find(t, "_CORE_DESTROYED$") then v.core_lost = true
			elseif string.find(t, "_CORE$") then v.core = hp
			elseif string.find(t, "_SHIELD_LEFT_DESTROYED$") then v.shields_lost.left = true
			elseif string.find(t, "_SHIELD_RIGHT_DESTROYED$") then v.shields_lost.right = true
			elseif string.find(t, "_SHIELD_LEFT$") then v.shields.left = hp
			elseif string.find(t, "_SHIELD_RIGHT$") then v.shields.right = hp
			end
		end
	end
	return v
end

function UAWW_Kind(walker)
	local t = string.upper(UAWW_TypeName(walker))
	if string.find(t, "HABITAT") then return "habitat" end
	if string.find(t, "ASSEMBLY") then return "assembly" end
	if string.find(t, "SCIENCE") then return "science" end
	return nil
end

-- "Cooling nodes 3 of 4, weakest at 40 percent, it falls when 2 are destroyed".
function UAWW_StatusText(walker)
	local v = UAWW_Vitals(walker)
	local kind = UAWW_Kind(walker)
	local parts = {}
	local alive = table.getn(v.cooling)
	if alive > 0 or v.cooling_lost > 0 then
		local total = alive + v.cooling_lost
		if total < 4 and kind == "habitat" then total = 4 end
		local s = "cooling nodes " .. alive .. " of " .. total
		local weakest = nil
		for _, hp in ipairs(v.cooling) do
			local h = UAWW_Health(hp)
			if h and h < 0.995 and (weakest == nil or h < weakest) then weakest = h end
		end
		if weakest then s = s .. ", weakest at " .. UAWW_Percent(weakest) end
		table.insert(parts, s)
	end
	for _, side in ipairs({"left", "right"}) do
		local hp = v.shields[side]
		if hp then
			local h = UAWW_Health(hp)
			table.insert(parts, side .. " shield" .. (h and h < 0.995 and (" " .. UAWW_Percent(h)) or ", whole"))
		elseif v.shields_lost[side] then
			table.insert(parts, side .. " shield down")
		end
	end
	if v.core then
		local h = UAWW_Health(v.core)
		table.insert(parts, "core" .. (h and h < 0.995 and (" " .. UAWW_Percent(h)) or ", whole"))
	elseif v.core_lost then
		table.insert(parts, "core destroyed")
	end
	local s = table.getn(parts) > 0 and table.concat(parts, ", ") or "no vital parts found"
	return s
end

function UAWW_StatusHelp(walker)
	local kind = UAWW_Kind(walker)
	if kind == "habitat" then
		return "The Habitat Walker falls when 2 of its 4 cooling nodes are destroyed. Its back panels and legs take upgrades."
	elseif kind == "assembly" then
		return "The Assembly Walker falls when its core is destroyed. Destroying an arm brings down the shield on that side; with both shields down the core can be hit. Its face cap, arms and legs take upgrades."
	elseif kind == "science" then
		return "The Science Walker falls when its core is destroyed; the core is protected by a shield. Its horns and legs take upgrades."
	end
	return "The walker's vital parts."
end

-- What is on a socket: the object, and whether it is still being built.
function UAWW_Contents(socket)
	local ok, c = pcall(function() return socket.Get_Build_Pad_Contents() end)
	if ok and c ~= nil and (TestValid == nil or TestValid(c)) then
		return c, UAWW_Has(c, BEHAVIOR_UNDER_CONSTRUCTION)
	end
	-- Fall back on the hard points attached to the socket itself.
	local okl, list = pcall(function() return socket.Get_All_Hard_Points() end)
	if okl and type(list) == "table" then
		for _, hp in pairs(list) do
			local okp, parent = pcall(function() return hp.Get_Hard_Point_Parent() end)
			if okp and parent == socket and (TestValid == nil or TestValid(hp)) then
				return hp, UAWW_Has(hp, BEHAVIOR_UNDER_CONSTRUCTION)
			end
		end
	end
	return nil, false
end

function UAWW_Percent(x)
	return UAW_Floor(x * 100 + 0.5) .. " percent"
end

-- The parts as menu entries: Status first, then each part (and parts that were destroyed since the
-- menu last saw them). Parts with the same name get numbers.
function UAWW_Parts(walker)
	local items = {}
	local sockets = UAWW_Sockets(walker)
	local known = UAWW_Known(walker, false)
	if table.getn(sockets) == 0 and not known then return items end
	local counts, seen = {}, {}
	-- "Habitat Walker Leg 1" -> "Leg 1": the walker's name is already said.
	local prefix = UAWB_Name(walker) .. " "
	local function part_name(s)
		local n = UAWB_Name(s)
		if n == "unknown" then n = UAWO_Pretty(UAWW_TypeName(s)) end
		if string.len(n) > string.len(prefix) and string.sub(n, 1, string.len(prefix)) == prefix then
			n = string.sub(n, string.len(prefix) + 1)
		end
		return n
	end
	for _, s in ipairs(sockets) do
		local n = part_name(s)
		counts[n] = (counts[n] or 0) + 1
	end
	-- This walker's parts as first seen (type name -> spoken name), so lost ones can be listed.
	known = known or UAWW_Known(walker, true)
	local present = {}
	for _, s in ipairs(sockets) do
		local n = part_name(s)
		if counts[n] > 1 and not string.find(n, "%d$") then
			seen[n] = (seen[n] or 0) + 1
			n = n .. " " .. seen[n]
		end
		local tn = UAWW_TypeName(s)
		present[tn] = {kind = "part", name = n, socket = s, walker = walker}
		if not known[tn] then known[tn] = n end
	end
	local order = {}
	for tn, _ in pairs(known) do table.insert(order, tn) end
	table.sort(order, UAWW_Order)
	table.insert(items, {kind = "walker_status", name = "Status", walker = walker})
	for _, tn in ipairs(order) do
		table.insert(items, present[tn] or {kind = "part_lost", name = known[tn], walker = walker})
	end
	return items
end

-- The parts of a walker (or anything with hard points) that can still be hit, for attacking an
-- enemy's: {obj, name, type_name} in head, body, legs order. Empty sockets, parts still being built
-- and the markers the game leaves for destroyed ones (..._DESTROYED, ..._DAMAGED_HP) are left out.
-- Names lose the walker's own ("Habitat Walker Leg 1" -> "Leg 1"); repeats get numbers.
function UAWW_TargetParts(walker)
	local out = {}
	local ok, list = pcall(function() return walker.Get_All_Hard_Points() end)
	if not ok or type(list) ~= "table" then return out end
	local prefix = UAWB_Name(walker) .. " "
	local seen_obj = {}
	local function add(hp)
		if hp == nil or seen_obj[hp] or (TestValid and not TestValid(hp)) then return end
		seen_obj[hp] = true
		if UAWW_Has(hp, BEHAVIOR_SOCKET) or UAWW_Has(hp, BEHAVIOR_UNDER_CONSTRUCTION) then return end
		local tn = UAWW_TypeName(hp)
		local up = string.upper(tn)
		if string.find(up, "_DESTROYED$") or string.find(up, "_DAMAGED_HP") then return end
		local h = UAWW_Health(hp)
		if h ~= nil and h <= 0 then return end
		local n = UAWB_Name(hp)
		if n == "unknown" then n = UAWO_Pretty and UAWO_Pretty(tn) or tn end
		if string.len(n) > string.len(prefix) and string.sub(n, 1, string.len(prefix)) == prefix then
			n = string.sub(n, string.len(prefix) + 1)
		end
		table.insert(out, {obj = hp, name = n, type_name = tn})
	end
	for _, hp in pairs(list) do
		if UAWW_Has(hp, BEHAVIOR_SOCKET) then
			local c, building = UAWW_Contents(hp)
			if c and not building then add(c) end
		else
			add(hp)
		end
	end
	table.sort(out, function(a, b)
		if a.name == b.name then return a.type_name < b.type_name end
		return UAWW_Order(a.type_name, b.type_name)
	end)
	local counts, seen = {}, {}
	for _, p in ipairs(out) do counts[p.name] = (counts[p.name] or 0) + 1 end
	for _, p in ipairs(out) do
		if counts[p.name] > 1 and not string.find(p.name, "%d$") then
			seen[p.name] = (seen[p.name] or 0) + 1
			p.name = p.name .. " " .. seen[p.name]
		end
	end
	return out
end

-- "8 parts: Cooling Node 1 100 percent, Leg 1 40 percent, ..." (for a walker you have nothing selected for).
function UAWW_TargetPartsText(walker)
	local parts = UAWW_TargetParts(walker)
	if table.getn(parts) == 0 then return nil end
	local t = {}
	for _, p in ipairs(parts) do
		local h = UAWW_Health(p.obj)
		table.insert(t, p.name .. (h and (" " .. UAWW_Percent(h)) or ""))
	end
	return table.getn(parts) .. (table.getn(parts) == 1 and " part: " or " parts: ") .. table.concat(t, ", ")
end

-- Who is building what, as the mod ordered it: socket -> type.
function UAWW_Ordered(socket)
	for _, w in ipairs(UAWW.watch) do if w.socket == socket then return w end end
	return nil
end

function UAWW_Cooldown(socket)
	local ok, p = pcall(function() return socket.Get_Socket_Build_Cooldown_Progress() end)
	if ok and type(p) == "number" and p < 1 then return 1 - p end
	return nil
end

-- "Leg 1, Plasma Cannon, health 80 percent" / "empty" / "building Plasma Cannon, 40 percent".
function UAWW_PartState(e)
	local socket = e.socket
	if TestValid and not TestValid(socket) then return "destroyed" end
	local c, building = UAWW_Contents(socket)
	if c and building then
		local s = "building"
		local w = UAWW_Ordered(socket)
		if w then s = s .. " " .. w.name end
		local okp, p = pcall(function() return c.Get_Tactical_Build_Percent_Done() end)
		if okp and type(p) == "number" then s = s .. ", " .. UAWW_Percent(p) end
		return s
	end
	if c then
		local s = UAWB_Name(c)
		local okh, h = pcall(function() return c.Get_Hull() end)
		if not (okh and type(h) == "number") then okh, h = pcall(function() return c.Get_Health() end) end
		if okh and type(h) == "number" and h < 0.995 then s = s .. ", health " .. UAWW_Percent(h) end
		return s
	end
	local w = UAWW_Ordered(socket)
	if w and not w.seen then return "starting " .. w.name end
	local s = "empty"
	local cd = UAWW_Cooldown(socket)
	if cd then s = s .. ", recharging, " .. UAWW_Percent(cd) .. " left" end
	return s
end

function UAWW_DescribePart(e)
	return e.name .. ", " .. UAWW_PartState(e)
end

-- What can go on one socket, in the game's order.
function UAWW_Options(e)
	local socket, player = e.socket, UAWB_Player()
	local items = {}
	local c, building = UAWW_Contents(socket)
	if c and building then
		local okc, can = pcall(function() return socket.Can_Cancel_Build() end)
		local w = UAWW_Ordered(socket)
		table.insert(items, {kind = "hp_cancel", name = "Cancel building" .. (w and (" " .. w.name) or ""),
			can = not okc or can ~= false, socket = socket, part = e.name})
		return items
	end
	local built_type = nil
	if c then
		-- Built on: the game turns this part's build menu off, so only selling is left.
		local oks, sellable = pcall(function() return c.Can_Object_Be_Sold() end)
		if oks and sellable then
			table.insert(items, {kind = "hp_sell", name = "Sell " .. UAWB_Name(c), object = c, socket = socket, part = e.name})
		end
		return items
	end
	local ok, list = pcall(function() return socket.Get_Tactical_Hardpoint_Upgrades(true, false, true) end)
	if not ok or type(list) ~= "table" then
		if not ok then UAW_LogOnce("hardpoint upgrades: " .. tostring(list)) end
		return items
	end
	local options = {}
	for _, t in pairs(list) do
		local okl, story_locked = pcall(function() return player.Is_Object_Type_Locked(t, STORY) end)
		if not (okl and story_locked == true) then
			local oko, order = pcall(function() return t.Get_Type_Value("Tactical_UI_Build_Queue_Order") end)
			table.insert(options, {t = t, order = (oko and type(order) == "number") and order or 1000})
		end
	end
	table.sort(options, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return UAWB_Name(a.t) < UAWB_Name(b.t)
	end)
	for _, o in ipairs(options) do
		local t = o.t
		local okk, locked = pcall(function() return player.Is_Object_Type_Locked(t) end)
		local okc, cost = pcall(function() return t.Get_Tactical_Build_Cost() end)
		local item = {kind = "hardpoint", name = UAWB_Name(t), type = t, socket = socket, part = e.name,
			cost = (okc and type(cost) == "number") and cost or nil, locked = okk and locked == true,
			here = built_type ~= nil and built_type == t}
		table.insert(items, item)
	end
	return items
end

-- Why a hard point cannot be built now, or nil.
function UAWW_Reason(e)
	if e.here then return "already on this part" end
	if e.locked then return UAWO_Requires(e.type) or "not available now" end
	local cd = UAWW_Cooldown(e.socket)
	if cd then return "this part is recharging, " .. UAWW_Percent(cd) .. " left" end
	local credits = UAWO_Credits()
	if credits and e.cost and credits < e.cost then
		return "need " .. UAWB_Need(e.cost, credits) .. " more credits"
	end
	return nil
end

function UAWW_Describe(e)
	if e.kind == "part" then return UAWW_DescribePart(e) end
	if e.kind == "walker_status" then return "Status, " .. UAWW_StatusText(e.walker) end
	if e.kind == "part_lost" then return e.name .. ", destroyed" end
	local s = e.name
	if e.kind == "hardpoint" then
		if e.cost then s = s .. ", " .. UAW_Floor(e.cost + 0.5) .. " credits" end
		local why = UAWW_Reason(e)
		if why then s = s .. ", unavailable: " .. why end
	elseif e.kind == "hp_cancel" and not e.can then
		s = s .. ", unavailable"
	end
	return s
end

-- Enter on a part: its options, one level down.
function UAWW_OpenPart(e)
	if TestValid and not TestValid(e.socket) then UAW_Say(e.name .. " is destroyed") return end
	local items = UAWW_Options(e)
	if table.getn(items) == 0 then
		if UAWW_Contents(e.socket) then
			UAW_Say(UAWW_DescribePart(e) .. ". It stays until it is destroyed; then the part takes a new one")
		else
			UAW_Say(UAWW_DescribePart(e) .. ". Nothing can be built here")
		end
		return
	end
	UAWO_Push(UAWW_DescribePart(e) .. ", " .. table.getn(items) .. " options", items)
end

function UAWW_Use(e)
	local player = UAWB_Player()
	if e.kind == "walker_status" then UAW_Say(UAWW_StatusText(e.walker)) return end
	if e.kind == "part_lost" then UAW_Say(e.name .. " is destroyed. Nothing can be built on it") return end
	if TestValid and not TestValid(e.socket) then UAWO_Pop(e.part .. " is destroyed") return end
	if e.kind == "hardpoint" then
		local why = UAWW_Reason(e)
		if why then UAW_Say("Can't build " .. e.name .. ": " .. why) return end
		local okc, can = pcall(function() return e.socket.Can_Build(e.type, true, true) end)
		if not (okc and can == true) then
			if not okc then UAW_LogOnce("Can_Build: " .. tostring(can)) end
			UAW_Say("Can't build " .. e.name .. " on " .. e.part .. " now")
			return
		end
		local ok, err = pcall(Send_GUI_Network_Event, "Network_Build_Hard_Point", {e.socket, e.type, player})
		if not ok then UAW_Log("build hard point: " .. tostring(err)) UAW_Say("Cannot build " .. e.name) return end
		for i = table.getn(UAWW.watch), 1, -1 do
			if UAWW.watch[i].socket == e.socket then table.remove(UAWW.watch, i) end
		end
		table.insert(UAWW.watch, {socket = e.socket, type = e.type, name = e.name, part = e.part, seen = false})
		UAWO_Pop("Building " .. e.name .. " on " .. e.part)
	elseif e.kind == "hp_cancel" then
		if not e.can then UAW_Say("This build can't be cancelled now") return end
		local ok, err = pcall(Send_GUI_Network_Event, "Network_Cancel_Build_Hard_Point", {e.socket, player})
		if not ok then UAW_Log("cancel hard point: " .. tostring(err)) UAW_Say("Cannot cancel") return end
		for i = table.getn(UAWW.watch), 1, -1 do
			if UAWW.watch[i].socket == e.socket then table.remove(UAWW.watch, i) end
		end
		UAWO_Pop("Cancelled on " .. e.part)
	elseif e.kind == "hp_sell" then
		if TestValid and not TestValid(e.object) then UAWO_Pop("It is gone") return end
		local ok, err = pcall(Send_GUI_Network_Event, "Network_Sell_Object", {e.object, player})
		if not ok then UAW_Log("sell hard point: " .. tostring(err)) UAW_Say("Cannot sell") return end
		UAWO_Pop("Sold " .. string.gsub(e.name, "^Sell ", "") .. " on " .. e.part)
	end
end

function UAWW_Help(e)
	if e.kind == "walker_status" then return UAWW_StatusHelp(e.walker) end
	if e.kind == "part_lost" then return e.name .. " was destroyed" end
	if e.kind == "part" then
		local c = UAWW_Contents(e.socket)
		if c then
			if UAWT_Object then
				local s = UAWT_Object(c)
				if s then return s end
			end
			local okt, t = pcall(function() return c.Get_Type() end)
			if okt and t then return UAWO_TypeDescription(t, c) or (UAWB_Name(c) .. ", no description") end
		end
		return e.name .. ". Enter shows what can be built on it"
	elseif e.kind == "hardpoint" then
		local s
		if UAWT_Type then
			local okc, cost = pcall(function() return e.type.Get_Tactical_Build_Cost() end)
			local okt, bt = pcall(function() return e.type.Get_Tactical_Build_Time() end)
			s = UAWT_Type(e.type, {e.cost or (okc and cost) or nil, okt and bt or nil})
			local why = UAWW_Reason and UAWW_Reason(e)
			if why then s = "Unavailable: " .. why .. ". " .. (s or "") end
		else
			s = UAWO_TypeDescription(e.type)
			local req = UAWO_Requires(e.type)
			if req then s = (s and (s .. ". ") or "") .. req end
		end
		return s or (e.name .. ", no description")
	elseif e.kind == "hp_cancel" then
		return "Stops building on " .. e.part .. " and gives the credits back"
	elseif e.kind == "hp_sell" then
		return "Removes it from " .. e.part .. " for credits"
	end
	return nil
end

-- Says when a hard point the mod ordered is finished (or was lost before it was).
function UAWW_Update()
	if table.getn(UAWW.watch) == 0 then return end
	if UAW.frame % 15 ~= 0 then return end
	for i = table.getn(UAWW.watch), 1, -1 do
		local w = UAWW.watch[i]
		if TestValid and not TestValid(w.socket) then
			table.remove(UAWW.watch, i)
		else
			local c, building = UAWW_Contents(w.socket)
			if c and building then
				w.seen = true
			elseif c and not building then
				local okt, t = pcall(function() return c.Get_Type() end)
				if (okt and t == w.type) or w.seen then
					table.remove(UAWW.watch, i)
					UAW_Say(w.name .. " finished on " .. w.part)
				end
			elseif w.seen then
				table.remove(UAWW.watch, i)
			else
				w.waits = (w.waits or 0) + 1
				if w.waits > 40 then table.remove(UAWW.watch, i) end
			end
		end
	end
end
