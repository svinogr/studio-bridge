-- StudioBridgePlugin: универсальный плагин моста между открытой Roblox
-- Studio и локальными скриптами/агентами. Studio периодически опрашивает
-- локальный сервер (node live-server.mjs, порт 8484), забирает из очереди
-- команды (правка сцены, загрузка скриптов, запуск Lua/тестов) и отправляет
-- результаты обратно в HTTP-лог сервера. Проектонезависим: ничего в коде
-- не завязано на конкретную игру. Свободно копируйте и дописывайте.

local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

if not RunService:IsStudio() then
	return
end

local BASE_URL = "http://localhost:8484"
local POLL_INTERVAL = 0.3
local running = false
local connection = nil
local scriptBuffers = {} -- path -> { parts = {}, count = n } для scriptBegin/Chunk/End

local toolbar = plugin:CreateToolbar("StudioBridge")
local toggleButton = toolbar:CreateButton(
	"Bridge",
	"Вкл/выкл приём команд из live-server",
	""
)

plugin.Unloading:Connect(function()
	running = false
end)
toggleButton.ClickableWhenViewportHidden = true

local function report(id, ok, message)
	local payload = HttpService:JSONEncode({ id = id, ok = ok, message = message })
	pcall(function()
		HttpService:PostAsync(BASE_URL .. "/report", payload)
	end)
end

-- Путь вида "Workspace/Levels/Level_01/..." -> инстанс или nil.
-- ВАЖНО: только слеши в качестве разделителя, НЕ точки.
local function resolvePath(path)
	local current = game
	for segment in string.gmatch(path, "[^/]+") do
		current = current:FindFirstChild(segment)
		if not current then
			return nil
		end
	end
	return current
end

local function vector3FromList(list)
	return Vector3.new(list[1], list[2], list[3])
end

