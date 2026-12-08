LUA_PREP = true
-- UAW Access in a match: F1 tooltips, spoken from the same data and engine calls as the game's own
-- tooltips (Tooltip_Scene.lua, the floating one, and Expanded_Tooltip_Scene.lua, the big one that
-- opens when the mouse stays on a button or an object):
--   a type (a build button, a unit or upgrade in a production menu, a hard point, a patch): name,
--     cost (and how much you are short), build time, population, the build limits, extra lock
--     information, good against / vulnerable to, the description, the requirements still missing;
--   an ability: name, its key, how long until it is ready, its recharge time and credit cost, the
--     population of what it spawns, the description;
--   an object on the map: name, whose it is, health, DMA (Novus), resources left, good against /
--     vulnerable to, the description, the upgrades it can take, its research tree upgrades;
--   a button with plain text (HUD buttons): its name, key and description.
-- Every piece is asked for on its own (pcall), so a missing one is just left out.

UAWT = {}

local function clean(x)
	if x == nil or x == false then return nil end
	local ok, s = pcall(function() return UAWO_Clean(tostring(x)) end)
	if ok then return s end
	return nil
end

local function call(f)
	local ok, v = pcall(f)
	if ok then return v end
	return nil
end

local function num(v)
	if type(v) == "number" then return v end
	return nil
end

-- The game's text for an id, with its ##0 / ##1 tokens taken out ("Good against:").
local function label(id, fallback)
	local t = UAWO_Text and UAWO_Text(id)
	if not t then return fallback end
	t = string.gsub(t, "%s*##%d%s*", " ")
	t = UAWB_Trim(t)
	if t == "" then return fallback end
	return t
end

local function add(parts, s)
	if s and s ~= "" then table.insert(parts, s) end
end

function UAWT_Join(parts)
	local out = {}
	for _, p in ipairs(parts) do
		p = string.gsub(p, "[%.%s]+$", "")
		if p ~= "" then table.insert(out, p) end
	end
	return table.concat(out, ". ")
end

local function good_vulnerable(parts, t)
	if not t then return end
	local g = clean(call(function() return t.Get_Tooltip_Good_Against_Text() end))
	if g then add(parts, label("TEXT_TOOLTIP_GOOD_AGAINST", "Good against:") .. " " .. g) end
	local v = clean(call(function() return t.Get_Tooltip_Vulnerable_To_Text() end))
	if v then add(parts, label("TEXT_TOOLTIP_VULNERABLE_TO", "Vulnerable to:") .. " " .. v) end
end

local function cost_text(cost)
	if not cost or cost <= 0 then return nil end
	local s = UAW_Floor(cost + 0.5) .. " credits"
	local credits = UAWO_Credits()
	if credits and credits < cost then s = s .. ", you need " .. UAWB_Need(cost, credits) .. " more" end
	return s
end

local function cap_text(count, cap, walker, lifetime)
	if not cap or cap < 0 or count == nil then return nil end
	local what
	if lifetime then what = walker and "walker limit for this battle" or "limit for this battle"
	else what = walker and "walker limit" or "build limit" end
	local s = what .. " " .. UAW_Floor(count) .. " of " .. UAW_Floor(cap)
	if count >= cap then s = s .. ", reached" end
	return s
end

