LUA_PREP = true
-- The engine gives a script only the engine commands its files list in LuaGlobalCommandLinks (the
-- game's preprocessor writes that list at the top of each script). Register_Gameplay_Commands is
-- command 80 (only Gameplay_Options_Dialog and the gamepad option screens list it), so the battle's
-- command bar and the main menu never had it ("Scroll speed, not available here"). This file is
-- loaded into every hooked scene, so listing it here gives it to all of them.
if LuaGlobalCommandLinks == nil then LuaGlobalCommandLinks = {} end
LuaGlobalCommandLinks[80] = true  -- Register_Gameplay_Commands

-- UAW Access in a match: F1 (outside the mod's other menus) opens the mod's settings.
--   Scroll speed: the game's own camera scroll speed (Gameplay Options' Scroll Speed slider,
--     through the game's GameplaySettingsManager, saved by the game), one step per Left / Right.
--   Left and Right arrows: "scroll the camera" (the game's rotate keys are kept from the game) or
--     "rotate the camera" (the game's own).
-- Up / Down move, Left / Right change, Enter changes too, Escape or F1 closes.
-- The mod's own settings are kept by the DLL in %LOCALAPPDATA%\UAW Access\settings.ini.
-- On the first match after this update the game's scroll speed is raised by about 15 percent, once.

UAWS = {open = false, items = {}, index = 1}

function UAWS_Get(name, default)
	local v = UAW_Cmd("get", name)
	if type(v) == "number" and v >= 0 then return v end
	return default
end

function UAWS_Set(name, value)
	UAW_Cmd("set", name .. "=" .. tostring(value))
end

-- ------------------------------------------------------------------ the game's gameplay settings
-- Gameplay_Options_Dialog.lua: Register_Gameplay_Commands() gives GameplaySettingsManager;
-- Get_Current_Settings() a table (Scroll_Speed: the slider's step), Apply(settings) applies and keeps
-- it. Game speed and difficulty are left out of what the mod applies (nil = unchanged, as the dialog
-- does for a disabled slider), so only the scrolling changes.
-- Register_Gameplay_Commands works only in the Gameplay Options dialog's own script, not in the
-- battle's command bar ("Scroll speed, not available here", 2026-11-14). So in a battle the command
-- bar creates that dialog once, hidden (Create_Embedded_Scene, as the main menu does), and asks it:
-- every hooked scene has Interface.UAW_Gameplay (UAW_Hook_Scene), which runs UAW_Gameplay_Do inside
-- that scene. The hidden dialog never shows; its own Escape handler only hides it again.

-- Runs inside whichever scene can reach the settings. Returns a number, -1 when it can't.
--   "get" the scroll speed step, "steps" how many there are, "set" (value) the scroll speed,
--   "edge" 1 when edge scrolling is on, "edge_on" turns it on.
function UAW_Gameplay_Do(action, value)
	if GameplaySettingsManager == nil and Register_Gameplay_Commands ~= nil then
		local okr, err = pcall(Register_Gameplay_Commands)
		if not okr then UAW_LogOnce("settings: Register_Gameplay_Commands failed: " .. tostring(err)) end
	end
	if GameplaySettingsManager == nil then
		UAW_LogOnce("settings: no gameplay settings in " .. tostring(UAW_SCRIPT) .. " (Register_Gameplay_Commands is " .. type(Register_Gameplay_Commands) .. ")")
		return -1
	end
	local ok, s = pcall(function() return GameplaySettingsManager.Get_Current_Settings() end)
	if not ok or type(s) ~= "table" then UAW_LogOnce("settings: Get_Current_Settings failed: " .. tostring(s)) return -1 end
	if action == "steps" then
		if type(SCROLL_SLIDERBAR_STEPS) == "number" and SCROLL_SLIDERBAR_STEPS > 0 then return SCROLL_SLIDERBAR_STEPS end
		return 10
	end
	if action == "get" then return type(s.Scroll_Speed) == "number" and s.Scroll_Speed or -1 end
	if action == "edge" then return (s.Edge_Scroll_Enabled == false) and 0 or 1 end
	if action == "set" or action == "edge_on" then
		if action == "set" then s.Scroll_Speed = value else s.Edge_Scroll_Enabled = true end
		s.Tactical_Game_Speed = nil
		s.Strategic_Game_Speed = nil
		s.Difficulty = nil
		local oka = pcall(function() GameplaySettingsManager.Apply(s) end)
		if not oka then return -1 end
		local ok2, now = pcall(function() return GameplaySettingsManager.Get_Current_Settings() end)
		if action == "set" and ok2 and type(now) == "table" and type(now.Scroll_Speed) == "number" then return now.Scroll_Speed end
		return 1
	end
	return -1
end

-- The hidden Gameplay Options dialog that answers in a battle (made the first time it is needed).
function UAWS_Helper()
	local scene = Scene or (UAW and UAW.scene)
	if scene == nil then return nil end
	if UAWS.helper and (TestValid == nil or TestValid(UAWS.helper)) then return UAWS.helper end
	if UAWS.helper_failed then return nil end
	if Create_Embedded_Scene == nil then UAWS.helper_failed = true UAW_Log("settings: no Create_Embedded_Scene here") return nil end
	local ok, err = pcall(Create_Embedded_Scene, "Gameplay_Options_Dialog", scene, "UAW_Gameplay_Helper")
	local helper = nil
	if ok then
		local okh, h = pcall(function() return scene.UAW_Gameplay_Helper end)
		if okh then helper = h end
	end
	if not helper then
		UAWS.helper_failed = true
		UAW_Log("settings: could not make the gameplay options helper: " .. tostring(err))
		return nil
	end
	pcall(function() helper.Set_Hidden(true) end)
	UAWS.helper = helper
	UAW_Log("settings: gameplay options helper made")
	return helper
end

-- Asks here first, then the helper.
function UAWS_GP(action, value)
	local v = UAW_Gameplay_Do(action, value)
	if type(v) == "number" and v >= 0 then return v end
	local helper = UAWS_Helper()
	if not helper then return nil end
	local ok, r = pcall(function() return helper.UAW_Gameplay(action, value) end)
	if ok and type(r) == "number" and r >= 0 then return r end
	if not ok then UAW_LogOnce("settings helper: " .. tostring(r)) end
	return nil
end

function UAWS_ScrollSteps()
	return UAWS_GP("steps") or 10
end

function UAWS_ScrollSpeed()
	return UAWS_GP("get")
end

function UAWS_SetScrollSpeed(step)
	local max = UAWS_ScrollSteps()
	if step < 0 then step = 0 end
	if step > max then step = max end
	return UAWS_GP("set", step) ~= nil
end

-- The camera only scrolls by the edge of the screen when the game's edge scrolling is on: the mod
-- uses it for Left / Right when the game has no scroll keys for them.
function UAWS_EnsureEdgeScroll()
	if UAWS_GP("edge") == 0 and UAWS_GP("edge_on") then UAW_Log("edge scrolling turned on (the arrow keys use it)") end
end

-- Once: about 15 percent faster than the speed found (at least one step).
function UAWS_FirstRun()
	if UAWS.first_done then return end
	UAWS.first_done = true
	if UAWS_Get("scroll_raised", 0) >= 1 then return end
	local cur = UAWS_ScrollSpeed()
	if not cur then return end
	local max = UAWS_ScrollSteps()
	local target = UAW_Floor(cur * 1.15 + 0.5)
	if target <= cur then target = cur + 1 end
	if target > max then target = max end
	if target ~= cur and UAWS_SetScrollSpeed(target) then
		UAW_Log("scroll speed raised from " .. cur .. " to " .. target .. " of " .. max)
	end
	UAWS_Set("scroll_raised", 1)
end

-- ------------------------------------------------------------------ the menu
function UAWS_ArrowsRotate()
	return UAWS_Get("arrows_rotate", 0) >= 1
end

-- [ left click, ] right click (done in the DLL, which reads the same setting; on unless 0).
function UAWS_BracketClicks()
	return UAWS_Get("bracket_clicks", 1) ~= 0
end

local function bracket_text(on)
	if on then return "on, left bracket is left click, right bracket is right click" end
	return "off, the bracket keys go to the game"
end

function UAWS_Describe(i)
	local e = UAWS.items[i]
	if not e then return "" end
	local s
	if e.kind == "scroll" then
		local cur = UAWS_ScrollSpeed()
		local max = UAWS_ScrollSteps()
		if cur then s = "Scroll speed, " .. cur .. " of " .. max .. ". Left and Right change it"
		else s = "Scroll speed, not available here" end
	elseif e.kind == "arrows" then
		s = "Left and Right arrows, " .. (UAWS_ArrowsRotate() and "rotate the camera" or "scroll the camera") .. ". Enter changes it"
	elseif e.kind == "brackets" then
		s = "Bracket keys as mouse buttons, " .. bracket_text(UAWS_BracketClicks()) .. ". Enter changes it"
	end
	return s .. ", " .. i .. " of " .. table.getn(UAWS.items)
end

-- In a battle the command bar's keys (UAWB_SetKeys); in the menus the screen's own (UAW_Focus on
-- the item you are on puts them back). UAW_SetSwallow adds the settings' keys while they are open.
local function in_battle()
	return UAWB_IsCommandBar and UAWB_IsCommandBar()
end

local function refresh_keys()
	if in_battle() then
		UAWB_SetKeys()
	else
		UAW.swallowing = nil
		local it = UAW.items and UAW.items[UAW.index]
		if it and UAW_Focus then UAW_Focus(it) else UAW_SetSwallow("") end
	end
end

function UAWS_Open()
	if in_battle() then
		if UAWO and UAWO.open then UAWO_Close() end
		if UAWB.open then UAWB_Close() end
		if UAWR and UAWR.open then UAWR_Close() end
	end
	UAWS.items = {{kind = "scroll"}, {kind = "arrows"}, {kind = "brackets"}}
	UAWS.index = 1
	UAWS.open = true
	refresh_keys()
	UAW_Say("UAW Access settings. " .. UAWS_Describe(1))
end

function UAWS_Close(message)
	UAWS.open = false
	refresh_keys()
	if message then
		-- In the menus, say where you are again.
		local it = (not in_battle()) and UAW.items and UAW.items[UAW.index]
		if it and UAW_Describe then
			UAW_Say(message .. ". " .. UAW_Describe(it, UAW.index, table.getn(UAW.items)))
		else
			UAW_Say(message)
		end
	end
end

function UAWS_Change(dir)
	local e = UAWS.items[UAWS.index]
	if not e then return end
	if e.kind == "scroll" then
		local cur = UAWS_ScrollSpeed()
		if not cur then UAW_Say("Scroll speed is not available here") return end
		local max = UAWS_ScrollSteps()
		local new = cur + dir
		if new < 0 or new > max then UAW_Say("Scroll speed, " .. cur .. " of " .. max .. ((dir > 0) and ", fastest" or ", slowest")) return end
		if UAWS_SetScrollSpeed(new) then
			local now = UAWS_ScrollSpeed() or new
			UAW_Say("Scroll speed, " .. now .. " of " .. max)
		else
			UAW_Say("Cannot change the scroll speed")
		end
	elseif e.kind == "arrows" then
		local rotate = not UAWS_ArrowsRotate()
		UAWS_Set("arrows_rotate", rotate and 1 or 0)
		UAWB.remap_check = 0  -- work the arrow keys out again now
		UAW_Say("Left and Right arrows, " .. (rotate and "rotate the camera" or "scroll the camera"))
	elseif e.kind == "brackets" then
		local on = not UAWS_BracketClicks()
		UAWS_Set("bracket_clicks", on and 1 or 0)
		UAW_Say("Bracket keys as mouse buttons, " .. bracket_text(on))
	end
end

-- Keys while the settings are open. Returns true when the key was the menu's.
function UAWS_Key(k)
	local vk = k % 256
	local n = table.getn(UAWS.items)
	if vk == UAW_VK.DOWN then UAWS.index = UAWS.index + 1
	elseif vk == UAW_VK.UP then UAWS.index = UAWS.index - 1
	elseif vk == UAW_VK.HOME then UAWS.index = 1
	elseif vk == UAW_VK.END then UAWS.index = n
	elseif vk == UAW_VK.RIGHT then UAWS_Change(1) return true
	elseif vk == UAW_VK.LEFT then UAWS_Change(-1) return true
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then UAWS_Change(1) return true
	elseif vk == UAW_VK.ESC or vk == UAW_VK.F1 then UAWS_Close("Settings closed") return true
	else
		-- Anything else (Z, R, the scanner) closes the settings and goes on as usual.
		UAWS_Close()
		return false
	end
	if UAWS.index < 1 then UAWS.index = n end
	if UAWS.index > n then UAWS.index = 1 end
	UAW_Say(UAWS_Describe(UAWS.index))
	return true
end

function UAWS_Keys()
	return UAW_VK.UP .. "," .. UAW_VK.DOWN .. "," .. UAW_VK.LEFT .. "," .. UAW_VK.RIGHT .. "," .. UAW_VK.HOME .. "," ..
		UAW_VK.END .. "," .. UAW_VK.ENTER .. "," .. UAW_VK.SPACE .. "," .. UAW_VK.ESC .. "," .. UAW_VK.F1
end
