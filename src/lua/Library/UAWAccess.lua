LUA_PREP = true
-- UAW Access: reads the game's menus and dialogs aloud and lets them be driven from the keyboard.
--
-- Each GUI scene that should be readable (the main menu, every dialog) ends with
--     require("UAWAccess")
--     UAW_Hook_Scene()
-- which wraps the scene's On_Init and On_Update. Every scene runs its own copy of this code in its
-- own Lua state; the one that is showing with no dialog open over it is "active": it takes the keys
-- and speaks. Its controls come from this.Get_All_Children(), in screen order.
--
-- Speech, keys and mouse go through version.dll: package.loadlib("uaw:<verb>:<text>", "").

require("UAWHandlers")

UAW = {}
UAW.frame = 0
UAW.kinds = {}          -- fully qualified name -> kind, worked out once per element
UAW.memory = {}         -- context key -> fully qualified name of the item last on
UAW.items = {}
UAW.texts = {}
UAW.index = 0
UAW.context = nil
UAW.active = false

UAW_VK = {BACK = 8, TAB = 9, ENTER = 13, ESC = 27, SPACE = 32, PGUP = 33, PGDN = 34, END = 35, HOME = 36,
	LEFT = 37, UP = 38, RIGHT = 39, DOWN = 40, F1 = 112, F2 = 113, F3 = 114, F4 = 115, F5 = 116, F11 = 122, F12 = 123}

-- Names of the main menu's button panels, as the player knows them.
UAW_PANEL_TITLES = {
	Main_Menu_Buttons = "Main menu", Campaign_Buttons = "Campaign", Skirmish_Buttons = "Skirmish battles",
	Multiplayer_Buttons = "Live", Quick_Match_Buttons = "Quick match", Tutorial_Buttons = "Tutorials",
	Option_Buttons = "Options", Debug_Buttons = "Debug",
}
-- Screens named by their script (the in-match pause menu and the Options it opens).
UAW_SCRIPT_TITLES = {Game_Options_Dialog = "Game paused", Options_Dialog = "Options"}

-------------------------------------------------------------------------------- the game's Lua has no math library

function UAW_Abs(x) if x < 0 then return -x end return x end
function UAW_Min(a, b) if a < b then return a end return b end
function UAW_Max(a, b) if a > b then return a end return b end
function UAW_Floor(x) return x - x % 1 end

-------------------------------------------------------------------------------- DLL bridge

function UAW_Cmd(verb, s)
	if not package or not package.loadlib then return nil end
	local ok, r = pcall(package.loadlib, "uaw:" .. verb .. ":" .. tostring(s or ""), "")
	if ok then return r end
	return nil
end

function UAW_Say(s) UAW_Cmd("say", s) end
function UAW_SayQ(s) UAW_Cmd("sayq", s) end
function UAW_Log(s) UAW_Cmd("log", s) end
-- Errors that repeat every frame: the first 5 times, then every 300th ("(seen 600 times)").
UAW_LOGGED = {}
function UAW_LogOnce(s)
	local n = (UAW_LOGGED[s] or 0) + 1
	UAW_LOGGED[s] = n
	if n <= 5 then UAW_Log(s)
	elseif n % 300 == 0 then UAW_Log(s .. " (seen " .. n .. " times)") end
end

-------------------------------------------------------------------------------- safe access to GUI objects

-- GUI methods must be called right where they are looked up (o.Method(...)), so wrap the whole call.
function UAW_Call(o, m, ...)
	if o == nil then return nil end
	local args = {...}
	local n = select("#", ...)
	local ok, r1, r2, r3, r4 = pcall(function() return o[m](unpack(args, 1, n)) end)
	if ok then return r1, r2, r3, r4 end
	return nil
end

function UAW_Has(o, m)
	if o == nil then return false end
	local ok, v = pcall(function() return o[m] end)
	return ok and v ~= nil
end

function UAW_Child(o, name)
	if o == nil then return nil end
	local ok, v = pcall(function() return o[name] end)
	if ok then return v end
	return nil
end

function UAW_Split(s, sep)
	local parts = {}
	for p in string.gmatch(s, "[^" .. sep .. "]+") do table.insert(parts, p) end
	return parts
end

function UAW_StartsWith(s, prefix)
	return string.sub(s, 1, string.len(prefix)) == prefix
end

function UAW_Pretty(name)
	local s = tostring(name or "")
	s = string.gsub(s, "^Button_", "")
	s = string.gsub(s, "^Checkbox_", "")
	s = string.gsub(s, "^List_Box_", "")
	s = string.gsub(s, "_Dialog$", "")
	s = string.gsub(s, "_DialogBox$", "")
	s = string.gsub(s, "_", " ")
	return s
end

-- Game text comes back as an engine string object; make it a Lua string without padding.
function UAW_Text(o)
	local t = UAW_Call(o, "Get_Text")
	if t == nil then return "" end
	t = tostring(t)
	t = string.gsub(t, "^%s+", "")
	t = string.gsub(t, "%s+$", "")
	return t
end

-- What an element is, from the methods it answers to and its name.
function UAW_Kind(o, fqn)
	local k = UAW.kinds[fqn]
	if k then return k end
	local name = UAW_Call(o, "Get_Name") or ""
	-- Check boxes are small embedded scenes (Custom_Checkbox) answering Is_Checked; test them first.
	if UAW_Has(o, "Set_Checked") or UAW_Has(o, "Is_Checked") then k = "checkbox"
	elseif UAW_Has(o, "Is_Modal_Scene") then k = "scene"
	elseif UAW_Has(o, "Get_Selected_Row_Index") then k = "list"
	elseif UAW_Has(o, "Get_Selected_Index") then k = "combo"
	elseif UAW_Has(o, "Get_Slider_Bar_Position") or UAW_Has(o, "Set_Slider_Bar_Position") then k = "slider"
	elseif UAW_Has(o, "Get_Text") and UAW_Has(o, "Set_Font") then
		if UAW_Has(o, "Set_Edit_Text") or string.find(name, "Edit") then k = "edit" else k = "text" end
	-- "Button_Back", "Play_Button", and in the pause menu "ResumeGameButton".
	elseif string.find(name, "^Button") or string.find(name, "Button$") then k = "button"
	else k = "other" end
	UAW.kinds[fqn] = k
	return k
end

function UAW_IsItemKind(k)
	return k == "button" or k == "checkbox" or k == "list" or k == "combo" or k == "slider" or k == "edit"
end

-------------------------------------------------------------------------------- visibility

-- An element shows only if it and every parent up to the scene are not hidden.
function UAW_Visible(o, fqn, hidden_cache)
	if UAW_Call(o, "Get_Hidden") then return false end
	local parts = UAW_Split(fqn, ".")
	local cur = UAW.scene
	local path = parts[1]
	for i = 2, table.getn(parts) - 1 do
		path = path .. "." .. parts[i]
		cur = UAW_Child(cur, parts[i])
		if cur == nil then return true end
		local h = hidden_cache[path]
		if h == nil then
			h = UAW_Call(cur, "Get_Hidden") and true or false
			hidden_cache[path] = h
		end
		if h then return false end
	end
	return true
