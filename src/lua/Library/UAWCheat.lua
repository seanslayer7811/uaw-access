LUA_PREP = true
-- UAW Access: campaign trainer. Numpad 1 turns infinite health for your units on and off.
-- Campaign battles only (Is_Campaign_Game, and never online or in a replay): the key does nothing
-- anywhere else, and stays the game's there. While on, every unit of yours (and each hard point of a
-- walker) is made invulnerable with the game's own Make_Invulnerable, the command the campaign's
-- story scripts use; new units are covered every two seconds. Off makes them vulnerable again.
--
-- The game runs its simulation on a thread of its own: an interface script must not change units at
-- any moment it likes (doing so once a second crashed the game, 2026-11-15). The game's own interface
-- changes units only in a network event's handler (Network_Sell_Object: object.Sell()), which the game
-- runs at a safe point between simulation steps. So the trainer sends its own event
-- (UAW_Network_Invulnerable, registered with the mod's order event in UAWO_Register) and changes the
-- units in its handler, exactly like the mod's orders (UAW_Network_Order).
--
-- The choice is kept (setting "campaign_invulnerable") for the next campaign battle, which says so
-- when it starts. Runs in the tactical command bar scene, driven from UAW_Match_Update.

if LuaGlobalCommandLinks == nil then LuaGlobalCommandLinks = {} end
LuaGlobalCommandLinks[14] = true -- Is_Campaign_Game

UAWC = {on = nil, campaign = nil, checked_frame = -1000, next_apply = 0, announced = false, failed = false,
	waiting = nil, say = nil}
UAWC_VK = 97 -- Numpad 1 (Num Lock on; with it off the DLL turns the numpad's End into this)
UAWC_FILTER = "~Stationary + ~Insignificant + ~Hardpoint + ~Resource + ~Resource_INST"
UAWC_EVENT = "UAW_Network_Invulnerable"

-- A campaign battle, played alone. Checked every 10 seconds.
function UAWC_Campaign()
	if UAWC.campaign ~= nil and UAW.frame - UAWC.checked_frame < 300 then return UAWC.campaign end
	UAWC.checked_frame = UAW.frame
	local c = false
	if Is_Campaign_Game ~= nil then
		local ok, v = pcall(Is_Campaign_Game)
		c = ok and v == true
	end
	if c and UAWN_Multiplayer and UAWN_Multiplayer() then c = false end
	if c and UAWN_Replay and UAWN_Replay() then c = false end
	if c ~= UAWC.campaign then UAW_Log("campaign battle: " .. tostring(c)) end
	UAWC.campaign = c
	return c
end

function UAWC_On()
	if UAWC.on == nil then UAWC.on = UAWS_Get and UAWS_Get("campaign_invulnerable", 0) >= 1 or false end
	return UAWC.on
end

-- The key, for UAWB_SetKeys: plain Numpad 1, only in a campaign battle.
function UAWC_Keys()
	if UAWC_Campaign() then return UAWC_VK .. ":0" end
	return nil
end

-- Sets every unit of yours (and its hard points). Only from the event's handler. Returns how many
-- units, and how many refused.
function UAWC_SetAll(player, value)
	if player == nil then return 0, 0 end
	local ok, units = pcall(Find_All_Objects_Of_Type, UAWC_FILTER, player)
	if not ok or type(units) ~= "table" then return 0, 0 end
	local n, bad, err = 0, 0, nil
	for _, u in pairs(units) do
		if TestValid == nil or TestValid(u) then
			n = n + 1
			local okm, e = pcall(function() u.Make_Invulnerable(value) end)
			if not okm then bad = bad + 1 err = err or e end
			local okh, hps = pcall(function() return u.Get_All_Hard_Points() end)
			if okh and type(hps) == "table" then
				for _, hp in pairs(hps) do
					if TestValid == nil or TestValid(hp) then pcall(function() hp.Make_Invulnerable(value) end) end
				end
			end
		end
	end
	if bad > 0 then UAW_LogOnce("make invulnerable refused: " .. tostring(err)) end
	return n, bad
end

-- Asks for the change; the handler below makes it. say: what to tell the player once it is done.
function UAWC_Request(on, say)
	local player = UAWB_Player and UAWB_Player()
	if player == nil then return false end
	local ok, err = pcall(Send_GUI_Network_Event, UAWC_EVENT, {player, on and 1 or 0})
	if not ok then
		UAW_LogOnce("invulnerable event: " .. tostring(err))
		return false
	end
	UAWC.waiting = UAW.frame
	if say then UAWC.say = say end
	return true
end

-- The event's handler (the game runs it between simulation steps).
function UAW_On_Network_Invulnerable(event, source, player, on)
	UAWC.waiting = nil
	if not UAWC_Campaign() then return end
	local me = UAWB_Player and UAWB_Player()
	if player ~= nil and me ~= nil and player ~= me then return end
	local n, bad = UAWC_SetAll(player or me, on == 1)
	local say = UAWC.say
	UAWC.say = nil
	if on == 1 and n > 0 and bad == n then
		UAWC.failed = true
		if say then UAW_Say("Infinite health is not available, the game refused it") end
		return
	end
	if say == "on" then
		UAW_Say("Infinite health on, " .. n .. (n == 1 and " unit" or " units"))
	elseif say == "off" then
		UAW_Say("Infinite health off")
	elseif say == "start" then
		UAW_SayQ("Infinite health is on. Numpad 1 turns it off")
	end
	if say then UAW_Log("infinite health " .. (on == 1 and "on" or "off") .. ": " .. n .. " units") end
end

function UAWC_Key()
	if not UAWC_Campaign() then return false end
	if UAWC.failed then UAW_Say("Infinite health is not available here") return true end
	local on = not UAWC_On()
	if not UAWC_Request(on, on and "on" or "off") then
		UAW_Say("Infinite health is not available here")
		return true
	end
	UAWC.on = on
	UAWC.announced = true
	if UAWS_Set then UAWS_Set("campaign_invulnerable", on and 1 or 0) end
	UAWC.next_apply = UAW.frame + 60
	return true
end

-- Every frame of a battle: keeps new units covered while it is on, says it is on when a campaign
-- battle starts, and notices when the game never delivers the event.
function UAWC_Update()
	if UAWC.waiting and UAW.frame - UAWC.waiting > 150 then
		UAWC.waiting = nil
		UAWC.failed = true
		UAW_Log("infinite health: the game never delivered " .. UAWC_EVENT)
		if UAWC.say then UAW_Say("Infinite health is not available, the game did not respond") end
		UAWC.say = nil
		return
	end
	if not UAWC_On() or UAWC.failed or UAWC.waiting then return end
	if UAW.frame < UAWC.next_apply then return end
	UAWC.next_apply = UAW.frame + 60
	if UAW.frame < 90 or not UAWC_Campaign() then return end
	local say = nil
	if not UAWC.announced then
		UAWC.announced = true
		say = "start"
	end
	UAWC_Request(true, say)
end
