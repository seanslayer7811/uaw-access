LUA_PREP = true
-- UAW Access online: every player's game has to stay in step (an Alamo battle runs on each machine
-- and only the players' commands travel), so the mod never changes the battle on its own machine.
-- Everything it does goes out the way the game's own buttons and mouse do it:
--   production, research, upgrades, hard points, selling, Novus patches, the Masari switch and
--   abilities: the game's own network events, handled by the game's own code on every machine,
--   with or without the mod;
--   placing a building: a real left click on the game's outline.
-- Orders on a target (Move, Attack, Attack move, Guard, Stop) have no game event: the game gives them
-- from the mouse. So:
--   when no one else in the battle can be without the mod (a battle with no other human player, or
--   every other human player's UAW Access has said hello with the same version), they go through
--   the mod's own event UAW_Network_Order, which every UAW Access game runs the same way;
--   otherwise the mod gives them exactly as a player would: the camera on the target, then a right
--   click (Ctrl + right click for Attack move, Ctrl + Alt + right click for Guard: the game's fixed
--   keys), the game's Stop key, or for an ability on a target, its button's targeting and a left click.
-- The hello ("UAW_Hello": player, version) changes nothing in the battle; a game without the mod
-- has no handler for it and ignores it.

UAWN = {version = 1, peers = {}, hellos = 0, next_hello = 90, pending = nil}

local function same_player(a, b)
	if a == nil or b == nil then return false end
	if a == b then return true end
	local oka, ia = pcall(function() return a.Get_ID() end)
	local okb, ib = pcall(function() return b.Get_ID() end)
	return oka and okb and ia ~= nil and ia == ib
end

local function player_id(p)
	local ok, id = pcall(function() return p.Get_ID() end)
	if ok and id ~= nil then return tostring(id) end
	return tostring(p)
end

local function player_name(p)
	local ok, n = pcall(function() return p.Get_Name() end)
	if ok and n ~= nil and tostring(n) ~= "" then return tostring(n) end
	return "player " .. player_id(p)
end

function UAWN_Multiplayer()
	local ok, mp = pcall(Is_Multiplayer_Skirmish)
	if ok and mp == true then return true end
	ok, mp = pcall(Is_Multiplayer_Or_Replay)
	if ok and mp == true then
		local okr, r = pcall(Is_Replay)
		return not (okr and r == true)
	end
	return false
end

function UAWN_Replay()
	local ok, r = pcall(Is_Replay)
	return ok and r == true
end

-- Every human player in the battle but you (observers too: their game has to stay in step as well).
function UAWN_OtherHumans()
	local me = UAWB_Player()
	local out, seen = {}, {}
	local function consider(p)
		if p == nil or same_player(p, me) then return end
		local id = player_id(p)
		if seen[id] then return end
		local okh, human = pcall(function() return p.Is_Human() end)
		if okh and human == true then
			seen[id] = true
			table.insert(out, p)
		end
	end
	for i = 0, 15 do
		local ok, p = pcall(Find_Player, i)
		if ok then consider(p) end
	end
	-- Also ask the other way round, should the numbering skip.
	if me then
		local oke, enemies = pcall(function() return me.Get_All_Enemy_Players() end)
		if oke and type(enemies) == "table" then for _, p in pairs(enemies) do consider(p) end end
	end
	return out
end

-- True when the mod's own order event is safe: everyone who could receive it runs it the same way.
function UAWN_DirectOrders()
	if UAWN_Replay() then return false end
	if not UAWN_Multiplayer() then return true end
	for _, p in ipairs(UAWN_OtherHumans()) do
		if UAWN.peers[player_id(p)] ~= UAWN.version then return false end
	end
	return true
end

-- For the log and the snapshot.
function UAWN_Status()
	if UAWN_Replay() then return "replay" end
	if not UAWN_Multiplayer() then return "no other human players: the mod's own orders" end
	local missing = {}
	for _, p in ipairs(UAWN_OtherHumans()) do
		local v = UAWN.peers[player_id(p)]
		if v == nil then table.insert(missing, player_name(p) .. " (no UAW Access heard)")
		elseif v ~= UAWN.version then table.insert(missing, player_name(p) .. " (UAW Access version " .. tostring(v) .. ")") end
	end
	if table.getn(missing) == 0 then return "online, every player has UAW Access " .. UAWN.version .. ": the mod's own orders" end
	return "online, orders with the mouse because of " .. table.concat(missing, ", ")
end

-- Runs on every machine with the mod when a hello arrives (registered in UAWO_Register).
function UAW_On_Hello(event, source, player, version)
	if player == nil or same_player(player, UAWB_Player()) then return end
	local id = player_id(player)
	local known = UAWN.peers[id]
	UAWN.peers[id] = version
	if known == nil then
		UAW_Log("UAW Access " .. tostring(version) .. " heard from " .. player_name(player))
		-- Answer, so a player whose hello went out before this game was listening hears ours too.
		if UAWN.hellos < 8 then UAWN.next_hello = UAW.frame + 30 end
	end
end

function UAWN_SendHello()
	UAWN.hellos = UAWN.hellos + 1
	local ok, err = pcall(Send_GUI_Network_Event, "UAW_Hello", {UAWB_Player(), UAWN.version})
	if not ok then UAW_LogOnce("hello: " .. tostring(err)) end
end

-- ------------------------------------------------------------------ orders with the mouse
-- The game's key for a command ("COMMAND_STOP"), as a virtual key and modifiers for the DLL.
local KEY_NAMES = {SPACE = 32, ENTER = 13, TAB = 9, BACKSPACE = 8, HOME = 36, END = 35, INSERT = 45,
	DELETE = 46, ["PAGE UP"] = 33, ["PAGE DOWN"] = 34, PAUSE = 19, UP = 38, DOWN = 40, LEFT = 37, RIGHT = 39}

-- The key text, asked every way the game does: the command bar's Get_Game_Command_Mapped_Key_Text
-- (second argument the game mode: 1 battle; the general interface commands such as scrolling sit
-- under -1, no mode), then Keyboard Configuration's own KeyboardConfig object.
function UAWN_CommandKeyText(command)
	local tries = {}
	if Get_Game_Command_Mapped_Key_Text ~= nil then
		table.insert(tries, function() return Get_Game_Command_Mapped_Key_Text(command, 1) end)
		table.insert(tries, function() return Get_Game_Command_Mapped_Key_Text(command, -1) end)
		table.insert(tries, function() return Get_Game_Command_Mapped_Key_Text(command) end)
	end
	if KeyboardConfig ~= nil then
		table.insert(tries, function() return KeyboardConfig.Get_Game_Command_Mapped_Key_Text(command) end)
	end
	for _, f in ipairs(tries) do
		local ok, text = pcall(f)
		if ok and text ~= nil and text ~= false then
			text = UAWB_Trim(tostring(text))
			if text ~= "" and string.sub(text, 1, 1) ~= "[" then return text end
		end
	end
	return nil
end

function UAWN_CommandKey(command)
	local text = UAWN_CommandKeyText(command)
	if text == nil then return nil end
	local mods, vk = {}, nil
	local each = string.gmatch or string.gfind
	for part in each(text, "[^%+]+") do
		local p = string.upper(UAWB_Trim(part))
		if p == "CTRL" or p == "CONTROL" then table.insert(mods, "ctrl")
		elseif p == "ALT" then table.insert(mods, "alt")
		elseif p == "SHIFT" then table.insert(mods, "shift")
		elseif string.len(p) == 1 and string.find(p, "^[A-Z0-9]$") then vk = string.byte(p)
		elseif string.find(p, "^F%d%d?$") then vk = 111 + tonumber(string.sub(p, 2))
		elseif KEY_NAMES[p] then vk = KEY_NAMES[p]
		else return nil, text end
	end
	if not vk then return nil, text end
	return vk, table.concat(mods, "+"), text
end

-- Gives an order as a player would. Returns true when it went out (or will in a few frames).
function UAWN_MouseOrder(order, target, name)
	if order == "stop" then
		local vk, mods, text = UAWN_CommandKey("COMMAND_STOP")
		if not vk then
			UAW_Log("stop key not usable: " .. tostring(mods or text))
			return false
		end
		UAW_Cmd("press", tostring(vk) .. ((mods and mods ~= "") and ("," .. mods) or ""))
		return true
	end
	if not target or not UAWB_Camera(target) then return false end
	local click = {attack = "rclick", move = "rclick", attack_move = "rclick", guard = "rclick"}
	local mods = {attack_move = "ctrl", guard = "ctrl+alt"}
	if not click[order] then return false end
	UAWN.pending = {at = UAW.frame + 3, verb = click[order], mods = mods[order], name = name}
	return true
end

-- An ability on a target as its button does: the game's targeting (the command bar's own
-- Activate_Ability), then a left click on the target with the camera on it.
function UAWN_MouseAbility(e, target, name)
	if not e.type_name or type(Activate_Ability) ~= "function" then return false end
	if not UAWB_Camera(target) then return false end
	local ok, err = pcall(Activate_Ability, e.ability, e.type_name)
	if not ok then UAW_Log("ability targeting: " .. tostring(err)) return false end
	UAWN.pending = {at = UAW.frame + 4, verb = "click", ability = e.ability, name = name, type_name = e.type_name}
	return true
