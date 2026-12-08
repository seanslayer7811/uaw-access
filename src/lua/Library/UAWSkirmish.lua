LUA_PREP = true
-- UAW Access: the player seats on the Skirmish setup screen (after Next).
--
-- Each seat is drawn by a Lobby_Player_Info_Cluster scene whose arrows only work by mouse. This runs
-- inside Skirmish_Setup_Dialog's own Lua, so it reads the seats from the dialog's data
-- (ClientSeatAssignments, Network_Get_Client) and changes them with the dialog's own functions,
-- exactly what the arrows do: select the player, then On_Player_Faction_Up_Clicked and so on.

UAWS_COLORS = {[1] = "white", [2] = "red", [3] = "orange", [4] = "yellow", [5] = "green", [6] = "cyan",
	[7] = "blue", [8] = "purple", [9] = "gray"}
UAWS_FACTIONS = {[2] = "Novus", [3] = "Hierarchy", [4] = "Masari", [5] = "Military"}

function UAWS_Showing()
	if UAW_SCRIPT ~= "Skirmish_Setup_Dialog" then return false end
	if type(ClientSeatAssignments) ~= "table" or type(ViewPlayerInfoClusters) ~= "table" then return false end
	if VIEW_STATE_GAME_STAGING == nil or ViewState ~= VIEW_STATE_GAME_STAGING then return false end
	return true
end

function UAW_Scene_Title()
	if UAW_SCRIPT ~= "Skirmish_Setup_Dialog" or ViewState == nil then return nil end
	if ViewState == VIEW_STATE_GAME_STAGING then return "Skirmish players" end
	return "Skirmish game settings"
end

function UAWS_Text(v)
	if v == nil then return "" end
	return tostring(v)
end

function UAWS_Faction(c)
	local ok, name = pcall(function() return Get_Localized_Faction_Name(c.faction) end)
	if ok and name ~= nil and tostring(name) ~= "" then return tostring(name) end
	return UAWS_FACTIONS[c.faction] or ("faction " .. UAWS_Text(c.faction))
end

function UAWS_Color(c)
	local s = UAWS_COLORS[c.color] or ("color " .. UAWS_Text(c.color))
	local ok, taken = pcall(function() return Check_Color_Is_Taken(c) end)
	if ok and taken then s = s .. ", also used by another player" end
	return s
end

function UAWS_Name(c)
	local name = UAWS_Text(c.name)
	if c.is_ai then
		local ok, ai = pcall(function() return Network_Get_AI_Name(c.ai_difficulty) end)
		if ok and ai ~= nil then name = tostring(ai) end
	end
	if LocalClient and c.common_addr == LocalClient.common_addr then name = name .. ", you" end
	return name
end

-- The seat's player as it is now (the dialog replaces its tables as it updates).
function UAWS_Client(seat)
	local entry = ClientSeatAssignments[seat]
	if entry == nil or entry.common_addr == nil then return nil, entry end
	local ok, c = pcall(Network_Get_Client, entry.common_addr)
	if ok and c then return c, entry end
	return nil, entry
end

-- What the cluster's arrows do: select this player in the dialog, then run the dialog's handler.
function UAWS_Change(seat, handler_name)
	local c = UAWS_Client(seat)
	if not c then return end
	pcall(On_Player_Cluster_Clicked, nil, nil, c.common_addr)
	local fn = _G[handler_name]
	if type(fn) ~= "function" then UAW_Say("Cannot change that") return end
	local ok, err = pcall(fn)
	if not ok then UAW_Log("skirmish " .. handler_name .. ": " .. tostring(err)) end
end

function UAWS_Setting(seat, k, label, value_fn, left_handler, right_handler)
	return {
		fqn = "UAW.Seat" .. seat .. "." .. label, kind = "setting", label = label, name = label,
		x = 0.5, y = 0.1 + seat * 0.02 + k * 0.002, w = 0.001, h = 0.001,
		value_fn = value_fn,
		adjust = function(dir)
			UAWS_Change(seat, dir < 0 and left_handler or right_handler)
			local ok, v = pcall(value_fn)
			if ok then UAW_Say(tostring(v)) end
		end,
		activate = function() UAW_Say("Left and right arrows change it") end,
	}
