LUA_PREP = true
-- UAW Access in a match: the smart menus (Enter), as in the Dawn of War mod.
-- Enter works on what you used last: your selection, or the scanner's result.
--   Your selection: its actions. Builders: the build menu (UAWBuild.lua). A production building: what it
--     makes ("Architect, 100 credits, 1 of 4"; Enter orders one, exactly as its button does: the game's
--     Networked_Build_Start event after Tactical_Enabler_Can_Produce). Units: Stop, then their special
--     abilities (Enter uses one through the command bar's own Activate_Ability; one that needs a target
--     asks for one: pick it with the scanner and press Enter).
--   The scanner's result, yours: it is selected and its actions open, as above.
--   The scanner's result, not yours, with your units selected: orders on it. First the default order
--     (Attack on an enemy, Move here otherwise), then Attack move, Move here, Guard, and the selection's
--     abilities that take a target, each given on that target.
--   Not yours, with nothing selected: what it is and its health.
-- Orders go out the way the game's own ability buttons do: a GUI network event, handled in this scene
-- on every player's machine (UAW_Network_Order), which gives the order to each unit.
-- An entry that cannot be used says why: cost beyond your credits, the game's requirement text, a cap.
-- In a menu: Up / Down / Home / End move, Enter uses, F1 its description, Escape closes.

UAWO = {open = false, items = {}, stack = {}, index = 1, sel = {}, sel_frame = -1000}

function UAWO_Text(id)
	if id == nil or id == "" then return nil end
	local ok, t = pcall(function() return Get_Game_Text(id) end)
	if ok and t ~= nil then
		t = tostring(t)
		if t ~= "" and string.sub(t, 1, 1) ~= "[" then return t end
	end
	return nil
end

function UAWO_Pretty(name)
	local s = string.gsub(tostring(name or ""), "_", " ")
	return s
end

-- Engine text as one spoken line.
function UAWO_Clean(t)
	if t == nil then return nil end
	t = tostring(t)
	t = string.gsub(t, "[\r\n]+", ". ")
	t = UAWB_Trim(t)
	if t == "" or string.sub(t, 1, 1) == "[" then return nil end
	return t
end

function UAWO_Credits()
	local player = UAWB_Player()
	local ok, credits = pcall(function() return player.Get_Raw_Materials() end)
	if ok and type(credits) == "number" then return credits end
	return nil
end

-- The game's own "Requires ..." text for a type (Expanded_Tooltip_Scene.lua).
function UAWO_Requires(object_type)
	local ok, t = pcall(function() return object_type.Get_Production_Requirements_Text(UAWB_Player()) end)
	if ok then return UAWO_Clean(t) end
	return nil
end

function UAWO_TypeDescription(object_type, obj)
	local ok, t = pcall(function() return object_type.Get_Tooltip_Description_Text(obj) end)
	if ok then return UAWO_Clean(t) end
	return nil
end

-- Why a production entry cannot be made now (Tactical_Queue_Buy.lua / Tooltip_Scene.lua cases).
function UAWO_ProduceReason(e)
	local entry = e.entry or {}
	if e.building and UAWO_Unpowered and UAWO_Unpowered(e.building) then return "no power" end
	if type(entry[8]) == "number" and entry[8] > 0 then return "recharging" end
	local life_cap, life_count, cap, count = entry[9], entry[10], entry[11], entry[12]
	if type(life_cap) == "number" and life_cap > 0 and type(life_count) == "number" and life_count >= life_cap then
		return "limit reached, " .. life_count .. " of " .. life_cap .. " for this battle"
	end
	if type(cap) == "number" and cap > 0 and type(count) == "number" and count >= cap then
		return "limit reached, " .. count .. " of " .. cap
	end
	local req = UAWO_Requires(e.type)
	if req then return req end
	local player = UAWB_Player()
	local ok, info = pcall(function() return player.Get_Tactical_Popcap_Information() end)
	if ok and type(info) == "table" and type(info.Used) == "number" and type(info.Total) == "number" and info.Used >= info.Total then
		return "population full, " .. info.Used .. " of " .. info.Total
	end
	return "not available now"
end

-- What a production building can make, as its buy menu lists it (Tactical_Queue_Buy.lua).
function UAWO_Production(obj, player)
	local items = {}
	local ok, menu = pcall(function() return obj.Get_Tactical_Enabler_Build_Menu(player) end)
	if not ok or type(menu) ~= "table" then return items end
	local entries = {}
	for _, entry in pairs(menu) do
		if type(entry) == "table" and entry[1] then table.insert(entries, entry) end
	end
	table.sort(entries, function(a, b) return (a[2] or 0) < (b[2] or 0) end)
	for _, entry in ipairs(entries) do
		local unit_type = entry[1]
		local oki, icon = pcall(function() return unit_type.Get_Icon_Name() end)
		if not (oki and icon == "") then
			table.insert(items, {kind = "produce", type = unit_type, name = UAWB_Name(unit_type), entry = entry,
				can = entry[3] ~= false, enough = entry[4] ~= false, cost = entry[5], building = obj})
		end
	end
	return items
end

-- ------------------------------------------------------------------ units coming out
-- Units ordered from a menu: "Disciple ready" when one more of that type exists than when it was
-- ordered (one announcement per order, in order).
UAWO.produce_watch = {}

-- How many of your units have this name, as the scanner lists them. (By name: what comes out of
-- production can be another type than the one ordered, e.g. Masari MASARI_DISCIPLE_FIRE.)
function UAWO_CountMine(name)
	if not (UAWS2_Build and UAWS2_CATEGORIES) then return nil end
	local ok, list = pcall(UAWS2_Build, UAWS2_CATEGORIES[1])
	if not ok or type(list) ~= "table" then return nil end
	local n = 0
	for _, e in ipairs(list) do if e.name == name then n = n + 1 end end
	return n
end

function UAWO_WatchProduction(e)
	local tn = e.name
	local w = nil
	for _, x in ipairs(UAWO.produce_watch) do if x.type_name == tn then w = x end end
	if not w then
		local base = UAWO_CountMine(tn)
		if base == nil then return end
		w = {type_name = tn, name = e.name, base = base, pending = 0, idle = 0}
		table.insert(UAWO.produce_watch, w)
	end
	w.pending = w.pending + 1
	w.idle = 0
end

function UAWO_WatchProductionUpdate()
	if table.getn(UAWO.produce_watch) == 0 or UAW.frame % 15 ~= 0 then return end
	for i = table.getn(UAWO.produce_watch), 1, -1 do
		local w = UAWO.produce_watch[i]
		local n = UAWO_CountMine(w.type_name)
		if n and n > w.base then
			local out = n - w.base
			if out > w.pending then out = w.pending end
			w.pending = w.pending - out
			w.base = n
			w.idle = 0
			-- Queued after whatever is being said, not cutting it off.
			UAW_SayQ(w.name .. " ready")
		elseif n and n < w.base then
			w.base = n  -- some died meanwhile
		else
			w.idle = w.idle + 1
		end
		-- Give up after about 3 minutes with nothing coming out (cancelled, building lost).
		if w.pending <= 0 or w.idle > 360 then table.remove(UAWO.produce_watch, i) end
	end
end

-- ------------------------------------------------------------------ building upgrades
-- A building's upgrade menu (Tactical_Upgrades_Menu.lua): the upgrades it can still take, in its order.
function UAWO_Upgrades(obj, player)
	local items = {}
	local ok, list = pcall(function() return obj.Get_Updated_Buildable_Hardpoints_List() end)
	if not ok or type(list) ~= "table" then return items end
	local types = {}
	for _, t in ipairs(list) do table.insert(types, t) end
	if table.getn(types) == 0 then for _, t in pairs(list) do table.insert(types, t) end end
	for _, t in ipairs(types) do
		local okl, story = pcall(function() return player.Is_Object_Type_Locked(t, STORY) end)
		local oki, icon = pcall(function() return t.Get_Icon_Name() end)
		if not (okl and story == true) and not (oki and icon == "") then
			table.insert(items, {kind = "upgrade", type = t, name = UAWB_Name(t), building = obj})
		end
	end
	if table.getn(items) > 0 and UAWO_Upgrading(obj) then
		table.insert(items, {kind = "upgrade_cancel", name = "Cancel upgrade", building = obj})
	end
	return items