-- d: {cost, time, rate, warm_up, cooldown, life_cap, life_count, cap, count, pop_category, lock_info,
--     patch_state, obj} (the order of the game's 'type' tooltip data, see Make_Tooltip_For_Type).
function UAWT_Type(t, d, obj)
	d = d or {}
	if t == nil then return nil end
	if call(function() return t.Has_Behavior(39) end) then
		local final = call(function() return t.Get_Tactical_Buildable_Constructed_Type() end)
		if final then t = final end
	end
	local parts = {}
	add(parts, UAWB_Name(t))
	add(parts, cost_text(num(d[1])))
	local time = num(d[2])
	if time and time > 0 then add(parts, "build time " .. UAWO_Seconds(time))
	elseif num(d[5]) and d[5] > 0 then add(parts, "recharge " .. UAWO_Seconds(d[5])) end
	if num(d[3]) and d[3] > 0 and d[3] ~= 1 then
		add(parts, (d[3] < 1) and "building slower than normal" or "building faster than normal")
	end
	local pop = num(call(function() return t.Get_Unit_Pop_Cap() end))
	if pop and pop > 0 then add(parts, "population " .. UAW_Floor(pop)) end
	local walker = d[10] ~= nil and POP_CAP_CATEGORY_WALKER ~= nil and d[10] == POP_CAP_CATEGORY_WALKER
	add(parts, cap_text(num(d[9]), num(d[8]), walker, false))
	add(parts, cap_text(num(d[7]), num(d[6]), walker, true))
	add(parts, clean(d[11]))
	if d[12] ~= nil and PATCH_STATE_ACTIVE ~= nil then
		if d[12] == PATCH_STATE_ACTIVE then add(parts, label("TEXT_ACTIVE_PATCH", "Active"))
		elseif d[12] == PATCH_STATE_INACTIVE then add(parts, label("TEXT_EXPIRED_PATCH", "Expired")) end
	end
	good_vulnerable(parts, t)
	add(parts, clean(call(function() return t.Get_Tooltip_Description_Text(obj) end)))
	add(parts, UAWO_Requires(t))
	return UAWT_Join(parts)
end

-- An ability: the mod's ability entry (UAWO_Abilities), as the command bar fills its button's tooltip.
function UAWT_Ability(e)
	local parts = {}
	local name = e.name
	if e.source then name = name .. ", from " .. e.source end
	add(parts, name)
	if e.key then add(parts, "key " .. e.key) end
	local st = UAWO_AbilityState and UAWO_AbilityState(e)
	add(parts, st)
	-- Recharge time and credit cost (Update_Ability_Tooltip: Get_Unit_Ability_Data).
	local owner = e.owner or e.unit
	local data = owner and call(function() return owner.Get_Unit_Ability_Data(e.ability) end)
	if type(data) == "table" then
		if num(data[1]) and data[1] > 0 then add(parts, "recharge time " .. UAWO_Seconds(data[1])) end
		if num(data[2]) and data[2] > 0 then add(parts, "costs " .. cost_text(data[2])) end
	end
	if type(e.spawns) == "table" and e.spawns[1] then
		local st2 = call(function() return Find_Object_Type(e.spawns[1]) end)
		local pop = st2 and num(call(function() return st2.Get_Unit_Pop_Cap() end))
		if st2 then add(parts, "makes " .. UAWB_Name(st2)) end
		if pop and pop > 0 then add(parts, "population " .. UAW_Floor(pop)) end
	end
	if e.targeted == "object" then add(parts, "used on a target: pick it with the scanner, then Enter")
	elseif e.targeted == "terrain" then add(parts, "used on a place: pick something there with the scanner, then Enter") end
	add(parts, e.description)
	return UAWT_Join(parts)
end

local function owner_text(obj)
	local player = UAWB_Player()
	local owner = call(function() return obj.Get_Owner() end)
	if owner == nil then return nil end
	if owner == player then return "yours" end
	if call(function() return obj.Is_Enemy(player) end) == true then
		local n = clean(call(function() return owner.Get_Name() end))
		return n and ("enemy, " .. n) or "enemy"
	end
	if call(function() return owner.Is_Human() end) == true or call(function() return owner.Is_AI_Player() end) == true then
		local n = clean(call(function() return owner.Get_Name() end))
		return n and ("ally, " .. n) or "ally"
	end
	return "neutral"
end

-- An object on the map (Make_Tooltip_For_Object, Make_Tooltip, Update_Object_Tooltip).
function UAWT_Object(obj)
	if obj == nil or (TestValid and not TestValid(obj)) then return nil end
	local parts = {}
	local tip = call(function() return obj.Get_Object_Tooltip_Display_Text() end)
	if type(tip) ~= "table" then tip = {} end
	add(parts, clean(tip.DisplayName) or UAWB_Name(obj))
	add(parts, owner_text(obj))
	local resources = call(function() if obj.Has_Behavior(143) then return obj.Resource_Get_Resource_Units() end return nil end)
	if num(resources) and resources > 0 then
		add(parts, label("TEXT_HEADER_RESOURCES", "Resources:") .. " " .. UAW_Floor(resources))
	else
		local show = call(function() return obj.Get_Tooltip_Requires_Health_Display() end)
		local health = num(call(function() return obj.Get_Health() end))
		if show ~= false and health and health > 0 then add(parts, "health " .. UAW_Floor(health * 100 + 0.5) .. " percent") end
		local dma = num(call(function() return obj.Get_Attribute_Value("Current_DMA_Level") end))
		local dma_max = num(call(function() return obj.Get_Attribute_Value("DMA_Max") end))
		if dma and dma_max and dma_max > 0 and dma > 0 then add(parts, "DMA " .. UAW_Floor(dma / dma_max * 100 + 0.5) .. " percent") end
	end
	local t = call(function() return obj.Get_Type() end)
	local hp_type = tip.AttachedHPType
	good_vulnerable(parts, (hp_type and hp_type ~= false) and hp_type or t)
	add(parts, clean(tip.DescriptionText) or (t and clean(call(function() return t.Get_Tooltip_Description_Text(obj) end))))
	-- The upgrades it can take (a hard point socket shows its parent's).
	local parent = tip.ParentObject
	local upg = call(function()
		if parent and parent ~= false then return parent.Get_Updated_Buildable_Hardpoints_List() end
		return obj.Get_Updated_Buildable_Hardpoints_List()
	end)
	if type(upg) == "table" then
		local names = {}
		for _, u in pairs(upg) do table.insert(names, UAWB_Name(u)) end
		if table.getn(names) > 0 then add(parts, label("TEXT_TOOLTIP_UPGRADES", "Upgrades:") .. " " .. table.concat(names, ", ")) end
	end
	local res = t and clean(call(function() return t.Get_Tooltip_Researched_Upgrades_Text(obj) end))
	if res then add(parts, label("TEXT_TOOLTIP_RESEARCHED_UPGRADES", "Research tree upgrades:") .. " " .. res) end
	return UAWT_Join(parts)
end

-- A plain button: {text id, key, description id}.
function UAWT_UI(d)
	if type(d) ~= "table" then return nil end
	local parts = {}
	add(parts, UAWO_Text(d[1]))
	if d[2] then add(parts, "key " .. (clean(d[2]) or "")) end
	if d[3] then add(parts, UAWO_Text(d[3])) end
	return UAWT_Join(parts)
end

-- Whatever a game button holds as its tooltip (button.Get_Tooltip_Data()).
function UAWT_FromData(data)
	if type(data) ~= "table" then return nil end
	local kind, d = data[1], data[2]
	if kind == "type" and type(d) == "table" then
		return UAWT_Type(d[1], {d[2], d[3], d[4], d[5], d[6], d[7], d[8], d[9], d[10], d[11], d[12], d[13]})
	elseif kind == "object" and type(d) == "table" then
		return UAWT_Object(d[1])
	elseif kind == "ui" then
		return UAWT_UI(d)
	elseif kind == "patch_queue" and type(d) == "table" then
		local a = UAWT_UI(d[1])
		local b = type(d[2]) == "table" and UAWT_FromData(d[2]) or nil
		if a and b then return a .. ". " .. b end
		return a or b
	elseif kind == "custom" then
		return clean(d)
	elseif kind == "ability" and type(d) == "table" then
		local parts = {}
		add(parts, UAWO_Text(d[3]))
		if d[7] then add(parts, "key " .. (clean(d[7]) or "")) end
		if num(d[6]) and d[6] > 0 then add(parts, "ready in " .. UAWO_Seconds(d[6])) end
		add(parts, UAWO_Text(d[4]))
		return UAWT_Join(parts)
	end
	return nil
end

-- A button's own tooltip, if it has one.
function UAWT_Button(button)
	if button == nil then return nil end
	local data = call(function() return button.Get_Tooltip_Data() end)
	return UAWT_FromData(data)
end

-- F1 outside the menus: the scanner's result if it was picked after the selection last changed,
-- else the first thing selected.
function UAWT_Here()
	local picked = UAWS2 and UAWS2.list and UAWS2.index > 0 and UAWS2.picked_frame
	local fresh = picked and UAW.frame - UAWS2.picked_frame < 900
	if fresh and (UAWO == nil or UAWS2.picked_frame >= (UAWO.sel_frame or 0)) then
		local e = UAWS2_Current and UAWS2_Current()
		if e then
			UAW_Say(UAWT_Object(e.obj) or (e.name .. ", no description"))
			return true
		end
	end
	local sel = type(SelectedObjects) == "table" and SelectedObjects or {}
	if sel[1] then
		local s = UAWT_Object(sel[1])
		if table.getn(sel) > 1 then s = UAWB_SelectionText() .. ". " .. (s or "") end
		UAW_Say(s or UAWB_SelectionText())
		return true
	end
	if UAWS2 and UAWS2.list and UAWS2.index > 0 then
		local e = UAWS2_Current and UAWS2_Current()
		if e then UAW_Say(UAWT_Object(e.obj) or (e.name .. ", no description")) return true end
	end
	return false
end

-- F1 is the mod's outside the menus while there is something to describe.
function UAWT_KeyWanted()
	if type(SelectedObjects) == "table" and SelectedObjects[1] then return true end
	return UAWS2 ~= nil and UAWS2.list ~= nil and UAWS2.index > 0
end