end

function UAWN_PendingUpdate()
	local p = UAWN.pending
	if not p or UAW.frame < p.at then return end
	if p.stage == "check" then
		UAWN.pending = nil
		-- The game ends its targeting once a target is taken (On_Special_Ability_Targeting_Ended).
		if CurrentSpecialAbilityUnitTypeName ~= nil and CurrentSpecialAbilityName == p.ability then
			pcall(GUI_End_Special_Ability_Targeting)
			CurrentSpecialAbilityUnitTypeName = nil
			CurrentSpecialAbilityName = nil
			UAW_Say("The game did not take " .. tostring(p.name) .. " as a target")
		end
		return
	end
	UAW_Cmd(p.verb, "0.5000,0.5000" .. (p.mods and ("," .. p.mods) or ""))
	if p.ability then
		p.stage, p.at = "check", UAW.frame + 12
	else
		UAWN.pending = nil
	end
end

function UAWN_Update()
	if UAWN_Multiplayer() and UAWN.next_hello and UAW.frame >= UAWN.next_hello then
		UAWN_SendHello()
		-- Again a little later and once more after that, for anyone whose game was still loading.
		if UAWN.hellos == 1 then UAWN.next_hello = UAW.frame + 450
		elseif UAWN.hellos == 2 then UAWN.next_hello = UAW.frame + 1800
		else UAWN.next_hello = nil end
		if UAWN.hellos == 1 then UAWN.logged_at = UAW.frame + 600 end
	end
	if UAWN.logged_at and UAW.frame >= UAWN.logged_at then
		UAWN.logged_at = nil
		UAW_Log("orders: " .. UAWN_Status())
	end
	UAWN_PendingUpdate()
end