end

-- What the building is upgrading to right now (type, percent), if anything.
function UAWO_Upgrading(obj)
	local ok, ct = pcall(function() return obj.Get_Building_Object_Type(true) end)
	if not ok or ct == nil then return nil end
	local okb, uc = pcall(function() return ct.Has_Behavior(39) end)
	if not (okb and uc) then return nil end
	local okf, final = pcall(function() return ct.Get_Tactical_Buildable_Constructed_Type() end)
	local okp, p = pcall(function() return obj.Get_Tactical_Build_Percent_Done(true) end)
	return (okf and final) or ct, (okp and type(p) == "number") and p or nil
end

function UAWO_Unpowered(obj)
	local okb, has = pcall(function() return obj.Has_Behavior(161) end)
	if not (okb and has) then return false end
	local ok, v = pcall(function() return obj.Get_Attribute_Integer_Value("Is_Powered") end)
	return ok and v == 0
end

-- Why an upgrade cannot be bought now, or nil.
function UAWO_UpgradeReason(e)
	local player = UAWB_Player()
	local okl, locked = pcall(function() return player.Is_Object_Type_Locked(e.type) end)
	if okl and locked then return UAWO_Requires(e.type) or "not available now" end
	local cur = UAWO_Upgrading(e.building)
	if cur then
		if cur == e.type then return "being built" end
		return "another upgrade is being built"
	end
	-- Tiered upgrades come in order (Ok_To_Upgrade).
	local okn, nexts = pcall(function() return e.building.Get_Tactical_Hardpoint_Upgrades(false, false, false, nil, true) end)
	if okn and type(nexts) == "table" then
		local found = false
		for _, t in pairs(nexts) do if t == e.type then found = true break end end
		if not found then return "not yet, it needs the upgrade before it" end
	end
	local okc, cost = pcall(function() return e.type.Get_Tactical_Build_Cost() end)
	local credits = UAWO_Credits()
	if okc and type(cost) == "number" and credits and credits < cost then
		return "need " .. UAWB_Need(cost, credits) .. " more credits"
	end
	return nil
end

function UAWO_DescribeUpgrade(e)
	local s = e.name .. ", upgrade"
	local okc, cost = pcall(function() return e.type.Get_Tactical_Build_Cost() end)
	if okc and type(cost) == "number" then s = s .. ", " .. UAW_Floor(cost + 0.5) .. " credits" end
	local cur, p = UAWO_Upgrading(e.building)
	if cur and cur == e.type then
		s = s .. ", being built" .. (p and (", " .. UAW_Floor(p * 100 + 0.5) .. " percent") or "")
	else
		local why = UAWO_UpgradeReason(e)
		if why then s = s .. ", unavailable: " .. why end
	end
	if UAWO_Unpowered(e.building) then s = s .. ", no power" end
	return s
end

-- Buys an upgrade, as a click on its button does (On_Upgrade_Button_Click): the next tier's socket
-- builds it, through the game's Network_Build_Hard_Point.
function UAWO_BuyUpgrade(e)
	local player = UAWB_Player()
	local why = UAWO_UpgradeReason(e)
	if why then UAW_Say("Can't upgrade to " .. e.name .. ": " .. why) return end
	local okb, actual = pcall(function() return e.building.Get_Hardpoint_Builder(true) end)
	if okb and actual ~= nil then
		local okt, ct = pcall(function() return actual.Get_Building_Object_Type() end)
		if okt and ct ~= nil then UAW_Say("An upgrade is already being built") return end
	end
	local builder, t = e.building, e.type
	local okn, info = pcall(function() return e.building.Get_Next_Hard_Point_Tier_Upgrade(e.type) end)
	if okn and type(info) == "table" and info[1] ~= nil and info[2] ~= nil then t, builder = info[1], info[2] end
	local okc, can = pcall(function() return builder.Can_Build(t, true, true) end)
	if not (okc and can) then UAW_Say("Can't upgrade to " .. e.name .. " now") return end
	local ok, err = pcall(Send_GUI_Network_Event, "Network_Build_Hard_Point", {builder, t, player})
	if not ok then UAW_Log("upgrade: " .. tostring(err)) UAW_Say("Cannot upgrade") return end
	UAWO.upgrade_watch = {building = e.building, name = e.name, seen = false, waits = 0}
	UAWO_Close("Upgrading to " .. e.name)
end

function UAWO_CancelUpgrade(e)
	local okb, actual = pcall(function() return e.building.Get_Hardpoint_Builder(true) end)
	if not (okb and actual ~= nil) or not UAWO_Upgrading(e.building) then UAW_Say("No upgrade is being built") return end
	local okc, can = pcall(function() return actual.Can_Cancel_Build() end)
	if okc and can == false then UAW_Say("This upgrade can't be cancelled now") return end
	local ok, err = pcall(Send_GUI_Network_Event, "Network_Cancel_Build_Hard_Point", {actual, UAWB_Player()})
	if not ok then UAW_Log("cancel upgrade: " .. tostring(err)) UAW_Say("Cannot cancel") return end
	UAWO.upgrade_watch = nil
	UAWO_Close("Upgrade cancelled")
end

-- Says when an upgrade the mod ordered is finished.
function UAWO_WatchUpgrade()
	local w = UAWO.upgrade_watch
	if not w or UAW.frame % 15 ~= 0 then return end
	if TestValid and not TestValid(w.building) then UAWO.upgrade_watch = nil return end
	if UAWO_Upgrading(w.building) then
		w.seen = true
	elseif w.seen then
		UAWO.upgrade_watch = nil
		UAW_Say(w.name .. " upgrade finished")
	else
		w.waits = w.waits + 1
		if w.waits > 40 then UAWO.upgrade_watch = nil end
	end
end

-- ------------------------------------------------------------------ selling a building
-- The buy menu's Sell button (Tactical_Queue_Buy.lua Update_Sell_Button / On_Sell_Button_Click): only
-- for buildings with the tactical sell behavior (40), for Get_Tactical_Sell_Credits; sold with the
-- game's Network_Sell_Object. Enter asks first: a second Enter within 5 seconds sells it.
function UAWO_SellEntry(o)
	local okb, can = pcall(function() return o.Has_Behavior(40) end)
	if not (okb and can) then return nil end
	local okc, credits = pcall(function() return o.Get_Original_Object_Type().Get_Tactical_Sell_Credits(o) end)
	if not (okc and type(credits) == "number" and credits > 0) then return nil end
	return {kind = "sell", name = UAWO_Text("TEXT_UI_TACTICAL_SELL_BUTTON") or "Sell", building = o, credits = credits}
end

function UAWO_Sell(e)
	if TestValid and not TestValid(e.building) then UAWO_Close("It is gone") return end
	if not (e.confirm_until and UAW.frame <= e.confirm_until) then
		e.confirm_until = UAW.frame + 150
		UAW_Say("Sell " .. UAWB_Name(e.building) .. " for " .. UAW_Floor(e.credits + 0.5) .. " credits? Enter again to sell")
		return
	end
	e.confirm_until = nil
	local ok, err = pcall(Send_GUI_Network_Event, "Network_Sell_Object", {e.building, UAWB_Player()})
	if not ok then UAW_Log("sell: " .. tostring(err)) UAW_Say("Cannot sell") return end
	UAWO_Close("Selling " .. UAWB_Name(e.building))
end

-- ------------------------------------------------------------------ Novus patches
-- The Novus patch menu (Novus_Patch_Menu_Manager / Novus_Patch_Queue_Manager / Patch_Control.lua):
-- faction-wide patches bought from the player script's cached menu, kept in a queue whose size is the
-- number of powered patch buildings; a new one pushes the oldest out when the queue is full; after a
-- purchase there is a cooldown. Bought with the game's own Build_Patch_Now event.
function UAWO_PatchData(key)
	local player = UAWB_Player()
	local ok, v = pcall(function() return player.Get_Script().Get_Async_Data(key) end)
	if ok then return v end
	return nil
end

function UAWO_IsNovus()
	local player = UAWB_Player()
	local ok, f = pcall(function() return player.Get_Faction_Name() end)
	return ok and f and string.upper(tostring(f)) == "NOVUS"