end

function UAW_Center(o)
	local x, y, w, h = UAW_Call(o, "Get_World_Bounds")
	if x == nil then return nil end
	return x + w / 2, y + h / 2, w, h
end

-------------------------------------------------------------------------------- the scene's own change handlers

-- Lists, combo boxes and sliders tell their dialog about a change through events the game raises
-- itself (a script cannot raise them). UAWHandlers.lua, made from the game's scripts, says which
-- function the dialog runs for each control; run it after changing the control.
function UAW_RunHandler(event, it)
	local scene_handlers = UAW_HANDLERS and UAW_SCRIPT and UAW_HANDLERS[UAW_SCRIPT]
	if not scene_handlers then return false end
	local path = string.gsub(it.fqn, "^[^%.]+%.", "")
	local name = scene_handlers[event .. "|" .. path]
	local fn = name and _G[name]
	if type(fn) ~= "function" then return false end
	local ok, err = pcall(fn, event, it.obj)
	if not ok then UAW_LogOnce("handler " .. name .. ": " .. tostring(err)) end
	return ok
end

-------------------------------------------------------------------------------- sliders and lists

-- A slider bar (Slider_Bar_X with Down_Button, Slider_Button, Up_Button) is one item.
function UAW_GroupSliders(items)
	local sliders, rest = {}, {}
	for _, it in ipairs(items) do
		local parts = UAW_Split(it.fqn, ".")
		local parent = parts[table.getn(parts) - 1] or ""
		local nm = it.name
		if string.find(parent, "Slider") and (nm == "Up_Button" or nm == "Down_Button" or nm == "Slider_Button") then
			local pf = string.sub(it.fqn, 1, string.len(it.fqn) - string.len(nm) - 1)
			local s = sliders[pf]
			if not s then
				s = {fqn = pf, kind = "slider", name = parent, parts = {}}
				sliders[pf] = s
				table.insert(rest, s)
			end
			s.parts[nm] = it
		else
			table.insert(rest, it)
		end
	end
	for _, s in pairs(sliders) do
		local d, u, k = s.parts.Down_Button, s.parts.Up_Button, s.parts.Slider_Button
		local any = k or d or u
		s.obj = any.obj
		s.focus_obj = any.obj
		s.left = (d or any).x - (d or any).w / 2
		s.right = (u or any).x + (u or any).w / 2
		s.x = (s.left + s.right) / 2
		s.y = any.y
		s.w = s.right - s.left
		s.h = any.h
		s.down, s.up = d, u
		s.bar = UAW_ObjectAt(s.fqn)
	end
	return rest
end

-- The GUI object at a fully qualified name, found from this scene.
function UAW_ObjectAt(fqn)
	local parts = UAW_Split(fqn, ".")
	local cur = UAW.scene
	for i = 2, table.getn(parts) do
		cur = UAW_Child(cur, parts[i])
		if cur == nil then return nil end
	end
	return cur
end

-- The nearest unused text on the item's row, to its left (side -1) or right (side 1).
function UAW_NearestText(texts, used, it, side)
	local best, best_d = nil, 0.5
	local edge = (side < 0) and (it.left or (it.x - it.w / 2)) or (it.right or (it.x + it.w / 2))
	for _, t in ipairs(texts) do
		if not used[t] and UAW_Abs(t.y - it.y) < UAW_Max(it.h, t.h) * 0.75 then
			local d = (t.x - edge) * side
			if d > -0.02 and d < best_d then best, best_d = t, d end
		end
	end
	return best
end

-- Unused texts on the item's row on one side, nearest first.
function UAW_TextsOnRow(texts, used, it, side)
	local found = {}
	local edge = (side < 0) and (it.left or (it.x - it.w / 2)) or (it.right or (it.x + it.w / 2))
	for _, t in ipairs(texts) do
		if not used[t] and UAW_Abs(t.y - it.y) < UAW_Max(it.h, t.h) * 0.75 then
			local d = (t.x - edge) * side
			if d > -0.02 and d < 0.6 then table.insert(found, {t = t, d = d}) end
		end
	end
	table.sort(found, function(a, b) return a.d < b.d end)
	local out = {}
	for _, f in ipairs(found) do table.insert(out, f.t) end
	return out
end

-- Where a slider's knob sits along its bar, in percent.
function UAW_SliderPercent(it)
	local k, d, u = it.parts.Slider_Button, it.parts.Down_Button, it.parts.Up_Button
	if not (k and d and u) then return nil end
	local kx = UAW_Center(k.obj)
	if not kx then return nil end
	local lo = d.x + d.w / 2 + k.w / 2
	local hi = u.x - u.w / 2 - k.w / 2
	if hi <= lo then return nil end
	local p = (kx - lo) / (hi - lo) * 100
	if p < 0 then p = 0 end
	if p > 100 then p = 100 end
	return UAW_Floor(p + 0.5)
end