local ACTIONS = {
	setSize = function(inst, args)
		inst.Size = vector3FromList(args.size)
	end,
	setCFrame = function(inst, args)
		inst.CFrame = CFrame.new(vector3FromList(args.position))
	end,
	setColor = function(inst, args)
		inst.Color = Color3.fromRGB(args.color[1], args.color[2], args.color[3])
	end,
	setName = function(inst, args)
		inst.Name = args.newName
	end,
	setMaterial = function(inst, args)
		inst.Material = Enum.Material[args.material]
	end,
	setTransparency = function(inst, args)
		inst.Transparency = args.transparency
	end,
	createPart = function(_, args)
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		local part = Instance.new("Part")
		part.Name = args.name or "Part"
		part.Size = args.size and vector3FromList(args.size) or Vector3.new(4, 1, 4)
		part.CFrame = args.position and CFrame.new(vector3FromList(args.position)) or CFrame.new(0, 10, 0)
		if args.rotation then
			part.CFrame = part.CFrame * CFrame.Angles(math.rad(args.rotation[1]), math.rad(args.rotation[2]), math.rad(args.rotation[3]))
		end
		if args.shape == "Cylinder" then
			part.Shape = Enum.PartType.Cylinder
		elseif args.shape == "Ball" then
			part.Shape = Enum.PartType.Ball
		end
		part.Anchored = true
		if args.color then
			part.Color = Color3.fromRGB(args.color[1], args.color[2], args.color[3])
		end
		part.Parent = parent
		return part
	end,
	createModel = function(_, args)
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		local existing = parent:FindFirstChild(args.name)
		if existing then
			return existing
		end
		local model = Instance.new("Model")
		model.Name = args.name
		model.Parent = parent
		return model
	end,
	createFolder = function(_, args)
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		local existing = parent:FindFirstChild(args.name)
		if existing then
			return existing
		end
		local folder = Instance.new("Folder")
		folder.Name = args.name
		folder.Parent = parent
		return folder
	end,
	createValue = function(_, args)
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		local className = args.className or "NumberValue"
		local value = Instance.new(className)
		value.Name = args.name or className
		if className == "Color3Value" and args.color then
			value.Value = Color3.fromRGB(args.color[1], args.color[2], args.color[3])
		elseif args.value ~= nil then
			value.Value = args.value
		end
		value.Parent = parent
		return value
	end,
	setAnchored = function(inst, args)
		inst.Anchored = args.anchored and true or false
	end,
	terrainFill = function(_, args)
		local terrain = workspace:FindFirstChildOfClass("Terrain")
		if not terrain then
			error("Terrain not found")
		end
		local material = Enum.Material[args.material or "Water"]
		terrain:FillBlock(CFrame.new(vector3FromList(args.center)), vector3FromList(args.size), material)
	end,
	setWaterProps = function(_, args)
		local terrain = workspace:FindFirstChildOfClass("Terrain")
		if not terrain then
			error("Terrain not found")
		end
		if args.color then
			terrain.WaterColor = Color3.fromRGB(args.color[1], args.color[2], args.color[3])
		end
		if args.transparency ~= nil then
			terrain.WaterTransparency = args.transparency
		end
		if args.waveSize ~= nil then
			terrain.WaterWaveSize = args.waveSize
		end
		if args.waveSpeed ~= nil then
			terrain.WaterWaveSpeed = args.waveSpeed
		end
		if args.reflectance ~= nil then
			terrain.WaterReflectance = args.reflectance
		end
	end,
	delete = function(inst)
		inst:Destroy()
	end,
	setCanCollide = function(inst, args)
		inst.CanCollide = args.canCollide and true or false
	end,
	-- Универсальная установка свойства: args.prop — имя, args.value —
	-- число/строка/булево или [r,g,b] для Color3. Для Enum — строка имени
	-- (напр. value:"Ball" для Shape; материалы через setMaterial).
	setProperty = function(inst, args)
		local prop = args.prop
		if not prop or prop == "" then
			error("setProperty: args.prop required")
		end
		local value = args.value
		if typeof(inst[prop]) == "Color3" then
			inst[prop] = Color3.fromRGB(value[1], value[2], value[3])
		elseif typeof(inst[prop]) == "EnumItem" then
			inst[prop] = inst[prop].EnumType[tostring(value)]
		elseif typeof(inst[prop]) == "number" then
			inst[prop] = tonumber(value)
		elseif typeof(inst[prop]) == "boolean" then
			inst[prop] = value and true or false
		else
			inst[prop] = tostring(value)
		end
	end,
	moveBy = function(inst, args)
		local offset = vector3FromList(args.offset)
		if inst:IsA("BasePart") then
			inst.Position = inst.Position + offset
		elseif inst:IsA("Model") then
			inst:PivotTo(inst:GetPivot() + offset)
		else
			error("moveBy supports BasePart and Model only")
		end
	end,
	scaleModel = function(inst, args)
		if not inst:IsA("Model") then
			error("scaleModel supports Model only")
		end
		inst:ScaleTo(args.scale)
	end,
	setPivot = function(inst, args)
		local cf = CFrame.new(vector3FromList(args.position))
		if args.rotation then
			cf = cf * CFrame.Angles(math.rad(args.rotation[1]), math.rad(args.rotation[2]), math.rad(args.rotation[3]))
		end
		inst:PivotTo(cf)
	end,
	setWorldPivot = function(inst, args)
		local cf = CFrame.new(vector3FromList(args.position))
		if args.rotation then
			cf = cf * CFrame.Angles(math.rad(args.rotation[1]), math.rad(args.rotation[2]), math.rad(args.rotation[3]))
		end
		inst.WorldPivot = cf
	end,
	reparent = function(inst, args)
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		inst.Parent = parent
	end,
	scriptBegin = function(_, args, command)
		scriptBuffers[command.path] = { parts = {}, total = args.total, create = args.create, className = args.className }
	end,
	scriptChunk = function(_, args, command)
		local buffer = scriptBuffers[command.path]
		if not buffer then
			error("scriptBegin not received for: " .. tostring(command.path))
		end
		buffer.parts[args.index + 1] = args.data
	end,
	scriptEnd = function(_, _, command)
		local buffer = scriptBuffers[command.path]
		if not buffer then
			error("scriptBegin not received for: " .. tostring(command.path))
		end
		local source = table.concat(buffer.parts)
		scriptBuffers[command.path] = nil
		local inst = resolvePath(command.path)
		if not inst and buffer.create then
			-- Создаём скрипт в указанном родителе, если его ещё нет
			local segments = {}
			for segment in string.gmatch(command.path, "[^/]+") do
				table.insert(segments, segment)
			end
			local parentPath = table.concat(segments, "/", 1, #segments - 1)
			local parent = resolvePath(parentPath)
			if not parent then
				error("parent not found: " .. tostring(parentPath))
			end
			local className = buffer.className == "ModuleScript" and "ModuleScript"
				or buffer.className == "LocalScript" and "LocalScript"
				or "Script"
			inst = Instance.new(className)
			inst.Name = segments[#segments]
			inst.Parent = parent
		end
		if not inst then
			error("not found: " .. tostring(command.path))
		end
		if not (inst:IsA("Script") or inst:IsA("LocalScript") or inst:IsA("ModuleScript")) then
			error("not a script: " .. tostring(command.path))
		end
		inst.Source = source
		return string.format("source updated, %d chars", #source)
	end,
	spawnTemplate = function(_, args)
		local template = resolvePath(args.template)
		if not template then
			error("template not found: " .. tostring(args.template))
		end
		local parent = resolvePath(args.parent)
		if not parent then
			error("parent not found: " .. tostring(args.parent))
		end
		local clone = template:Clone()
		clone.Name = args.name or template.Name
		clone.Parent = parent
		if args.position then
			-- Переносим клон в точку, сохраняя ориентацию деталей.
			local pivot = clone:GetPivot()
			clone:PivotTo(CFrame.new(vector3FromList(args.position)) * pivot.Rotation)
		end
		return clone
	end,
	list = function(inst)
		local names = {}
		for _, child in ipairs(inst:GetChildren()) do
			table.insert(names, child.Name .. " [" .. child.ClassName .. "]")
		end
		return HttpService:JSONEncode(names)
	end,
	-- Тестовый раннер: require'ит ModuleScript по command.path, ждёт runAll(),
	-- возвращающую таблицу отчёта, и шлёт её JSON в лог сервера.
	runTests = function(_, _, command)
		local mod = resolvePath(command.path)
		if not mod then
			error("not found: " .. tostring(command.path))
		end
		if not mod:IsA("ModuleScript") then
			error("not a ModuleScript: " .. tostring(command.path))
		end
		local ok, modValue = pcall(require, mod)
		if not ok then
			error("require failed: " .. tostring(modValue))
		end
		if type(modValue) ~= "table" or type(modValue.runAll) ~= "function" then
			error("module must return table with runAll()")
		end
		local runOk, report = pcall(modValue.runAll)
		if not runOk then
			return HttpService:JSONEncode({ ok = false, error = tostring(report) })
		end
		return HttpService:JSONEncode({ ok = true, report = report })
	end,
	-- Выполнить Lua-код в edit-режиме Studio (аргументы.code).
	-- Возвращает JSON {ok, result|error}. Даёт полный доступ к датамодели:
	-- строить модели, Terrain, складывать в ReplicatedStorage и т.п.
	runLua = function(_, args)
		local code = args and args.code
		if type(code) ~= "string" or code == "" then
			error("runLua: args.code required")
		end
		local chunk, loadErr = loadstring(code)
		if not chunk then
			return HttpService:JSONEncode({ ok = false, error = tostring(loadErr) })
		end
		local ok, result = pcall(chunk)
		if not ok then
			return HttpService:JSONEncode({ ok = false, error = tostring(result) })
		end
		local resultOk, encoded = pcall(function()
			return HttpService:JSONEncode(result == nil and "done" or result)
		end)
		return HttpService:JSONEncode({ ok = true, result = resultOk and encoded or tostring(result) })
	end,
	snapshot = function(_, args, command)
		local snapshotPath = command.path or args.path
		local inst = resolvePath(snapshotPath)
		if not inst then
			error("not found: " .. tostring(snapshotPath))
		end
		local data = {
			name = inst.Name,
			className = inst.ClassName,
			size = inst:IsA("BasePart") and { inst.Size.X, inst.Size.Y, inst.Size.Z } or nil,
			position = inst:IsA("BasePart") and { inst.Position.X, inst.Position.Y, inst.Position.Z } or nil,
			pivot = inst:IsA("Model") and { inst:GetPivot().Position.X, inst:GetPivot().Position.Y, inst:GetPivot().Position.Z } or nil,
			material = inst:IsA("BasePart") and inst.Material.Name or nil,
			shape = inst:IsA("Part") and inst.Shape.Name or nil,
			color = inst:IsA("BasePart")
				and {
					math.floor(inst.Color.R * 255 + 0.5),
					math.floor(inst.Color.G * 255 + 0.5),
					math.floor(inst.Color.B * 255 + 0.5),
				}
				or nil,
		}
		return HttpService:JSONEncode(data)
	end,
}

local function applyCommand(command)
	local action = ACTIONS[command.action]
	if not action then
		error("unknown action: " .. tostring(command.action))
	end
	-- Действия, не требующие существующего инстанса по command.path
	if command.action == "createPart"
		or command.action == "createFolder"
		or command.action == "createModel"
		or command.action == "createValue"
		or command.action == "spawnTemplate"
		or command.action == "snapshot"
		or command.action == "scriptBegin"
		or command.action == "scriptChunk"
		or command.action == "scriptEnd"
		or command.action == "terrainFill"
		or command.action == "setWaterProps"
		or command.action == "runTests"
		or command.action == "runLua"
	then
		return action(nil, command.args or {}, command)
	end
	local inst = resolvePath(command.path)
	if not inst then
		error("not found: " .. tostring(command.path))
	end
	return action(inst, command.args or {})
end

local function pollOnce()
	local ok, result = pcall(function()
		return HttpService:GetAsync(BASE_URL .. "/poll", true)
	end)
	if not ok then
		return -- сервер не запущен, молча пропускаем
	end
	local decodedOk, decoded = pcall(function()
		return HttpService:JSONDecode(result)
	end)
	if not decodedOk or not decoded.commands then
		return
	end
	for _, command in ipairs(decoded.commands) do
		local applyOk, applyResult = pcall(applyCommand, command)
		if applyOk then
			report(command.id, true, typeof(applyResult) == "string" and applyResult or "done")
		else
			report(command.id, false, tostring(applyResult))
		end
	end
end

local function setRunning(state)
	running = state
	toggleButton:SetActive(state)
	if state then
		connection = true
		task.spawn(function()
			while running do
				pollOnce()
				task.wait(POLL_INTERVAL)
			end
		end)
	else
		connection = nil
	end
end

toggleButton.Click:Connect(function()
	setRunning(not running)
end)