end

function UAWO_PatchEntry()
	if not UAWO_IsNovus() then return nil end
	if UAWO_PatchData("CachedPatchMenu") == nil then return nil end
	return {kind = "patches", name = UAWO_Text("TEXT_UI_TACTICAL_NOVUS_PATCH_MENU") or "Patches"}
end

-- The active patches: {type, object, time left}.
function UAWO_ActivePatches()
	local out = {}
	local list = UAWO_PatchData("CachedActivePatchesData")
	if type(list) ~= "table" then return out end
	for _, d in ipairs(list) do
		if type(d) == "table" and d[1] ~= nil and (d[2] == nil or TestValid == nil or TestValid(d[2])) then
			table.insert(out, {type = d[1], time_left = d[3]})
		end
	end
	return out
end

function UAWO_PatchCooldown()
	local c = UAWO_PatchData("CooldownPercentLeft")
	if type(c) == "number" and c > 0 then return c end
	return nil
end

function UAWO_DescribePatches(e)
	local menu = UAWO_PatchData("CachedPatchMenu")
	local n = 0
	if type(menu) == "table" then for _, d in pairs(menu) do if type(d) == "table" and d[1] ~= nil then n = n + 1 end end end
	local slots = UAWO_PatchData("AvaialableQueueSlots")
	local active = UAWO_ActivePatches()
	local s = e.name
	if n == 0 then return s .. ", none available, they need a powered patch building" end
	s = s .. ", " .. n .. " available"
	if type(slots) == "number" then s = s .. ", " .. table.getn(active) .. " of " .. slots .. " slots in use" end
	local cd = UAWO_PatchCooldown()
	if cd then s = s .. ", recharging, " .. UAW_Floor(cd * 100 + 0.5) .. " percent" end
	return s
end

function UAWO_OpenPatches(e)
	local menu = UAWO_PatchData("CachedPatchMenu")
	local items = {}
	if type(menu) == "table" then
		for _, d in pairs(menu) do
			if type(d) == "table" and d[1] ~= nil then
				table.insert(items, {kind = "patch", type = d[1], name = UAWB_Name(d[1]), can = d[2] ~= false,
					cost = type(d[4]) == "number" and d[4] or nil, duration = type(d[5]) == "number" and d[5] or nil})
			end
		end
	end
	if table.getn(items) == 0 then UAW_Say(UAWO_DescribePatches(e)) return end
	UAWO_Push(UAWO_DescribePatches(e), items)
end