end

function UAWS_Action(seat, k, label, fn, value_fn)
	return {
		fqn = "UAW.Seat" .. seat .. "." .. label, kind = "action", label = label, name = label,
		x = 0.5, y = 0.1 + seat * 0.02 + k * 0.002, w = 0.001, h = 0.001,
		value_fn = value_fn or function() return "button" end,
		activate = fn,
	}
end

function UAW_Scene_Items()
	if not UAWS_Showing() then return nil end
	local items = {}
	local seats = MapPlayerLimit or 0
	for seat = 1, seats do
		local c, entry = UAWS_Client(seat)
		local title = "Seat " .. seat
		if c then
			local s = seat
			table.insert(items, UAWS_Action(s, 0, title, function()
				local p = UAWS_Client(s)
				if p then UAW_Say(UAWS_Name(p) .. ", " .. UAWS_Faction(p) .. ", team " .. UAWS_Text(p.team) .. ", " .. UAWS_Color(p)) end
			end, function()
				local p = UAWS_Client(s)
				if not p then return "empty" end
				return UAWS_Name(p) .. ", " .. UAWS_Faction(p) .. ", team " .. UAWS_Text(p.team) .. ", " .. UAWS_Color(p)
			end))
			table.insert(items, UAWS_Setting(s, 1, "Faction", function()
				local p = UAWS_Client(s) return p and UAWS_Faction(p) or ""
			end, "On_Player_Faction_Up_Clicked", "On_Player_Faction_Down_Clicked"))
			table.insert(items, UAWS_Setting(s, 2, "Team", function()
				local p = UAWS_Client(s) return p and UAWS_Text(p.team) or ""
			end, "On_Player_Team_Down_Clicked", "On_Player_Team_Up_Clicked"))
			table.insert(items, UAWS_Setting(s, 3, "Color", function()
				local p = UAWS_Client(s) return p and UAWS_Color(p) or ""
			end, "On_Player_Color_Up_Clicked", "On_Player_Color_Down_Clicked"))
			if c.is_ai then
				table.insert(items, UAWS_Setting(s, 4, "Difficulty", function()
					local p = UAWS_Client(s) return p and UAWS_Name(p) or ""
				end, "On_Player_Difficulty_Down_Clicked", "On_Player_Difficulty_Up_Clicked"))
				table.insert(items, UAWS_Action(s, 5, "Remove computer player", function()
					local p = UAWS_Client(s)
					if not p then return end
					pcall(On_AI_Player_Removed, nil, nil, p.common_addr)
					UAW_Say("Removed. Seat " .. s .. " is open")
				end))
			end
		elseif entry and entry.is_closed then
			local s = seat
			table.insert(items, UAWS_Action(s, 0, title, function()
				pcall(On_Info_Cluster_State_Changed, nil, nil, CLUSTER_STATE_OPEN, s)
				UAW_Say("Seat " .. s .. " opened")
			end, function() return "closed. Press Enter to open it" end))
		else
			local s = seat
			table.insert(items, UAWS_Action(s, 0, title .. ", open. Add computer player", function()
				pcall(On_AI_Player_Added, nil, nil, s)
				local p = UAWS_Client(s)
				if p then UAW_Say("Added " .. UAWS_Name(p) .. ", " .. UAWS_Faction(p)) else UAW_Say("Added") end
			end))
			table.insert(items, UAWS_Action(s, 1, "Close seat " .. s, function()
				pcall(On_Info_Cluster_State_Changed, nil, nil, CLUSTER_STATE_CLOSED, s)
				UAW_Say("Seat " .. s .. " closed")
			end))
		end
	end
	return items
end