-- The caption just above an item (a list's heading).
function UAW_TextAbove(texts, used, it)
	local best, best_d = nil, 0.1
	local top = it.y - it.h / 2
	for _, t in ipairs(texts) do
		if not used[t] and t.y < top and UAW_Abs(t.x - it.x) < it.w / 2 + 0.05 then
			local d = top - t.y
			if d < best_d then best, best_d = t, d end
		end
	end
	if best then return best end
	return UAW_NearestText(texts, used, it, -1)
end

-- A list's columns are wide strings the scene's own script made (RESOLUTION = Create_Wide_String(...)).
-- The game's Get_Text_Data must never be asked for a cell the script did not fill in: for a column the
-- list has but that row lacks, it does not notice the cell is missing and reads leftover memory, which
-- gives garbage or crashes the game (the Save Game screen's "Empty slot" row has no TIMESTAMP: saving
-- crashed, 2026-11-15). Asking for a column the list does not have at all is safe (an error message).
-- So each screen's columns are listed here from its script, in reading order; a column that only some
-- rows have says which (ok(row)), or is left out. The first column must be in every row.
local function g(name)
	local ok, v = pcall(function() return _G[name] end)
	if ok then return v end
	return nil
end

-- Save Game: row 0 is "Empty slot" (only SAVE_GAME) when there is a free slot, and always for replays.
local function save_row_has_time(row)
	if row ~= 0 then return true end
	if g("Mode") ~= nil and g("Mode") == g("SAVE_LOAD_MODE_REPLAY") then return false end
	local empty = g("Empty_Slot")
	return empty ~= nil and empty == -1
end

local function never() return false end

UAW_LIST_RULES = {
	Save_Game_Dialog = {{"SAVE_GAME"}, {"TIMESTAMP", save_row_has_time}},
	Load_Game_Dialog = {{"SAVE_GAME"}, {"TIMESTAMP"}},
	-- Command rows have both; the strategic view's one "coming soon" row only the description.
	Keyboard_Configuration_Scene = {{"UI_COMPONENT_DESCRIPTION"},
		{"KEY_MAPPING", function() return g("CurrentDisplay") ~= "Strategic_Interface" end}},
	Video_Options_Dialog = {{"RESOLUTION"}},
	Scenario_Setup_Dialog = {{"SCENARIO"}},
	Disconnect_Dialog = {{"MESSAGE"}},
	Live_Profile_Game_Dialog = {{"CHAT_LIST_COLUMN"}},
	-- FACTION is only text when the faction is not known (otherwise a picture).
	Leaderboard_Dialog = {{"NAME"}, {"RANK"}, {"WINS"}, {"LOSSES"}, {"FACTION", never}},
	-- PLATFORM is text only for AI players (a picture for people).
	Player_List_Dialog = {{"PLAYER_NAME"}, {"TEAM"}, {"FACTION"}, {"CREDITS"}, {"PING"}, {"FPS"}, {"PLATFORM", never}},
	-- Team rows have the name and victory / defeat, player rows the name and the numbers; the mod reads
	-- the results from the game's own data instead (UAWBattleEnd.lua).
	Simple_Battle_End_Dialog = {{"PLAYER_NAME"}, {"PLAYER_FACTION", never}},
	Advanced_Battle_End_Dialog = {{"PLAYER_NAME"}, {"PLAYER_FACTION", never}},
	Post_Campaign_Scene = {{"UNITS_DESTROYED"}, {"BUILDINGS_DESTROYED"}, {"HEROES_DESTROYED"}, {"RESOURCES_COLLECTED"}},
}

-- {col = <wide string>, ok = <function(row) or nil>} for each column; empty when the screen has no
-- rule (then its lists are not read: better silent than a crash).
UAW_LIST_COLUMNS = {}
function UAW_ListColumns(it)
	local cols = UAW_LIST_COLUMNS[it.fqn]
	if cols then return cols end
	cols = {}
	local rules = UAW_LIST_RULES[UAW_SCRIPT or ""]
	for _, r in ipairs(rules or {}) do
		local v = g(r[1])
		if v ~= nil and (r[2] ~= never) then table.insert(cols, {col = v, ok = r[2]}) end
	end
	UAW_LIST_COLUMNS[it.fqn] = cols
	UAW_Log("list " .. it.fqn .. " columns: " .. table.getn(cols) .. (rules and "" or " (no rule for " .. tostring(UAW_SCRIPT) .. ")"))
	return cols
end

-- One cell, only if this row has it.
function UAW_ListCell(it, c, row)
	if c.ok then
		local okp, has = pcall(c.ok, row)
		if not okp or not has then return nil end
	end
	local ok, t = pcall(function() return it.obj.Get_Text_Data(c.col, row) end)
	if ok then return t end
	return nil
end

function UAW_ListRowText(it, row)
	local parts = {}
	for _, c in ipairs(UAW_ListColumns(it)) do
		local t = UAW_ListCell(it, c, row)
		if t ~= nil then
			t = tostring(t)
			if t ~= "" then table.insert(parts, t) end
		end
	end
	return table.concat(parts, ", ")
end

function UAW_ListCount(it)
	if table.getn(UAW_ListColumns(it)) == 0 then return 0 end
	local n = 0
	while n < 500 and UAW_ListRowText(it, n) ~= "" do n = n + 1 end
	return n
end

-------------------------------------------------------------------------------- building the item list

function UAW_SortByScreen(list)
	table.sort(list, function(a, b)
		if UAW_Abs(a.y - b.y) > UAW_Min(a.h, b.h) * 0.5 then return a.y < b.y end
		return a.x < b.x
	end)
end

-- This scene's controls (in screen order) and its visible text. Also reports whether a dialog
-- (another scene embedded in this one) is showing over it.
function UAW_Build(scene)
	local hidden_cache = {}
	local kids = UAW_Call(scene, "Get_All_Children") or {}
	local items, texts = {}, {}
	local covered = false
	UAW.subscenes = {}
	for _, c in pairs(kids) do
		local fqn = UAW_Call(c, "Get_Fully_Qualified_Name")
		if fqn then
			local k = UAW_Kind(c, fqn)
			if k == "scene" then
				-- A dialog open over this screen: a visible, modal embedded scene.
				if UAW_Visible(c, fqn, hidden_cache) and UAW_Call(c, "Is_Modal_Scene") then
					covered = true
					table.insert(UAW.subscenes, c)
				end
			elseif (UAW_IsItemKind(k) or k == "text") and UAW_Visible(c, fqn, hidden_cache) then
				local x, y, w, h = UAW_Center(c)
				if x then
					local e = {obj = c, fqn = fqn, kind = k, x = x, y = y, w = w, h = h, name = UAW_Call(c, "Get_Name")}
					if k == "text" then
						local t = UAW_Text(c)
						if t ~= "" and t ~= "[MISSING]" then e.text = t table.insert(texts, e) end
					else
						table.insert(items, e)
					end
				end
			end
		end
	end
	-- A combo box shows its value in Edit_Box.DisplayItem and steps with its own Previous / Next
	-- buttons; remember those parts before they are folded into the combo.
	local by_fqn = {}
	for _, it in ipairs(items) do by_fqn[it.fqn] = it end
	for _, t in ipairs(texts) do by_fqn[t.fqn] = t end
	for _, it in ipairs(items) do
		if it.kind == "combo" then
			it.prev = by_fqn[it.fqn .. ".Previous_Button"]
			it.next = by_fqn[it.fqn .. ".Next_Button"]
			it.display = by_fqn[it.fqn .. ".Edit_Box.DisplayItem"]
			-- The drop-down's rows, in order (their names end in _<row>).
			local rows = {}
			for _, t in ipairs(texts) do
				if UAW_StartsWith(t.fqn, it.fqn .. ".List_Box.") then
					local _, _, num = string.find(t.fqn, "_(%d+)$")
					if num then table.insert(rows, {n = tonumber(num), t = t}) end
				end
			end
			table.sort(rows, function(a, b) return a.n < b.n end)
			it.rows = {}
			for _, r in ipairs(rows) do table.insert(it.rows, r.t) end
			it.choices = table.getn(it.rows)
		end
	end
	-- An item inside another item (the parts of a button component) is part of it.
	local outer = {}
	for _, it in ipairs(items) do
		local inner = false
		for _, other in ipairs(items) do
			if other ~= it and UAW_StartsWith(it.fqn, other.fqn .. ".") then inner = true break end
		end
		if not inner then table.insert(outer, it) end
	end
	items = UAW_GroupSliders(outer)
	UAW_SortByScreen(items)
	UAW_SortByScreen(texts)
	-- Labels: text inside the item; otherwise the nearest free text on the same row.
	local used = {}
	for _, it in ipairs(items) do
		local parts = {}
		for _, t in ipairs(texts) do
			if UAW_StartsWith(t.fqn, it.fqn .. ".") then
				used[t] = true
				if it.kind ~= "list" and it.kind ~= "combo" then table.insert(parts, t.text) end
			end
		end
		it.inner_label = table.getn(parts) > 0
		it.label = table.concat(parts, " ")
	end
	for _, it in ipairs(items) do
		if it.kind == "slider" then
			-- "Anti-Aliasing [bar] 8x": name on the left, value on the right.
			-- "Shader Detail Low [bar] High": name, then the ends of the scale; the value is the knob.
			local lefts = UAW_TextsOnRow(texts, used, it, -1)
			local right = UAW_NearestText(texts, used, it, 1)
			local caption = lefts[table.getn(lefts)]
			it.label = caption and caption.text or UAW_Pretty(string.gsub(it.name, "^Slider_Bar_", ""))
			for _, t in ipairs(lefts) do used[t] = true end
			if right then used[right] = true end
			if table.getn(lefts) >= 2 then
				it.range = lefts[1].text .. " to " .. (right and right.text or "")
			elseif right then
				it.value_obj = right.obj
			end
		elseif it.kind == "list" then
			local above = UAW_TextAbove(texts, used, it)
			if above then it.label = above.text used[above] = true else it.label = UAW_Pretty(it.name) end
		elseif it.kind == "combo" then
			local left = UAW_NearestText(texts, used, it, -1)
			if left then it.label = left.text used[left] = true else it.label = UAW_Pretty(string.gsub(it.name, "^Combo_", "")) end
		end
	end
	for _, it in ipairs(items) do
		if not it.inner_label and it.kind ~= "slider" and it.kind ~= "list" and it.kind ~= "combo" then
			local best, best_d = nil, 10
			for _, t in ipairs(texts) do
				if not used[t] and UAW_Abs(t.y - it.y) < UAW_Max(it.h, t.h) * 0.75 then
					local d = UAW_Abs(t.x - it.x)
					if d < best_d and d < 0.45 then best, best_d = t, d end
				end
			end
			if best then it.label = best.text used[best] = true else it.label = UAW_Pretty(it.name) end
		end
	end
	-- Screens with an adapter (Skirmish setup's player seats) add items of their own.
	if UAW_Scene_Items then
		local ok, extra = pcall(UAW_Scene_Items)
		if ok and type(extra) == "table" then
			for _, e in ipairs(extra) do table.insert(items, e) end
			UAW_SortByScreen(items)
		elseif not ok then
			UAW_LogOnce("scene items: " .. tostring(extra))
		end
	end
	-- Text that labels nothing: headings, messages, descriptions.
	UAW.free_texts = {}
	for _, t in ipairs(texts) do
		if not used[t] then table.insert(UAW.free_texts, t.text) end
	end
	return items, texts, covered
end

-------------------------------------------------------------------------------- describing

function UAW_Value(it)
	if it.value_fn then
		local ok, v = pcall(it.value_fn)
		if ok then return tostring(v) end
		return ""
	end
	if it.kind == "checkbox" then
		local c = UAW_Call(it.obj, "Is_Checked")
		if c == nil then return "check box" end
		return c and "check box, checked" or "check box, not checked"
	elseif it.kind == "list" then
		local row = UAW_Call(it.obj, "Get_Selected_Row_Index")
		if row and row >= 0 then
			local t = UAW_ListRowText(it, row)
			if t ~= "" then return "list, " .. t end
		end
		return "list"
	elseif it.kind == "combo" then
		local v = it.display and UAW_ChoiceText(it, UAW_Text(it.display.obj)) or ""
		local s = (v ~= "" and (v .. ", ") or "") .. "combo box"
		local i = UAW_Call(it.obj, "Get_Selected_Index")
		if i and i >= 0 and it.choices and it.choices > 0 then s = s .. ", " .. (i + 1) .. " of " .. it.choices end
		return s
	elseif it.kind == "slider" then
		if it.value_obj then return UAW_Text(it.value_obj) .. ", slider" end
		local p = UAW_SliderPercent(it)
		if p then
			if it.range then return p .. " percent, slider, " .. it.range end
			return p .. " percent, slider"
		end
		return "slider"
	elseif it.kind == "edit" then
		return "edit, " .. UAW_Text(it.obj)
	end
	return "button"
end

function UAW_Describe(it, i, n)
	local v = UAW_Value(it)
	local s = it.label
	if v ~= "" then s = s .. ", " .. v end
	if UAW_Call(it.obj, "Is_Enabled") == false then s = s .. ", unavailable" end
	return s .. ", " .. i .. " of " .. n
end

function UAW_Title(items)
	if UAW_Scene_Title then
		local ok, t = pcall(UAW_Scene_Title)
		if ok and t then return t end
	end
	local first = items[1]
	if first then
		local parts = UAW_Split(first.fqn, ".")
		local panel = parts[table.getn(parts) - 1]
		if UAW_PANEL_TITLES[panel] then return UAW_PANEL_TITLES[panel] end
	end
	if UAW_SCRIPT_TITLES[UAW_SCRIPT] then return UAW_SCRIPT_TITLES[UAW_SCRIPT] end
	return UAW_Pretty(UAW_Call(UAW.scene, "Get_Name") or "")
end

-------------------------------------------------------------------------------- moving

-- Keys the game must not see right now (it would press whatever had its key focus before).
function UAW_SetSwallow(s)
	-- In the front-end menus Home also means "first item" and must not reach XLiveLessNess (its Guide
	-- key opens a window that collapses the fullscreen game). In a match Home stays the game's.
	if not UAW.in_match or UAW_MATCH_MENUS[UAW_SCRIPT] then
		if s ~= "" then s = s .. "," end
		s = s .. UAW_VK.HOME
	end
	-- The mod's settings (F1), while open, keep their keys from the game in any screen.
	if UAWS and UAWS.open and UAWS_Keys then
		if s ~= "" then s = s .. "," end
		s = s .. UAWS_Keys()
	end
	if UAW.swallowing == s then return end
	UAW.swallowing = s
	UAW_Cmd("swallow", s)
end

-- Buttons take the game's key focus, and the game's own Enter presses them. Other controls do not
-- take it, so the mod keeps Enter and Space from the game there and handles them itself.
function UAW_Focus(it)
	if not it then return end
	UAW_Call(it.focus_obj or it.obj, "Set_Key_Focus")
	if not UAW.pick then
		if it.kind == "button" then UAW_SetSwallow("") else UAW_SetSwallow(UAW_VK.ENTER .. "," .. UAW_VK.SPACE) end
	end
end

function UAW_ClickPart(part)
	if part then UAW_Cmd("click", string.format("%.4f,%.4f", part.x, part.y)) end
end

-- Left / Right: step a slider with its own arrow buttons, or move a list's selection.
function UAW_Adjust(dir)
	local it = UAW.items[UAW.index]
	if not it then return end
	if it.adjust then it.adjust(dir) return end
	if it.kind == "slider" then
		-- Step it and run the dialog's handler; without one, press the bar's own arrow.
		local step = it.bar and UAW_Call(it.bar, "Get_Current_Step_Index")
		if step then
			UAW_Call(it.bar, "Set_Current_Step_Index", step + dir)
			if UAW_RunHandler("Slider_Bar_Value_Changed", {fqn = it.fqn, obj = it.bar}) then
				UAW.recheck = UAW.frame + 3
				return
			end
		end
		UAW_ClickPart(dir < 0 and it.down or it.up)
		UAW.recheck = UAW.frame + 8
	elseif it.kind == "combo" then
		local n = it.choices or 0
		if n == 0 then UAW_Say("No choices") return end
		local row = (UAW_Call(it.obj, "Get_Selected_Index") or 0) + dir
		if row < 0 then row = 0 end
		if row > n - 1 then row = n - 1 end
		UAW_ComboChoose(it, row)
	elseif it.kind == "list" then
		UAW_ListStep(it, dir)
	end
end

-------------------------------------------------------------------------------- combo boxes

-- How a combo box choice is said: map names carry their player count, "Appalachia (2)".
function UAW_ChoiceText(it, text)
	if it.name == "Combo_Map" then
		text = string.gsub(text, "%s*%((%d+)%)$", ", %1 players")
	end
	return text
end

-- Choose a combo box row the way the player does: open the drop-down with its arrow, then click
-- the row once it shows.
function UAW_ComboChoose(it, row)
	local t = it.rows and it.rows[row + 1]
	if not t then return end
	if row == UAW_Call(it.obj, "Get_Selected_Index") then UAW_Say(UAW_ChoiceText(it, t.text) .. ", " .. (row + 1) .. " of " .. it.choices) return end
	-- Set it and run the dialog's own handler (dialogs without one read the box when you accept).
	UAW_Call(it.obj, "Set_Selected_Index", row)
	if UAW_Call(it.obj, "Get_Selected_Index") == row then
		UAW_RunHandler("List_Selected_Index_Changed", it)
		UAW.recheck = UAW.frame + 3
		return
	end
	local opener = it.next or it.display
	if not opener then UAW_Say("Cannot open this box") return end
	UAW_ClickPart(opener)
	UAW.combo_click = {at = UAW.frame + 12, row_obj = t.obj, item = it}
	UAW.recheck = UAW.frame + 24
end

function UAW_ComboOpen(it)
	local n = it.choices or 0
	if n == 0 then UAW_Say(it.label .. ", no choices") return end
	local row = UAW_Call(it.obj, "Get_Selected_Index") or 0
	if row < 0 then row = 0 end
	UAW.pick = {item = it, n = n, original = row, row = row, combo = true}
	UAW_SetSwallow(UAW_VK.ESC .. "," .. UAW_VK.ENTER .. "," .. UAW_VK.SPACE)
	UAW_Say(it.label .. ", " .. n .. " choices. " .. UAW_ChoiceText(it, it.rows[row + 1].text) .. ", " .. (row + 1) .. " of " .. n)
end

-------------------------------------------------------------------------------- picking from a list

-- Show a row as selected (the list scrolls to it). The dialog itself only learns of a choice from
-- the game's own List_Selected_Index_Changed, which a click raises; see UAW_ListCommit.
function UAW_ListSelect(it, row)
	if UAW_Call(it.obj, "Get_Selected_Row_Index") == row then return end
	UAW_Call(it.obj, "Set_Selected_Row_Index", row)
end

-- Tell the dialog about the selected row: run its own handler, or else click the row on screen.
function UAW_ListCommit(it)
	if UAW_RunHandler("List_Selected_Index_Changed", it) then return true end
	local row = UAW_Call(it.obj, "Get_Selected_Row_Index")
	local cols = UAW_ListColumns(it)
	if not row or row < 0 or not cols[1] then return false end
	local want = UAW_ListCell(it, cols[1], row)
	if want == nil then return false end
	want = string.gsub(tostring(want), "^%s+", "")
	want = string.gsub(want, "%s+$", "")
	local hidden_cache = {}
	for _, c in pairs(UAW_Call(UAW.scene, "Get_All_Children") or {}) do
		local fqn = UAW_Call(c, "Get_Fully_Qualified_Name")
		if fqn and UAW_StartsWith(fqn, it.fqn .. ".") and not string.find(fqn, "Scroll") and UAW_Text(c) == want
			and UAW_Visible(c, fqn, hidden_cache) then
			local x, y = UAW_Center(c)
			if x then
				UAW_Cmd("click", string.format("%.4f,%.4f", x, y))
				return true
			end
		end
	end
	UAW_Log("list row not on screen: " .. want)
	return false
end

function UAW_ListSet(it, row, n)
	UAW_ListSelect(it, row)
	UAW_Say(UAW_ListRowText(it, row) .. ", " .. (row + 1) .. " of " .. n)
end

function UAW_ListStep(it, dir)
	local n = UAW_ListCount(it)
	if n == 0 then UAW_Say("empty") return end
	local row = UAW_Call(it.obj, "Get_Selected_Row_Index") or -1
	row = row + dir
	if row < 0 then row = 0 end
	if row > n - 1 then row = n - 1 end
	UAW_ListSet(it, row, n)
	UAW.commit_at = UAW.frame + 4
	UAW.commit_item = it
end

function UAW_ListOpen(it)
	local n = UAW_ListCount(it)
	if n == 0 then UAW_Say(it.label .. ", empty") return end
	local row = UAW_Call(it.obj, "Get_Selected_Row_Index") or -1
	UAW.pick = {item = it, n = n, original = row}
	UAW_SetSwallow(UAW_VK.ESC .. "," .. UAW_VK.ENTER .. "," .. UAW_VK.SPACE)
	if row < 0 then row = 0 UAW_ListSelect(it, 0) end
	UAW_Say(it.label .. ", " .. n .. " choices. " .. UAW_ListRowText(it, row) .. ", " .. (row + 1) .. " of " .. n)
end

function UAW_ListClose(keep)
	local p = UAW.pick
	UAW.pick = nil
	UAW_SetSwallow(UAW_VK.ENTER .. "," .. UAW_VK.SPACE)
	if not p then return end
	if p.combo then
		if keep then
			UAW_Say(UAW_ChoiceText(p.item, p.item.rows[p.row + 1].text) .. ", chosen")
			UAW_ComboChoose(p.item, p.row)
			UAW.recheck = nil
		else
			UAW_Say("Cancelled, " .. UAW_Value(p.item))
		end
		return
	end
	if keep then
		local row = UAW_Call(p.item.obj, "Get_Selected_Row_Index") or -1
		UAW_ListCommit(p.item)
		UAW_Say(UAW_ListRowText(p.item, row) .. ", chosen")
	else
		if p.original >= 0 then UAW_ListSelect(p.item, p.original) end
		UAW_Say("Cancelled, " .. UAW_Value(p.item))
	end
end

function UAW_PickKey(vk)
	local p = UAW.pick
	local row
	if p.combo then row = p.row else row = UAW_Call(p.item.obj, "Get_Selected_Row_Index") or 0 end
	local n = p.n
	if vk == UAW_VK.DOWN then row = row + 1
	elseif vk == UAW_VK.UP then row = row - 1
	elseif vk == UAW_VK.PGDN then row = row + 10
	elseif vk == UAW_VK.PGUP then row = row - 10
	elseif vk == UAW_VK.HOME then row = 0
	elseif vk == UAW_VK.END then row = n - 1
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then UAW_ListClose(true) return
	elseif vk == UAW_VK.ESC or vk == UAW_VK.BACK then UAW_ListClose(false) return
	elseif vk == UAW_VK.TAB then UAW_ListClose(true) return
	else return end
	if row < 0 then row = 0 end
	if row > n - 1 then row = n - 1 end
	if p.combo then
		p.row = row
		UAW_Say(UAW_ChoiceText(p.item, p.item.rows[row + 1].text) .. ", " .. (row + 1) .. " of " .. n)
	else
		UAW_ListSet(p.item, row, n)
	end
end

-- Rebuild the item list; speak the screen when it has changed (or when asked to).
function UAW_Refresh(scene, announce)
	local items, texts, covered = UAW_Build(scene)
	local names = {}
	for _, it in ipairs(items) do table.insert(names, it.fqn) end
	local key = table.concat(names, ",")
	local changed = key ~= UAW.context
	local old_fqn = UAW.items[UAW.index] and UAW.items[UAW.index].fqn
	-- A button appearing or going (Apply showing up) is the same screen as long as the item we are
	-- on is still there and most of the items are the same.
	local moved_to = nil
	if changed and UAW.context and old_fqn then
		local old = {}
		for _, it in ipairs(UAW.items) do old[it.fqn] = true end
		local same, still_there = 0, false
		for _, it in ipairs(items) do
			if old[it.fqn] then same = same + 1 end
			if it.fqn == old_fqn then still_there = true end
		end
		if same * 2 >= UAW_Max(table.getn(items), table.getn(UAW.items)) then
			UAW.context = key
			changed = false
			if not still_there then
				-- The item we were on went (a seat emptied): stay in its group, or nearby.
				local group = string.gsub(old_fqn, "%.[^%.]*$", "") .. "."
				local best = nil
				for i, it in ipairs(items) do
					if not best and UAW_StartsWith(it.fqn, group) then best = i end
				end
				if not best then best = UAW_Min(UAW.index, table.getn(items)) end
				if best and best > 0 then moved_to = items[best].fqn end
			end
		end
	end
	UAW.items, UAW.texts = items, texts
	local n = table.getn(items)
	if changed then
		if UAW.context and old_fqn then UAW.memory[UAW.context] = old_fqn end
		UAW.context = key
		UAW.index = 1
		local remembered = UAW.memory[key]
		for i, it in ipairs(items) do if it.fqn == remembered then UAW.index = i end end
		if n == 0 then UAW.index = 0 end
		UAW.title = UAW_Title(items)
		announce = true
	else
		local target = moved_to or old_fqn
		for i, it in ipairs(items) do if it.fqn == target then UAW.index = i end end
		if UAW.index > n then UAW.index = n end
		if moved_to and UAW.owner and items[UAW.index] then
			UAW_Focus(items[UAW.index])
			UAW_SayQ(UAW_Describe(items[UAW.index], UAW.index, n))
		end
	end
	-- A screen with a dialog over it stays quiet; the dialog speaks.
	-- So does one with a message box spawned over it (another scene owns the keys).
	if announce and not covered and UAW.owner then
		local intro = UAW_Intro(n)
		if n > 0 then
			-- Give the game its key focus a moment later: the Enter that opened this screen may still
			-- be on its way, and it must not press the first button here.
			UAW.focus_at = UAW.frame + 15
			UAW_Say(intro .. UAW_Describe(items[UAW.index], UAW.index, n))
		else
			UAW_Say(intro)
		end
	end
	return covered, announce and not covered and UAW.owner
end

-- What a screen says first: its name, and for a small dialog its message.
UAW_GENERIC_SCENES = {DialogBox = true, Yes_No_Ok_Dialog = true, Quit_DialogBox = true, Retry_Dialog = true,
	Revert_Video_DialogBox = true, KC_Confirm_Changes_Dialog = true, Countdown_Dialog = true, Disconnect_Dialog = true}
function UAW_Intro(n)
	local name = UAW_Call(UAW.scene, "Get_Name") or ""
	local parts = {}
	if not UAW_GENERIC_SCENES[name] then table.insert(parts, UAW.title) end
	if name ~= "Mainmenu" and n <= 4 then
		for _, t in ipairs(UAW.free_texts or {}) do table.insert(parts, t) end
	end
	local s = table.concat(parts, ". ")
	if s ~= "" then s = s .. ". " end
	return s
end

function UAW_Move(delta, absolute)
	local n = table.getn(UAW.items)
	if n == 0 then UAW_Say("No items") return end
	if absolute then UAW.index = absolute
	else
		UAW.index = UAW.index + delta
		if UAW.index < 1 then UAW.index = n end
		if UAW.index > n then UAW.index = 1 end
	end
	local it = UAW.items[UAW.index]
	UAW.focus_at = nil
	UAW_Focus(it)
	UAW_Say(UAW_Describe(it, UAW.index, n))
end

-- Enter goes to the game itself, which presses the item that has its key focus (set when we move).
-- Kinds the game does not press with Enter are clicked instead.
function UAW_Activate()
	local it = UAW.items[UAW.index]
	if not it then return end
	UAW_Log("activate " .. it.fqn .. " [" .. it.kind .. "]")
	if it.activate then
		local ok, err = pcall(it.activate)
		if not ok then UAW_Log("activate error: " .. tostring(err)) end
	elseif it.kind == "list" then
		UAW_ListOpen(it)
	elseif it.kind == "checkbox" then
		-- What Custom_Checkbox does when clicked: tell its dialog, which flips the setting.
		local scene = UAW.scene
		local ok = pcall(function() scene.Raise_Event_Immediate("Custom_Checkbox_Clicked", it.obj, nil) end)
		if not ok then UAW_Cmd("click", string.format("%.4f,%.4f", it.x, it.y)) end
		UAW.recheck = UAW.frame + 6
	elseif it.kind == "combo" then
		UAW_ComboOpen(it)
	elseif it.kind == "slider" then
		UAW_Say("Left and right arrows change it")
	end
end

-- Backspace: press the screen's Back button; where there is none, Escape (the game's own back / cancel).
function UAW_GoBack()
	for i, it in ipairs(UAW.items) do
		local label = string.lower(it.label or "")
		if it.kind == "button" and (label == "back" or it.name == "Button_Back" or string.find(it.name or "", "_Back$")) then
			UAW.index = i
			UAW.focus_at = nil
			UAW_Focus(it)
			UAW_Log("back: " .. it.fqn)
			UAW_Cmd("press", UAW_VK.ENTER)
			return
		end
	end
	UAW_Log("back: escape")
	UAW_Cmd("press", UAW_VK.ESC)
end

function UAW_Click()
	local it = UAW.items[UAW.index]
	if not it then return end
	UAW_Log("click " .. it.fqn)
	UAW_Cmd("click", string.format("%.4f,%.4f", it.x, it.y))
end

function UAW_ReadAll()
	local parts = {UAW.title or ""}
	for _, t in ipairs(UAW.texts or {}) do table.insert(parts, t.text) end
	UAW_Say(table.concat(parts, ". "))
end

-------------------------------------------------------------------------------- debugging

function UAW_Dump(scene)
	local hidden_cache = {}
	UAW_Log("==== dump " .. tostring(UAW_Call(scene, "Get_Fully_Qualified_Name")))
	for _, c in pairs(UAW_Call(scene, "Get_All_Children") or {}) do
		local fqn = UAW_Call(c, "Get_Fully_Qualified_Name") or "?"
		local vis = UAW_Visible(c, fqn, hidden_cache)
		if vis then
			local x, y, w, h = UAW_Call(c, "Get_World_Bounds")
			local line = fqn .. " kind=" .. UAW_Kind(c, fqn) .. " en=" .. tostring(UAW_Call(c, "Is_Enabled")) ..
				string.format(" b=%.3f,%.3f,%.3f,%.3f", x or -1, y or -1, w or -1, h or -1)
			if UAW_Has(c, "Get_Text") then line = line .. " text=" .. UAW_Text(c) end
			if UAW_Has(c, "Is_Checked") then line = line .. " checked=" .. tostring(UAW_Call(c, "Is_Checked")) end
			if UAW_Has(c, "Get_Selected_Row_Index") then line = line .. " row=" .. tostring(UAW_Call(c, "Get_Selected_Row_Index")) end
			UAW_Log(line)
		end
	end
	UAW_Log("==== items")
	for i, it in ipairs(UAW.items) do
		local sx, sy = UAW_Call(it.obj, "Get_Screen_Position")
		local bx, by, bw, bh = UAW_Call(it.obj, "Get_Bounds")
		UAW_Log(i .. ": " .. it.fqn .. " [" .. it.kind .. "] " .. it.label ..
			string.format(" world=%.3f,%.3f screenpos=%s,%s bounds=%s,%s,%s,%s", it.x, it.y, tostring(sx), tostring(sy),
				tostring(bx), tostring(by), tostring(bw), tostring(bh)))
	end
	local names = {}
	for k, v in pairs(_G) do
		if type(k) == "string" and (string.find(k, "Mouse") or string.find(k, "Cursor") or string.find(k, "Screen") or
			string.find(k, "Resolution") or string.find(k, "Aspect") or string.find(k, "Viewport")) then
			table.insert(names, k .. ":" .. type(v))
		end
	end
	UAW_Log("globals: " .. table.concat(names, " "))
	UAW_Say("Dumped to the log")
end

-------------------------------------------------------------------------------- keys and the frame loop

function UAW_HandleKey(scene, k)
	local vk = k % 256
	local shift = UAW_Floor(k / 256) % 2 == 1
	local ctrl = UAW_Floor(k / 512) % 2 == 1
	-- F1: the mod's settings (UAWSettings.lua), here in the menus as in a battle.
	if UAWS and UAWS.open and UAWS_Key then
		if UAWS_Key(k) then return end
	end
	if vk == UAW_VK.F1 and not shift and not ctrl and UAWS_Open and not UAW.pick then
		UAWS_Open()
		return
	end
	if UAW.pick then
		UAW_PickKey(vk)
		if UAW.pick or vk ~= UAW_VK.TAB then return end
	end
	if vk == UAW_VK.LEFT then
		UAW_Adjust(-1)
	elseif vk == UAW_VK.RIGHT then
		UAW_Adjust(1)
	elseif vk == UAW_VK.DOWN or (vk == UAW_VK.TAB and not shift) then
		UAW_Refresh(scene, false) UAW_Move(1)
	elseif vk == UAW_VK.UP or (vk == UAW_VK.TAB and shift) then
		UAW_Refresh(scene, false) UAW_Move(-1)
	elseif vk == UAW_VK.HOME then
		UAW_Refresh(scene, false) UAW_Move(0, 1)
	elseif vk == UAW_VK.END then
		UAW_Refresh(scene, false) UAW_Move(0, table.getn(UAW.items))
	elseif vk == UAW_VK.ENTER or vk == UAW_VK.SPACE then
		UAW_Activate()
	elseif vk == UAW_VK.BACK then
		UAW_Refresh(scene, false) UAW_GoBack()
	elseif vk == UAW_VK.F5 then
		UAW_Click()
	elseif vk == UAW_VK.F3 then
		UAW_Refresh(scene, true)
	elseif vk == UAW_VK.F2 then
		UAW_Refresh(scene, false) UAW_ReadAll()
	elseif vk == UAW_VK.F12 and ctrl then
		UAW_Dump(scene)
	end
end

function UAW_Init(scene)
	UAW.scene = scene
	local fqn = UAW_Call(scene, "Get_Fully_Qualified_Name") or ""
	UAW.depth = 1
	UAW.id = string.gsub(fqn .. "#" .. tostring({}), "[^%w_#.]", "")
	UAW_Log("scene started: " .. fqn)
end

-- Scenes the game does not update every frame (most dialogs) are driven by ticks from the scene
-- they are embedded in.
function UAW_On_Tick(depth)
	if UAW.native_update or not UAW.scene then return end
	if type(depth) == "number" then UAW.depth = depth end
	local ok, err = pcall(UAW_Update, UAW.scene)
	if not ok then UAW_LogOnce("tick error: " .. tostring(err)) end
end

-- Pass the frame on to the dialogs showing inside this scene.
-- A parent reaches a dialog's script through the functions in that script's Interface table (the way
-- MainMenu.lua calls Yes_No_Ok_Dialog.Set_Model); UAW_Hook_Scene adds UAW_Tick there.
function UAW_Forward_Ticks()
	for _, s in ipairs(UAW.subscenes or {}) do
		local ok, err = pcall(function() s.UAW_Tick(UAW.depth + 1) end)
		if not ok then UAW_LogOnce("cannot pass ticks to " .. tostring(UAW_Call(s, "Get_Name")) .. ": " .. tostring(err)) end
	end
end

function UAW_Deactivate()
	if UAW.active then UAW_SetSwallow("") end
	UAW.pick = nil
	UAW.focus_at = nil
	UAW.active = false
end

-- In a match (tactical "Land" or the strategic globe) the mod stays out of the way: the game's own
-- keys and menus work as they always do. Get_Game_Mode is checked twice a second.
function UAW_InMatch()
	if UAW.mode_frame and UAW.frame - UAW.mode_frame < 30 then return UAW.in_match end
	UAW.mode_frame = UAW.frame
	local ok, mode = pcall(function() return Get_Game_Mode() end)
	mode = ok and tostring(mode) or "unknown"
	if mode ~= UAW.mode then
		UAW.mode = mode
		UAW_Log("game mode " .. mode .. " in " .. tostring(UAW_Call(UAW.scene, "Get_Name")))
	end
	UAW.in_match = (mode == "Land" or mode == "Strategic" or mode == "Space")
	return UAW.in_match
end

-- Screens that come up during a match but are menus: read and driven like the front end's.
UAW_MATCH_MENUS = {Advanced_Battle_End_Dialog = true, Simple_Battle_End_Dialog = true, Save_Game_Dialog = true,
	DialogBox = true, Yes_No_Ok_Dialog = true, Quit_DialogBox = true, Retry_Dialog = true, Countdown_Dialog = true,
	Disconnect_Dialog = true,
	-- The pause menu (Escape) and everything it opens.
	Game_Options_Dialog = true, Options_Dialog = true, Load_Game_Dialog = true, Audio_Options_Dialog = true,
	Video_Options_Dialog = true, Advanced_Video_Options_Dialog = true, Revert_Video_DialogBox = true,
	Gameplay_Options_Dialog = true, Keyboard_Configuration_Scene = true, KC_Confirm_Changes_Dialog = true}

function UAW_Update(scene)
	UAW.scene = scene
	UAW.frame = UAW.frame + 1
	-- The in-match holder of the pause menu and the dialogs it opens (Spawn_Dialog puts them here as
	-- Current_Modal_Dialog). Those dialogs get no frames of their own, so it passes its frame on.
	if UAW_SCRIPT == "Ingame_Global_Dialog_Wrapper" then
		local done = {}
		local function tick(d)
			if d == nil or done[d] then return end
			done[d] = true
			-- Hidden ones too: they notice it and stop, so they speak again when shown.
			local ok, err = pcall(function() d.UAW_Tick(1) end)
			if not ok then UAW_LogOnce("cannot pass ticks to " .. tostring(UAW_Call(d, "Get_Name")) .. ": " .. tostring(err)) end
		end
		for name, _ in pairs(UAW_MATCH_MENUS) do
			local okd, d = pcall(function() return scene[name] end)
			if okd and d ~= nil and (TestValid == nil or TestValid(d)) then tick(d) end
		end
		tick(Current_Modal_Dialog)
		return
	end
	if UAW_InMatch() and not UAW_MATCH_MENUS[UAW_SCRIPT] then
		if UAW.active then UAW_Deactivate() end
		-- Only the keys the player has asked for (Z and the build menu) are the mod's in a match.
		if UAW_Match_Update then
			local ok, err = pcall(UAW_Match_Update, scene)
			if not ok then UAW_LogOnce("match update: " .. tostring(err)) end
		end
		return
	end
	-- Only a scene that is showing, with no dialog of its own open over it, reads and takes keys.
	if UAW_Call(scene, "Get_Hidden") then UAW_Deactivate() return end
	if UAW.frame % 10 == 0 or not UAW.active then
		local ok, covered, announced = pcall(UAW_Refresh, scene, false)
		if not ok then UAW_LogOnce("refresh error: " .. tostring(covered)) return end
		if covered then
			UAW_Deactivate()
			UAW_Forward_Ticks()
			return
		end
		if not UAW.active then
			-- Just became the active screen (opened, or the dialog over it closed): say where we are.
			UAW.active = true
			UAW_Cmd("keyflush")
			-- A dialog that just closed stops getting frames and cannot let go of keys it was holding.
			UAW.swallowing = nil
			UAW_SetSwallow("")
			UAW.owner = true
			if not announced then pcall(UAW_Refresh, scene, true) end
		end
	end
	if not UAW.active then
		UAW_Forward_Ticks()
		return
	end
	-- A combo box's drop-down was opened: click the chosen row now that it shows.
	if UAW.combo_click and UAW.frame >= UAW.combo_click.at then
		local c = UAW.combo_click
		UAW.combo_click = nil
		local x, y = UAW_Center(c.row_obj)
		if x then UAW_Cmd("click", string.format("%.4f,%.4f", x, y)) end
	end
	-- Left / Right on a list choose at once: click the row once the list has scrolled to it.
	if UAW.commit_at and UAW.frame >= UAW.commit_at then
		UAW.commit_at = nil
		if UAW.commit_item then UAW_ListCommit(UAW.commit_item) end
		UAW.commit_item = nil
	end
	if UAW.focus_at and UAW.frame >= UAW.focus_at then
		UAW.focus_at = nil
		UAW_Focus(UAW.items[UAW.index])
	end
	if UAW.recheck and UAW.frame >= UAW.recheck then
		UAW.recheck = nil
		local it = UAW.items[UAW.index]
		if it then UAW_Say(UAW_Value(it)) end
	end
	local guard = 0
	local k = UAW_Cmd("key", UAW.id)
	if k == -1 then
		-- A message box spawned over this screen has the keys.
		UAW.owner = false
		return
	end
	if not UAW.owner then
		-- It closed: say where we are again.
		UAW.owner = true
		UAW.swallowing = nil
		pcall(UAW_Refresh, scene, true)
	end
	while k and k > 0 and guard < 16 do
		local ok, err = pcall(UAW_HandleKey, scene, k)
		if not ok then UAW_LogOnce("key error: " .. tostring(err)) end
		guard = guard + 1
		k = UAW_Cmd("key", UAW.id)
	end
end

-- Appended at the end of a scene script: run the mod alongside the scene's own On_Init / On_Update.
function UAW_Hook_Scene()
	if Interface == nil then Interface = {} end
	Interface.UAW_Tick = UAW_On_Tick
	-- Lets a scene that can't reach the game's gameplay settings ask this one (UAWSettings.lua).
	Interface.UAW_Gameplay = function(action, value)
		if UAW_Gameplay_Do then return UAW_Gameplay_Do(action, value) end
		return -1
	end
	local init = On_Init
	On_Init = function(a, b, c)
		local r
		if init then r = init(a, b, c) end
		local ok, err = pcall(UAW_Init, this)
		if not ok then UAW_LogOnce("init error: " .. tostring(err)) end
		return r
	end
	local update = On_Update
	On_Update = function(a, b, c)
		local r
		UAW.native_update = true
		if update then r = update(a, b, c) end
		local ok, err = pcall(UAW_Update, this)
		if not ok then UAW_LogOnce("update error: " .. tostring(err)) end
		return r
	end
end

-- Screen adapters (they only act in their own scene).
require("UAWSkirmish")
require("UAWBuild")
require("UAWScan")
require("UAWOptions")
require("UAWNet")
require("UAWTooltip")
require("UAWSettings")
require("UAWWalker")
require("UAWDiag")
require("UAWResearch")
require("UAWBattleEnd")
require("UAWCheat")