-- Why a patch cannot be bought now (Can_Build_Patch_Of_Type's checks), or nil.
function UAWO_PatchReason(e)
	local cd = UAWO_PatchCooldown()
	if cd then return "patches are recharging, " .. UAW_Floor(cd * 100 + 0.5) .. " percent" end
	for _, a in ipairs(UAWO_ActivePatches()) do
		if a.type == e.type then return "already active" end
	end
	local slots = UAWO_PatchData("AvaialableQueueSlots")
	if type(slots) == "number" and slots <= 0 then return "no powered patch building" end
	if not e.can then return UAWO_Requires(e.type) or "not available now" end
	local credits = UAWO_Credits()
	if credits and e.cost and credits < e.cost then return "need " .. UAWB_Need(e.cost, credits) .. " more credits" end
	return nil
end

function UAWO_DescribePatch(e)
	local s = e.name
	if e.cost and e.cost > 0 then s = s .. ", " .. UAW_Floor(e.cost + 0.5) .. " credits" end
	if e.duration and e.duration > 0 then s = s .. ", lasts " .. UAWO_Seconds(e.duration) end
	for _, a in ipairs(UAWO_ActivePatches()) do
		if a.type == e.type then
			s = s .. ", active"
			if type(a.time_left) == "number" and a.time_left > 0 then s = s .. ", " .. UAWO_Seconds(a.time_left) .. " left" end
			return s
		end
	end
	local why = UAWO_PatchReason(e)
	if why then return s .. ", unavailable: " .. why end
	-- A full queue: the oldest patch makes room.
	local active = UAWO_ActivePatches()
	local slots = UAWO_PatchData("AvaialableQueueSlots")
	if type(slots) == "number" and slots > 0 and table.getn(active) >= slots then
		s = s .. ", replaces " .. UAWB_Name(active[table.getn(active)].type)
	end
	return s
end

function UAWO_BuyPatch(e)
	local why = UAWO_PatchReason(e)
	if why then UAW_Say("Can't use " .. e.name .. ": " .. why) return end
	local ok, err = pcall(Send_GUI_Network_Event, "Build_Patch_Now", {UAWB_Player(), e.type})
	if not ok then UAW_Log("patch: " .. tostring(err)) UAW_Say("Cannot use " .. e.name) return end
	UAWO_Close("Patching " .. e.name)
end

-- ------------------------------------------------------------------ Masari matter modes
-- The Masari command bar's elemental mode button (Masari_Tactical_Command_Bar.lua). In the game's
-- data Fire is the light side (its abilities are the light ones) and Ice the dark side (Dark Vortex,
-- Dark Miasma).
UAWO_MODE_NAMES = {Fire = "light matter", Ice = "dark matter"}

function UAWO_Elemental()
	if EM_Button == nil or (TestValid and not TestValid(EM_Button)) then return nil end
	local okh, hidden = pcall(function() return EM_Button.Get_Hidden() end)
	if okh and hidden then return nil end
	if type(ElementalMode) ~= "nil" then
		local oke, eh = pcall(function() return ElementalMode.Get_Hidden() end)
		if oke and eh then return nil end
	end
	local name = UAWO_Text("TEXT_UI_TACTICAL_MASARI_ELEMENTAL_MODE_BUTTON") or "Matter mode"
	return {kind = "elemental", name = name}
end

function UAWO_ElementalState()
	local player = LocalPlayer or UAWB_Player()
	local okm, mode = pcall(function() return player.Get_Elemental_Mode() end)
	mode = okm and mode and tostring(mode) or ""
	local okt, trans = pcall(function() return player.Get_Elemental_Mode_Transition_Percent() end)
	local okc, cool = pcall(function() return player.Get_Elemental_Mode_Cooldown_Percent() end)
	local okd, target = pcall(function() return EM_Button.Get_User_Data() end)
	local oke, enabled = pcall(function() return EM_Button.Is_Button_Enabled() end)
	return {mode = mode, transition = okt and trans or 1, cooldown = okc and cool or 1,
		target = okd and target and tostring(target) or "", enabled = not oke or enabled ~= false}
end

function UAWO_DescribeElemental(e)
	local st = UAWO_ElementalState()
	local s = e.name .. ", " .. (UAWO_MODE_NAMES[st.mode] or "no mode")
	if type(st.transition) == "number" and st.transition < 1 then
		s = s .. ", switching, " .. UAW_Floor(st.transition * 100 + 0.5) .. " percent"
	elseif type(st.cooldown) == "number" and st.cooldown < 1 then
		s = s .. ", recharging, " .. UAW_Floor(st.cooldown * 100 + 0.5) .. " percent"
	elseif UAWO_MODE_NAMES[st.target] then
		s = s .. ", Enter switches to " .. UAWO_MODE_NAMES[st.target]
	end
	return s
end

function UAWO_SwitchElemental()
	local st = UAWO_ElementalState()
	if type(st.transition) == "number" and st.transition < 1 then UAW_Say("Already switching") return end
	if type(st.cooldown) == "number" and st.cooldown < 1 then
		UAW_Say("Can't switch yet, recharging, " .. UAW_Floor(st.cooldown * 100 + 0.5) .. " percent")
		return
	end
	if not st.enabled or not UAWO_MODE_NAMES[st.target] then UAW_Say("Can't switch now") return end
	local ok, err = pcall(Send_GUI_Network_Event, "Networked_Mode_Switch", {LocalPlayer or UAWB_Player(), st.target})
	if not ok then UAW_Log("mode switch: " .. tostring(err)) UAW_Say("Cannot switch") return end
	UAWO_Close("Switching to " .. UAWO_MODE_NAMES[st.target])
end

-- ------------------------------------------------------------------ abilities
-- The ability actions of SpecialAbilities.lua (numbers, should a constant be missing in this scene).
UAWO_ACT = {TOGGLE = 1, TERRAIN = 2, OBJECT = 3, INSTANT = 4, BUILD = 5, FORWARD_TOGGLE = 6}

function UAWO_Action(ability)
	local a = type(ability) == "table" and ability.action or nil
	if a == (SPECIALABILITYACTION_TOGGLE or 1) then return "toggle" end
	if a == (SPECIALABILITYACTION_TARGET_TERRAIN or 2) then return "terrain" end
	if a == (SPECIALABILITYACTION_TARGET_OBJECT or 3) then return "object" end
	if a == (SPECIALABILITYACTION_INSTANT or 4) then return "instant" end
	if a == (SPECIALABILITYACTION_ENABLE_BUILD_MODE or 5) then return "build" end
	if a == (SPECIALABILITYACTION_TARGET_TERRAIN_FORWARD_TOGGLE or 6) then return "forward_toggle" end
	return "instant"
end

-- What an ability needs a target for: "object", "terrain" or nil. A forward toggle (Orlok's siege mode)
-- needs ground to go on, but not to be switched off.
function UAWO_Targeted(ability, active)
	local act = UAWO_Action(ability)
	if act == "object" then return "object" end
	if act == "terrain" then return "terrain" end
	if act == "forward_toggle" and not active then return "terrain" end
	return nil
end

-- The selected objects of one type, as the command bar groups them (SelectedObjectsByType).
function UAWO_TypeObjects(obj)
	local okt, type_name = pcall(function() return obj.Get_Type().Get_Name() end)
	if okt and type(Retrieve_Object_List) == "function" and type(SelectedObjectsByType) == "table" and SelectedObjectsByType[type_name] then
		local ok, list = pcall(Retrieve_Object_List, SelectedObjectsByType[type_name])
		if ok and type(list) == "table" then
			local out = {}
			for _, o in ipairs(list) do if TestValid == nil or TestValid(o) then table.insert(out, o) end end
			if table.getn(out) > 0 then return out, tostring(type_name) end
		end
	end
	return {obj}, okt and tostring(type_name) or nil
end

local function all_have(objects, behavior)
	for _, o in ipairs(objects) do
		local ok, has = pcall(function() return o.Has_Behavior(behavior) end)
		if not (ok and has) then return false end
	end
	return true
end

local function count_with(objects, behavior)
	local n = 0
	for _, o in ipairs(objects) do
		local ok, has = pcall(function() return o.Has_Behavior(behavior) end)
		if ok and has then n = n + 1 end
	end
	return n
end

-- All of the objects have the ability on (the command bar's Get_Units_Special_Ability_Active).
function UAWO_AbilityActive(objects, name)
	if type(Get_Units_Special_Ability_Active) == "function" then
		local ok, r = pcall(Get_Units_Special_Ability_Active, objects, name)
		if ok then return r == true end
	end
	for _, o in ipairs(objects) do
		local ok, r = pcall(function() return o.Is_Ability_Active(name) end)
		if not (ok and r) then return false end
	end
	return table.getn(objects) > 0
end

-- The hard point that gives a walker an ability, when the walker itself does not have it.
function UAWO_AbilitySource(obj, name)
	local ok, has = pcall(function() return obj.Has_Ability(name) end)
	if ok and has then return nil end
	local okh, hps = pcall(function() return obj.Get_All_Hard_Points() end)
	if okh and type(hps) == "table" then
		for _, hp in pairs(hps) do
			local okp, hph = pcall(function() return hp.Has_Ability(name) end)
			if okp and hph then return hp end
		end
	end
	return nil
end

-- An object's special abilities, exactly as the command bar shows them (Tactical_Command_Bar_Common:
-- Get_Unit_Special_Abilities, Add_Ability_Group_To_Display, Update_SA_Button_Text): the same hiding and
-- disabling rules, the name its button's tooltip shows (the alternative one while it is on), how many
-- of the selected units are ready and how long until the next one is.
function UAWO_Abilities(obj)
	local items = {}
	if type(Get_Unit_Special_Abilities) ~= "function" then return items end
	local objects, type_name = UAWO_TypeObjects(obj)
	local ok, list = pcall(Get_Unit_Special_Abilities, objects)
	if not ok or type(list) ~= "table" then return items end
	local player = LocalPlayer or UAWB_Player()
	for _, entry in ipairs(list) do
		local ability, enabled = entry[1], entry[2]
		local name = type(ability) == "table" and ability.unit_ability_name or nil
		if name then
			local active = UAWO_AbilityActive(objects, name)
			local hidden = false
			if ability.hide_when_active and active then hidden = true end
			if ability.hide_with_behavior and all_have(objects, ability.hide_with_behavior) then hidden = true end
			if not hidden and ability.hide_without_behavior and not all_have(objects, ability.hide_without_behavior) then hidden = true end
			if not hidden then
				local act = UAWO_Action(ability)
				local is_toggle = act == "toggle" or act == "forward_toggle"
				local text = nil
				if active and ability.alt_text_id then text = UAWO_Text(ability.alt_text_id) end
				text = text or UAWO_Text(ability.text_id) or UAWO_Pretty(name)
				local e = {kind = "ability", name = text, ability = name, type_name = type_name, unit = obj, units = objects,
					action = act, toggle = is_toggle, active = active, has_alt = UAWO_Text(ability.alt_text_id) ~= nil,
					targeted = UAWO_Targeted(ability, active), ready = enabled ~= false, total = table.getn(objects),
					description = UAWO_Text(active and ability.alt_tooltip_description_text_id or ability.tooltip_description_text_id)
						or UAWO_Text(ability.tooltip_description_text_id)}
				-- How many are ready right now, and the recharge clock (engine call the ability buttons use).
				if Get_Number_Units_Ready_For_Special_Ability ~= nil then
					local okr, num_ready, count, percent, time_left = pcall(Get_Number_Units_Ready_For_Special_Ability, objects, name, is_toggle)
					if okr and type(count) == "number" then
						e.num_ready, e.count = num_ready, count
						if type(time_left) == "number" and time_left > 0 then e.time_left = time_left end
						if time_left == nil then e.ready = count > 0 end
					end
				end
				-- Abilities that need something to work with (the Masari Sentry's unload: something inside).
				if ability.disable_without_behavior and count_with(objects, ability.disable_without_behavior) == 0 then
					e.ready = false
					e.empty = true
				end
				-- A walker's ability that one of its hard points gives it.
				local src = UAWO_AbilitySource(obj, name)
				if src then e.source = UAWB_Name(src) end
				-- For its tooltip (F1): who holds it (recharge time and cost), what it spawns.
				e.owner = src or obj
				e.spawns = ability.types_to_spawn
				if type(Get_Ability_Key_Mapping_Text) == "function" then
					local okk, key = pcall(Get_Ability_Key_Mapping_Text, player, name)
					if okk and key ~= nil and key ~= false then
						key = UAWO_Clean(tostring(key))
						if key then e.key = key end
					end
				end
				table.insert(items, e)
			end
		end
	end
	return items
end

function UAWO_Seconds(t)
	t = UAW_Floor(t + 0.5)
	if t >= 60 then
		local m, s = UAW_Floor(t / 60), t % 60
		if s == 0 then return m .. (m == 1 and " minute" or " minutes") end
		return m .. " minutes " .. s .. " seconds"
	end
	return t .. (t == 1 and " second" or " seconds")
end

-- "ready", "2 of 3 ready", "recharging, 12 seconds", "on" / "off", "nothing to unload".
function UAWO_AbilityState(e)
	local parts = {}
	if e.toggle and not e.has_alt then table.insert(parts, e.active and "on" or "off") end
	if e.empty then
		table.insert(parts, "nothing inside")
	elseif e.time_left and (e.num_ready or 0) == 0 then
		table.insert(parts, "recharging, " .. UAWO_Seconds(e.time_left))
	elseif e.count and e.total and e.total > 1 and e.num_ready and e.num_ready ~= e.count then
		table.insert(parts, e.num_ready .. " of " .. e.count .. " ready")
		if e.time_left then table.insert(parts, "next in " .. UAWO_Seconds(e.time_left)) end
	elseif not e.ready then
		table.insert(parts, "not ready")
	elseif not e.toggle then
		table.insert(parts, "ready")
	end
	return table.concat(parts, ", ")
end

-- Your objects in the current selection.
function UAWO_MySelection()
	local out = {}
	local player = UAWB_Player()
	for _, o in ipairs(type(SelectedObjects) == "table" and SelectedObjects or {}) do
		local ok, owner = pcall(function() return o.Get_Owner() end)
		if (TestValid == nil or TestValid(o)) and ok and owner == player then table.insert(out, o) end
	end
	return out
end

-- A building: one of your Stationary objects, by the same search the scanner uses.
function UAWO_IsBuilding(o)
	if not UAWO.buildings or UAWO.buildings_frame ~= UAW.frame then
		UAWO.buildings, UAWO.buildings_frame = {}, UAW.frame
		local ok, list = pcall(Find_All_Objects_Of_Type, "Stationary", UAWB_Player())
		if ok and type(list) == "table" then UAWO.buildings = list end
	end
	for _, b in ipairs(UAWO.buildings) do if b == o then return true end end
	return false
end

-- One object of each kind in a list, in order.
function UAWO_Kinds(objs)
	local seen, out = {}, {}
	for _, o in ipairs(objs) do
		local ok, tn = pcall(function() return o.Get_Type().Get_Name() end)
		local key = ok and tostring(tn) or tostring(o)
		if not seen[key] then seen[key] = true table.insert(out, o) end
	end
	return out
end

function UAWO_Describe(i)
	local ok, s = pcall(UAWO_DescribeFull, i)
	if ok then return s end
	UAW_LogOnce("describe: " .. tostring(s))
	local e = UAWO.items[i]
	return tostring(e and e.name or "") .. ", " .. i .. " of " .. table.getn(UAWO.items)
end

function UAWO_DescribeFull(i)
	local e = UAWO.items[i]
	if not e then return "" end
	if UAWW_Describe and UAWW_KINDS[e.kind] then
		return UAWW_Describe(e) .. ", " .. i .. " of " .. table.getn(UAWO.items)
	end
	local s = e.name
	if e.note then s = s .. ", " .. e.note end
	if e.kind == "produce" then
		if e.cost then
			s = s .. ", " .. UAW_Floor(e.cost + 0.5) .. " credits"
			local credits = UAWO_Credits()
			if credits and credits < e.cost then s = s .. ", need " .. UAWB_Need(e.cost, credits) .. " more" end
		end
		if not e.can then s = s .. ", unavailable: " .. UAWO_ProduceReason(e) end
	elseif e.kind == "ability" then
		if e.source then s = s .. ", from " .. e.source end
		local st = UAWO_AbilityState(e)
		if st ~= "" then s = s .. ", " .. st end
		if e.targeted and not UAWO.target then s = s .. ", needs a target" end
		if e.action == "build" then s = s .. ", opens the build menu" end
		if e.key then s = s .. ", key " .. e.key end
	elseif e.kind == "upgrade" then
		s = UAWO_DescribeUpgrade(e)
	elseif e.kind == "upgrade_cancel" then
		local cur, p = UAWO_Upgrading(e.building)
		if cur then
			s = s .. ", " .. UAWB_Name(cur) .. (p and (", " .. UAW_Floor(p * 100 + 0.5) .. " percent") or "")
		else
			s = s .. ", nothing is being upgraded"
		end
	elseif e.kind == "elemental" then
		s = UAWO_DescribeElemental(e)
	elseif e.kind == "patches" then
		s = UAWO_DescribePatches(e)
	elseif e.kind == "patch" then
		s = UAWO_DescribePatch(e)
	elseif e.kind == "sell" then
		s = s .. ", gives back " .. UAW_Floor(e.credits + 0.5) .. " credits"
	elseif e.kind == "order" and e.part then
		if TestValid and not TestValid(e.part) then
			s = s .. ", destroyed"
		else
			local h = UAWW_Health and UAWW_Health(e.part)
			if h then s = s .. ", health " .. UAW_Floor(h * 100 + 0.5) .. " percent" end
		end
	end
	return s .. ", " .. i .. " of " .. table.getn(UAWO.items)
end

function UAWO_Close(message)
	UAWO.open = false
	UAWO.items = {}
	UAWO.stack = {}
	UAWO.target = nil
	if UAWB_SetKeys then UAWB_SetKeys() end
	if message then UAW_Say(message) end
end

function UAWO_Show(title, items)
	if UAWB.open then UAWB_Close() end
	if UAWR and UAWR.open then UAWR_Close() end
	UAWO.items, UAWO.index, UAWO.open = items, 1, true
	UAWO.stack = {}
	UAWO.object = SelectedObjects and SelectedObjects[1]
	UAWO.away = 0
	if UAWB_SetKeys then UAWB_SetKeys() end
	UAW_Say(title .. ". " .. UAWO_Describe(1))
end

-- A menu one level down (a walker part's options); Escape comes back.
function UAWO_Push(title, items)
	table.insert(UAWO.stack, {items = UAWO.items, index = UAWO.index})
	UAWO.items, UAWO.index = items, 1
	UAW_Say(title .. ". " .. UAWO_Describe(1))
end

-- Back up one level, saying the message (if any) and where you are.
function UAWO_Pop(message)
	local top = table.remove(UAWO.stack)
	if not top then UAWO_Close(message) return end
	UAWO.items, UAWO.index = top.items, top.index
	if UAWO.index > table.getn(UAWO.items) then UAWO.index = 1 end
	UAW_Say((message and (message .. ". ") or "") .. UAWO_Describe(UAWO.index))
end

-- The actions of what you have selected.
-- Enter must always answer: if building the full menu fails, it is logged and a plain menu is built
-- piece by piece (each piece on its own, so one failing part does not take the rest with it).
function UAWO_OpenSelection()
	local ok, err = pcall(UAWO_OpenSelectionFull)
	if ok then return end
	UAW_Log("smart menu: " .. tostring(err))
	local mine = UAWO_MySelection()
	local items = {}
	local function add(fn)
		local okp, list = pcall(fn)
		if okp and type(list) == "table" then for _, it in ipairs(list) do table.insert(items, it) end end
	end
	local first = mine[1]
	if first then
		add(function() return UAWW_Parts and not UAWO_IsBuilding(first) and UAWW_Parts(first) or {} end)
		add(function() return UAWO_Production(first, UAWB_Player()) end)
		add(function()
			if UAWO_IsBuilding(first) then return {} end
			return {{kind = "order", order = "stop", name = "Stop", units = mine}}
		end)
		add(function() return UAWO_Abilities(first) end)
	end
	if table.getn(items) == 0 then UAW_Say(UAWB_SelectionText() .. ". No actions") return end
	UAWO.target = nil
	UAWO_Show(UAWB_SelectionText() .. ", " .. table.getn(items) .. " actions", items)
end

function UAWO_OpenSelectionFull()
	local mine = UAWO_MySelection()
	if table.getn(mine) == 0 then UAW_Say("Nothing selected") return end
	if UAWB_BuildersSelected() then UAWB_Open() return end
	local player = UAWB_Player()
	local items = {}
	local kinds = UAWO_Kinds(mine)
	local units = {}
	for _, o in ipairs(mine) do if not UAWO_IsBuilding(o) then table.insert(units, o) end end
	-- A walker (a unit with hard point sockets): its state and parts first, then what it makes.
	-- (Buildings' sockets are their upgrade menu, below.)
	local parts = 0
	if UAWW_Parts then
		for _, o in ipairs(mine) do
			local list = UAWO_IsBuilding(o) and {} or UAWW_Parts(o)
			if table.getn(list) > 0 then
				for _, p in ipairs(list) do
					table.insert(items, p)
					if p.kind == "part" or p.kind == "part_lost" then parts = parts + 1 end
				end
				if parts == 0 then parts = 1 end
				UAWO.walker_entries = table.getn(list)
				for _, p in ipairs(UAWO_Production(o, player)) do table.insert(items, p) end
				break
			end
		end
	end
	-- A production building: what it makes (the first one selected, as its buy menu shows), then the
	-- upgrades it can take (its upgrade menu).
	for _, o in ipairs(kinds) do
		if parts == 0 and UAWO_IsBuilding(o) then
			for _, p in ipairs(UAWO_Production(o, player)) do table.insert(items, p) end
			for _, p in ipairs(UAWO_Upgrades(o, player)) do table.insert(items, p) end
			local sell = UAWO_SellEntry(o)
			if sell then table.insert(items, sell) end
			break
		end
	end
	if table.getn(units) > 0 then
		table.insert(items, {kind = "order", order = "stop", name = "Stop", units = units})
	end
	for _, o in ipairs(kinds) do
		for _, a in ipairs(UAWO_Abilities(o)) do
			if table.getn(kinds) > 1 then a.name = a.name .. ", " .. UAWB_Name(o) end
			table.insert(items, a)
		end
	end
	-- Masari: the faction's light / dark matter switch (the command bar's elemental mode button).
	local em = UAWO_Elemental()
	if em then table.insert(items, em) end
	-- Novus: the patch menu (faction-wide patches).
	local pe = UAWO_PatchEntry()
	if pe then table.insert(items, pe) end
	if table.getn(items) == 0 then UAW_Say(UAWB_SelectionText() .. ". No actions") return end
	UAWO.target = nil
	if parts > 0 then
		UAWO_Show(UAWB_SelectionText() .. ", " .. parts .. " parts, " .. (table.getn(items) - UAWO.walker_entries) .. " actions", items)
	else
		UAWO_Show(UAWB_SelectionText() .. ", " .. table.getn(items) .. " actions", items)
	end
end

-- Orders for your selection on something that is not yours.
function UAWO_OpenOrders(e)
	local mine = UAWO_MySelection()
	local units = {}
	for _, o in ipairs(mine) do if not UAWO_IsBuilding(o) then table.insert(units, o) end end
	local player = UAWB_Player()
	local oke, enemy = pcall(function() return e.obj.Is_Enemy(player) end)
	enemy = oke and enemy == true
	local items = {}
	if table.getn(units) > 0 then
		if enemy then
			table.insert(items, {kind = "order", order = "attack", name = "Attack", note = "the default order", units = units})
			table.insert(items, {kind = "order", order = "attack_move", name = "Attack move", units = units})
			-- With the mouse a right click on an enemy is always Attack: Move onto one needs the mod's
			-- own orders (UAWNet.lua).
			if not UAWN_DirectOrders or UAWN_DirectOrders() then
				table.insert(items, {kind = "order", order = "move", name = "Move here", units = units})
			end
			-- An enemy walker: attack one of its parts (legs, arms, cooling nodes, shields, core, the
			-- weapons on it), each with its health.
			if UAWW_TargetParts then
				local okp, parts = pcall(UAWW_TargetParts, e.obj)
				if okp and type(parts) == "table" then
					for _, p in ipairs(parts) do
						table.insert(items, {kind = "order", order = "attack", name = "Attack " .. p.name, units = units,
							part = p.obj, part_name = p.name})
					end
				else
					UAW_LogOnce("enemy parts: " .. tostring(parts))
				end
			end
		else
			table.insert(items, {kind = "order", order = "move", name = "Move here", note = "the default order", units = units})
			table.insert(items, {kind = "order", order = "attack_move", name = "Attack move", units = units})
			table.insert(items, {kind = "order", order = "guard", name = "Guard", units = units})
		end
	end
	-- The selection's abilities that take a target (object targets on the object, ground ones at it).
	local kinds = UAWO_Kinds(mine)
	for _, o in ipairs(kinds) do
		for _, a in ipairs(UAWO_Abilities(o)) do
			if a.targeted then
				if table.getn(kinds) > 1 then a.name = a.name .. ", " .. UAWB_Name(o) end
				table.insert(items, a)
			end
		end
	end
	-- Buildings that attack (turrets): Attack only.
	if table.getn(units) == 0 and enemy then
		table.insert(items, 1, {kind = "order", order = "attack", name = "Attack", note = "the default order", units = mine})
	end
	if table.getn(items) == 0 then UAW_Say(UAWB_SelectionText() .. " has no orders for " .. e.name) return end
	UAWO.target = e
	UAWO_Show(UAWB_SelectionText() .. ", orders on " .. e.name, items)
end

function UAWO_TargetInfo(e)
	local s = e.name
	local okh, health = pcall(function() return e.obj.Get_Health() end)
	if okh and type(health) == "number" then s = s .. ", health " .. UAW_Floor(health * 100 + 0.5) .. " percent" end
	-- A walker: each part that can still be hit, with its health.
	if UAWW_TargetPartsText then
		local okp, parts = pcall(UAWW_TargetPartsText, e.obj)
		if okp and parts then s = s .. ". " .. parts end
	end
	UAW_Say(s .. ". Select your units first to give orders")
end

-- Enter on a scanner result.
function UAWO_Open(e)
	if not e then return end
	local player = UAWB_Player()
	local okm, owner = pcall(function() return e.obj.Get_Owner() end)
	if not (okm and owner == player) then
		if table.getn(UAWO_MySelection()) > 0 then UAWO_OpenOrders(e) else UAWO_TargetInfo(e) end
		return
	end
	local ok, err = pcall(function() Set_Selected_Objects({e.obj}) end)
	if not ok then UAW_Log("select: " .. tostring(err)) UAW_Say("Cannot select " .. e.name) return end
	-- The command bar normally catches up a frame later; bring it up to date now.
	if type(Selection_Changed) == "function" then pcall(Selection_Changed) end
	UAWO.quiet_until = UAW.frame + 20
	UAWO.pending = {at = UAW.frame + 3, entry = e}
end

-- Gives an order through the network, as the ability buttons do.
function UAWO_Send(order, units, target, ability)
	local ok, err = pcall(Send_GUI_Network_Event, "UAW_Network_Order", {order, units, target, ability or "", UAWB_Player()})
	if not ok then UAW_Log("order: " .. tostring(err)) end
	return ok
end

-- Who uses an ability: the unit itself, or (a walker) its hard points that have it.
local function ability_users(u, ability)
	local ok, has = pcall(function() return u.Has_Ability(ability) end)
	if ok and has then return {u} end
	local out = {}
	local okh, hps = pcall(function() return u.Get_All_Hard_Points() end)
	if okh and type(hps) == "table" then
		for _, hp in pairs(hps) do
			local okp, hph = pcall(function() return hp.Has_Ability(ability) end)
			if okp and hph and (TestValid == nil or TestValid(hp)) then table.insert(out, hp) end
		end
	end
	if table.getn(out) == 0 then out = {u} end
	return out
end

-- Runs on every player's machine when an order arrives (registered in UAWO_Register).
function UAW_On_Network_Order(event, source, order, units, target, ability, player)
	for _, u in pairs(units or {}) do
		if TestValid == nil or TestValid(u) then
			local ok, err = pcall(function()
				if order == "attack" then u.Attack_Target(target)
				elseif order == "attack_move" then u.Attack_Move(target)
				elseif order == "move" then u.Move_To(target)
				elseif order == "guard" then u.Guard_Target(target)
				elseif order == "stop" then u.Stop()
				elseif order == "ability" then
					for _, user in ipairs(ability_users(u, ability)) do user.Activate_Ability(ability, true, target) end
				elseif order == "ability_ground" then
					local pos = target.Get_Position()
					for _, user in ipairs(ability_users(u, ability)) do user.Activate_Ability(ability, true, pos) end
				end
			end)
			if not ok then UAW_LogOnce("order " .. tostring(order) .. ": " .. tostring(err)) end
		end
	end
end

function UAWO_Register()
	if UAWO.registered then return end
	UAWO.registered = true
	local ok, err = pcall(function() Scene.Register_Event_Handler("UAW_Network_Order", nil, UAW_On_Network_Order) end)
	if not ok then UAW_Log("register order event: " .. tostring(err)) end
	if UAW_On_Hello then
		ok, err = pcall(function() Scene.Register_Event_Handler("UAW_Hello", nil, UAW_On_Hello) end)
		if not ok then UAW_Log("register hello event: " .. tostring(err)) end
	end
	-- The campaign trainer (UAWCheat.lua) changes units only in its event's handler.
	if UAW_On_Network_Invulnerable then
		ok, err = pcall(function() Scene.Register_Event_Handler(UAWC_EVENT, nil, UAW_On_Network_Invulnerable) end)
		if not ok then UAW_Log("register invulnerable event: " .. tostring(err)) end
	end
end

-- An order on a target (or Stop): the mod's own event when every game in the battle runs it,
-- else as a player gives it, with the mouse (UAWNet.lua).
function UAWO_GiveOrder(order, units, target, name)
	if not UAWN_DirectOrders or UAWN_DirectOrders() then return UAWO_Send(order, units, target, nil) end
	return UAWN_MouseOrder(order, target, name)
end

-- The units of one kind in the selection, as the command bar gives them an ability (only those that
-- are ready, so a recharging one does not hold the order up).
function UAWO_AbilityUnits(e)
	local objects = e.units
	if objects and table.getn(objects) > 0 then
		local ready = {}
		for _, o in ipairs(objects) do
			if TestValid == nil or TestValid(o) then
				local users = ability_users(o, e.ability)
				for _, user in ipairs(users) do
					local ok, r = pcall(function() return user.Is_Ability_Ready(e.ability, false) end)
					if not ok or r then table.insert(ready, o) break end
				end
			end
		end
		if table.getn(ready) > 0 then return ready end
		return objects
	end
	objects = nil
	if type(Retrieve_Object_List) == "function" and type(SelectedObjectsByType) == "table" and e.type_name then
		local ok, list = pcall(Retrieve_Object_List, SelectedObjectsByType[e.type_name])
		if ok and type(list) == "table" and table.getn(list) > 0 then objects = list end
	end
	return objects or {e.unit}
end

function UAWO_Use()
	local ok, err = pcall(UAWO_UseFull)
	if ok then return end
	UAW_Log("menu use: " .. tostring(err))
	local e = UAWO.items[UAWO.index]
	UAW_Say("Cannot use " .. tostring(e and e.name or "this"))
end

function UAWO_UseFull()
	local e = UAWO.items[UAWO.index]
	if not e then return end
	local t = UAWO.target
	if t then
		if TestValid and not TestValid(t.obj) then UAWO_Close(t.name .. " is gone") return end
		if UAWS2_Fogged and UAWS2_Fogged(t.obj, UAWB_Player()) then UAWO_Close(t.name .. " is not visible any more") return end
	end
	if e.kind == "part" then UAWW_OpenPart(e) return end
	if UAWW_KINDS and UAWW_KINDS[e.kind] then UAWW_Use(e) return end
	if e.kind == "produce" then
		if not e.can then UAW_Say("Can't make " .. e.name .. ": " .. UAWO_ProduceReason(e)) return end
		local credits = UAWO_Credits()
		if credits and e.cost and credits < e.cost then
			UAW_Say("Can't make " .. e.name .. ": need " .. UAWB_Need(e.cost, credits) .. " more credits")
			return
		end
		local player = UAWB_Player()
		local okc, can = pcall(function() return e.building.Tactical_Enabler_Can_Produce(e.type, player, 1) end)
		if not (okc and can == true) then UAW_Say("Can't make " .. e.name .. " now") return end
		local ok, err = pcall(Send_GUI_Network_Event, "Networked_Build_Start", {e.building, e.type, player})
		if not ok then UAW_Log("produce: " .. tostring(err)) UAW_Say("Cannot make " .. e.name) return end
		UAWO_WatchProduction(e)
		local okt, secs = pcall(function() return e.type.Get_Tactical_Build_Time() end)
		if okt and type(secs) == "number" and secs > 0 then
			UAW_Say("Making " .. e.name .. ", " .. UAWO_Seconds(secs))
		else
			UAW_Say("Making " .. e.name)
		end
	elseif e.kind == "order" then
		-- A part of an enemy walker: that part is the target.
		local target, target_name = t and t.obj, t and t.name
		if e.part then
			if TestValid and not TestValid(e.part) then UAW_Say(e.part_name .. " is destroyed") return end
			target = e.part
			target_name = (t and t.name and (t.name .. " ") or "") .. e.part_name
		end
		if UAWO_GiveOrder(e.order, e.units, target, target_name) then
			local verb = {attack = "Attacking ", attack_move = "Attack moving to ", move = "Moving to ", guard = "Guarding "}
			if e.order == "stop" then UAWO_Close("Stopped") else UAWO_Close((verb[e.order] or "") .. (target_name or "")) end
		else
			UAW_Say("Cannot give the order")
		end
	elseif e.kind == "ability" then
		UAWO_UseAbility(e, t)
	elseif e.kind == "upgrade" then
		UAWO_BuyUpgrade(e)
	elseif e.kind == "upgrade_cancel" then
		UAWO_CancelUpgrade(e)
	elseif e.kind == "elemental" then
		UAWO_SwitchElemental()
	elseif e.kind == "patches" then
		UAWO_OpenPatches(e)
	elseif e.kind == "patch" then
		UAWO_BuyPatch(e)
	elseif e.kind == "sell" then
		UAWO_Sell(e)
	end
end

-- Uses an ability the way its button does (Activate_Ability in the command bar): toggles and instant
-- ones through the game's own Network_Activate_Ability, the build ability into the build menu; ones
-- that need a target are given on the scanner's result.
function UAWO_UseAbility(e, t)
	if e.empty then UAW_Say(e.name .. ": nothing inside") return end
	-- Switching a toggle off is always allowed; anything else has to be ready.
	local switching_off = e.toggle and e.active
	if e.time_left and (e.num_ready or 0) == 0 and not switching_off then
		UAW_Say(e.name .. " is recharging, " .. UAWO_Seconds(e.time_left))
		return
	end
	if not e.ready and not switching_off then
		if e.time_left then UAW_Say(e.name .. " is recharging, " .. UAWO_Seconds(e.time_left)) return end
		UAW_Say(e.name .. " is not ready")
		return
	end
	if e.targeted and not t then
		UAW_Say(e.name .. " needs a target: pick one with the scanner and press Enter")
		return
	end
	if e.targeted then
		local order = (e.targeted == "terrain") and "ability_ground" or "ability"
		local sent
		if not UAWN_DirectOrders or UAWN_DirectOrders() then sent = UAWO_Send(order, UAWO_AbilityUnits(e), t.obj, e.ability)
		else sent = UAWN_MouseAbility(e, t.obj, t.name) end
		if sent then UAWO_Close(e.name .. " on " .. t.name)
		else UAW_Say("Cannot use " .. e.name) end
		return
	end
	if not e.type_name then UAW_Say("Cannot use " .. e.name) return end
	local ok, err = pcall(Activate_Ability, e.ability, e.type_name)
	if not ok then UAW_Log("ability: " .. tostring(err)) UAW_Say("Cannot use " .. e.name) return end
	if e.action == "build" then
		-- The game is now in its build mode for these builders: the mod's build menu lists it.
		UAWO_Close()
		if UAWB_Open then UAWB_Open() end
		return
	end
	if e.toggle and not e.has_alt then
		UAWO_Close(e.name .. (e.active and ", off" or ", on"))
	elseif e.toggle then
		UAWO_Close(e.name)
	else
		UAWO_Close("Using " .. e.name)
	end
end

-- F1: what the entry does.
function UAWO_Help()
	local e = UAWO.items[UAWO.index]
	if not e then return end
	local s = nil
	local tip = UAWT_Type ~= nil
	if UAWW_Help and UAWW_KINDS[e.kind] then
		s = UAWW_Help(e)
	elseif e.kind == "produce" and tip then
		-- The production button's tooltip data (Tactical_Queue_Buy.lua): cost, build time, rate,
		-- cooldown, the lifetime and current build limits.
		local en = e.entry or {}
		s = UAWT_Type(e.type, {e.cost, en[6], en[7], nil, en[8], en[9], en[10], en[11], en[12]})
		if not e.can then s = "Unavailable: " .. UAWO_ProduceReason(e) .. ". " .. (s or "") end
	elseif e.kind == "produce" then
		s = UAWO_TypeDescription(e.type)
		local req = UAWO_Requires(e.type)
		if req then s = (s and (s .. ". ") or "") .. req end
	elseif e.kind == "ability" and tip then
		s = UAWT_Ability(e)
	elseif e.kind == "ability" then
		s = e.description
		if e.targeted == "object" then
			s = (s and (s .. ". ") or "") .. "Used on a target: pick it with the scanner, then Enter"
		elseif e.targeted == "terrain" then
			s = (s and (s .. ". ") or "") .. "Used on a place: pick something there with the scanner, then Enter"
		end
	elseif e.kind == "upgrade" and tip then
		local okt, bt = pcall(function() return e.type.Get_Tactical_Build_Time() end)
		local okc, cost = pcall(function() return e.type.Get_Tactical_Build_Cost() end)
		s = UAWT_Type(e.type, {okc and cost or nil, okt and bt or nil})
		local why = UAWO_UpgradeReason(e)
		if why then s = "Unavailable: " .. why .. ". " .. (s or "") end
	elseif e.kind == "upgrade" then
		s = UAWO_TypeDescription(e.type)
		local req = UAWO_Requires(e.type)
		if req then s = (s and (s .. ". ") or "") .. req end
	elseif e.kind == "sell" then
		s = "Sells " .. UAWB_Name(e.building) .. (e.credits and (" for " .. UAW_Floor(e.credits + 0.5) .. " credits") or "") ..
			". Enter, then Enter again to confirm"
	elseif e.kind == "upgrade_cancel" then
		s = "Stops the upgrade being built and gives the credits back"
	elseif e.kind == "elemental" then
		s = UAWO_Text("TEXT_UI_TACTICAL_MASARI_ELEMENTAL_MODE_BUTTON_DESCRIPTION")
	elseif e.kind == "patches" then
		s = UAWO_Text("TEXT_UI_TACTICAL_NOVUS_PATCH_MENU_DESCRIPTION") or "Faction-wide patches. Enter lists them"
	elseif e.kind == "patch" then
		if tip then
			s = UAWT_Type(e.type, {e.cost})
			if e.duration and e.duration > 0 then s = (s or e.name) .. ". Lasts " .. UAWO_Seconds(e.duration) end
		else
			s = UAWO_TypeDescription(e.type)
			local req = UAWO_Requires(e.type)
			if req then s = (s and (s .. ". ") or "") .. req end
		end
		local why = UAWO_PatchReason(e)
		if why then s = "Unavailable: " .. why .. ". " .. (s or "") end
	elseif e.kind == "order" then
		local help = {attack = "Your units attack it", attack_move = "Your units go there and fight whatever they meet",
			move = "Your units go there", guard = "Your units stay with it and protect it", stop = "Your units stop what they are doing"}
		s = help[e.order]
		-- The game's own way to give it (Keyboard Configuration's names for them).
		local key = nil
		if e.order == "attack" or e.order == "move" then key = "right click"
		elseif e.order == "attack_move" then key = UAWO_Text("TEXT_KEY_CTRL_MODIFIER_ATTACK_MOVE_COMMAND") or "Ctrl + right click"
		elseif e.order == "guard" then key = UAWO_Text("TEXT_KEY_CTRL_ALT_MODIFIER_GUARD_COMMAND") or "Ctrl + Alt + right click"
		elseif e.order == "stop" and UAWN_CommandKey then
			local vk, mods, text = UAWN_CommandKey("COMMAND_STOP")
			key = text or (type(mods) == "string" and mods or nil)
		end
		if key then key = string.gsub(key, "R Click", "right click") end
		if s and key then s = s .. ". In the game: " .. key end
	end
	UAW_Say(s or (e.name .. ", no description"))
end

-- A few frames after a scanner result was selected, once the command bar shows it.
function UAWO_Pending()
	local p = UAWO.pending
	if not p or UAW.frame < p.at then return end
	UAWO.pending = nil
	UAWO_OpenSelection()
end

-- Selection changes: the menu closes when its units are no longer selected; a new selection
-- (the game's group keys, a click) is said and becomes what Enter works on.
function UAWO_Track()
	local cur = type(SelectedObjects) == "table" and SelectedObjects or {}
	local added = false
	for _, o in ipairs(cur) do
		local found = false
		for _, p in ipairs(UAWO.sel) do if p == o then found = true break end end
		if not found then added = true break end
	end
	local changed = added or table.getn(cur) ~= table.getn(UAWO.sel)
	if changed then
		local copy = {}
		for i, o in ipairs(cur) do copy[i] = o end
		UAWO.sel = copy
	end
	if added then
		UAWO.sel_frame = UAW.frame
		if table.getn(cur) > 0 then UAWO.say_sel_at = UAW.frame + 6 end
	end
	if UAWO.say_sel_at and UAW.frame >= UAWO.say_sel_at then
		UAWO.say_sel_at = nil
		-- Not when the mod selected it itself (it says so), nor while a menu talks.
		if not (UAWO.quiet_until and UAW.frame < UAWO.quiet_until) and not UAWB.announce_at and not UAWO.open and not UAWB.open then
			if table.getn(UAWO_MySelection()) > 0 then UAW_Say(UAWB_SelectionText()) end
		end
	end
	if UAWO.open then
		local still = type(SelectedObjects) == "table" and SelectedObjects[1] == UAWO.object
		if still then UAWO.away = 0 else UAWO.away = (UAWO.away or 0) + 1 end
		if UAWO.away > 15 then UAWO_Close("Menu closed") end
	end
end

function UAWO_Update()
	UAWO_Register()
	if UAWN_Update then UAWN_Update() end
	UAWO_Track()
	UAWO_Pending()
	if UAWW_Update then UAWW_Update() end
	UAWO_WatchUpgrade()
	UAWO_WatchProductionUpdate()
end

-- Enter is the mod's while something of yours is selected or a scanner result was just picked;
-- otherwise it stays the game's (chat).
function UAWO_EnterIsOurs()
	if UAWO.open then return true end
	if table.getn(UAWO_MySelection()) > 0 then return true end
	return UAWS2 and UAWS2.list and UAWS2.index > 0 and UAWS2.picked_frame and UAW.frame - UAWS2.picked_frame < 900
end

-- Enter with no menu open: the scanner's result if it was picked after the selection last changed,
-- else the selection, else the result.
function UAWO_Enter()
	local picked = UAWS2 and UAWS2.list and UAWS2.index > 0 and UAWS2.picked_frame
	local fresh = picked and UAW.frame - UAWS2.picked_frame < 900
	if fresh and UAWS2.picked_frame >= UAWO.sel_frame then
		UAWS2.picked_frame = nil
		local e = UAWS2_Current()
		if e then UAWO_Open(e) end
		return
	end
	if table.getn(UAWO_MySelection()) > 0 then UAWO_OpenSelection() return end
	if fresh then
		UAWS2.picked_frame = nil
		local e = UAWS2_Current()
		if e then UAWO_Open(e) end
	end
end

-- Shift+Enter: orders for your selection on the scanner's result, also on your own things
-- (move to your building, guard it).
function UAWO_OrdersOnResult()
	if table.getn(UAWO_MySelection()) == 0 then UAW_Say("Select your units first") return end
	if not (UAWS2 and UAWS2.list and UAWS2.index > 0) then UAW_Say("No result. Page Down first") return end
	local e = UAWS2_Current()
	if e then UAWO_OpenOrders(e) end
end

-- Keys while a menu is open. Returns true when the key was the menu's.
function UAWO_Key(k)
	local vk = k % 256
	local n = table.getn(UAWO.items)
	if vk == UAW_VK.DOWN then UAWO.index = UAWO.index + 1
	elseif vk == UAW_VK.UP then UAWO.index = UAWO.index - 1
	elseif vk == UAW_VK.HOME then UAWO.index = 1
	elseif vk == UAW_VK.END then UAWO.index = n
	elseif vk == UAW_VK.F1 then UAWO_Help() return true
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then UAWO_Use() return true
	elseif vk == UAW_VK.ESC then
		if UAWO.stack and table.getn(UAWO.stack) > 0 then UAWO_Pop() else UAWO_Close("Menu closed") end
		return true
	elseif vk == UAW_VK.PGUP or vk == UAW_VK.PGDN then UAWO_Close() return false
	else return false end
	if UAWO.index < 1 then UAWO.index = n end
	if UAWO.index > n then UAWO.index = 1 end
	UAW_Say(UAWO_Describe(UAWO.index))
	return true
end
