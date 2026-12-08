LUA_PREP = true
-- UAW Access probe: finds out what the GUI Lua can see. Output goes to the UAW Access log through version.dll.
require("UAWProbeMethods")

function UAP_Cmd(verb, s)
	return package.loadlib("uaw:" .. verb .. ":" .. tostring(s or ""), "")
end

function UAP_Log(s) UAP_Cmd("log", s) end
function UAP_Say(s) UAP_Cmd("say", s) end

function UAP_Try(f)
	local ok, r = pcall(f)
	if ok then return r end
	return "ERR:" .. tostring(r)
end

function UAP_Describe(o)
	if o == nil then return "nil" end
	return "name=" .. tostring(UAP_Try(function() return o.Get_Name() end))
end

function UAP_Methods(o, label)
	local have = {}
	for _, m in ipairs(UAP_METHODS) do
		local ok, v = pcall(function() return o[m] end)
		if ok and v ~= nil then table.insert(have, m) end
	end
	UAP_Log("METHODS " .. label .. " (" .. table.getn(have) .. "): " .. table.concat(have, " "))
end

function UAP_Name(o)
	if o == nil then return "nil" end
	return tostring(UAP_Try(function() return o.Get_Name() end))
end

function UAP_Init(scene, label)
	local ping = UAP_Cmd("ping")
	scene.Text_Version_Info_String.Set_Text("ping: " .. tostring(ping))
	UAP_Say("UAW Access probe 3")
	local mmb = scene.Menu_Buttons.Main_Menu_Buttons
	local camp = mmb.Button_Campaign
	UAP_Methods(scene, "scene")
	UAP_Methods(mmb, "panel")
	UAP_Methods(camp, "mainmenu_button")
	local kids = scene.Get_All_Children()
	local text_obj = nil
	for _, c in pairs(kids) do
		if c.Get_Name() == "Text" and text_obj == nil then text_obj = c end
	end
	UAP_Methods(text_obj, "text")
	UAP_Log("text: " .. tostring(UAP_Try(function() return text_obj.Get_Text() end)))
	UAP_Log("text containing component: " .. UAP_Name(UAP_Try(function() return text_obj.Get_Containing_Component() end)))
	UAP_Log("text parent: " .. UAP_Name(UAP_Try(function() return text_obj.Get_Parent() end)))
	UAP_Log("camp.Text: " .. tostring(UAP_Try(function() return camp.Text end)))
	UAP_Log("camp.Text text: " .. tostring(UAP_Try(function() return camp.Text.Get_Text() end)))
	UAP_Log("camp parent: " .. UAP_Name(UAP_Try(function() return camp.Get_Parent() end)))
	UAP_Log("camp containing component: " .. UAP_Name(UAP_Try(function() return camp.Get_Containing_Component() end)))
	UAP_Log("camp containing scene: " .. UAP_Name(UAP_Try(function() return camp.Get_Containing_Scene() end)))
	UAP_Log("camp == camp: " .. tostring(camp == mmb.Button_Campaign))
	local n = 0
	for _, c in pairs(kids) do
		if c.Get_Name() == "Text" and n < 40 then
			n = n + 1
			local owner = UAP_Try(function() return c.Get_Containing_Component() end)
			local parent = UAP_Try(function() return c.Get_Parent() end)
			UAP_Log("TEXT '" .. tostring(UAP_Try(function() return c.Get_Text() end)) .. "' owner=" .. UAP_Name(owner) .. " parent=" .. UAP_Name(parent))
		end
	end
	-- keyboard focus test: give Skirmish the key focus; pressing Enter should then open Skirmish
	UAP_Log("Set_Key_Focus Skirmish: " .. tostring(UAP_Try(function() mmb.Button_Skirmish.Set_Key_Focus() return "ok" end)))
	UAP_Cmd("keyflush")
end

-- called every frame from MainMenu's On_Update
function UAP_Update(scene)
	local k = UAP_Cmd("key")
	while k and k ~= 0 do
		UAP_Log("DLL KEY " .. tostring(k))
		k = UAP_Cmd("key")
	end
end

function UAP_Key(event, source, key)
	UAP_Log("KEY event=" .. tostring(event) .. " key=" .. tostring(key))
end
