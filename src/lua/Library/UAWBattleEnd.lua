LUA_PREP = true
-- UAW Access: the battle results screen (Advanced_Battle_End_Dialog).
-- Its results list draws faction logos and numbers in columns, so the mod reads the same data the
-- dialog fills it from (Finalize_Init: Winning_Team_List, Teams, the game scoring script's results)
-- and puts one item per player at the top: "Team 1, victory. Commander, you, Masari. Units destroyed 12,
-- buildings destroyed 3, heroes destroyed 0, resources collected 2400". The buttons follow as usual.

UAWE_FACTIONS = {MASARI = "Masari", ALIEN = "Hierarchy", NOVUS = "Novus", MILITARY = "Military"}

function UAWE_Showing()
	return UAW_SCRIPT == "Advanced_Battle_End_Dialog" and type(Winning_Team_List) == "table" and type(Teams) == "table"
end

function UAWE_Won()
	local me = LocalPlayer
	for _, r in pairs(Winning_Team_List) do
		if r.player == me then return true end
	end
	return false
end

function UAWE_Number(v)
	if type(v) == "number" then return tostring(UAW_Floor(v + 0.5)) end
	return tostring(v or 0)
end

function UAWE_Player(r, won)
	local name = "Player"
	local ok, n = pcall(function() return r.player.Get_Name() end)
	if ok and n ~= nil and tostring(n) ~= "" then name = tostring(n) end
	if r.player == LocalPlayer then name = name .. ", you" end
	local faction = UAWE_FACTIONS[tostring(r.faction or "")]
	if not faction then
		local okf, f = pcall(function() return r.player.Get_Faction_Name() end)
		faction = okf and (UAWE_FACTIONS[tostring(f)] or tostring(f)) or ""
	end
	local credits = 0
	local okc, c = pcall(function() return r.player.Get_Total_Credits_Collected() end)
	if okc then credits = c end
	return "Team " .. UAWE_Number(r.team) .. ", " .. (won and "victory" or "defeat") .. ". " .. name .. ", " .. faction ..
		". Units destroyed " .. UAWE_Number(r.units_destroyed) ..
		", buildings destroyed " .. UAWE_Number(r.buildings_destroyed) ..
		", heroes destroyed " .. UAWE_Number(r.heroes_destroyed) ..
		", resources collected " .. UAWE_Number(credits)
end

function UAWE_Item(k, text)
	return {
		fqn = "UAW.Result" .. k, kind = "action", label = text, name = text,
		x = 0.5, y = 0.001 + k * 0.0001, w = 0.0001, h = 0.0001,
		value_fn = function() return "" end,
		activate = function() UAW_Say(text) end,
	}
end

local uawe_prev_items = UAW_Scene_Items
function UAW_Scene_Items()
	if not UAWE_Showing() then
		if uawe_prev_items then return uawe_prev_items() end
		return nil
	end
	local items, k = {}, 0
	for _, r in pairs(Winning_Team_List) do
		k = k + 1
		table.insert(items, UAWE_Item(k, UAWE_Player(r, true)))
	end
	for _, team in pairs(Teams) do
		for _, r in pairs(team) do
			k = k + 1
			table.insert(items, UAWE_Item(k, UAWE_Player(r, false)))
		end
	end
	return items
end

local uawe_prev_title = UAW_Scene_Title
function UAW_Scene_Title()
	if not UAWE_Showing() then
		if uawe_prev_title then return uawe_prev_title() end
		return nil
	end
	local s = "Battle over, " .. (UAWE_Won() and "victory" or "defeat")
	local ok, t = pcall(function() return this.Text_Session_Length.Get_Text() end)
	if ok and t ~= nil and tostring(t) ~= "" then s = s .. ". " .. tostring(t) end
	return s
end
