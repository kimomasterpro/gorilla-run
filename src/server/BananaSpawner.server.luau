--!strict
--[[
	BananaSpawner.server.luau
	Generador y recolector autoritativo de Bananas en el mapa (Bloque 5).

	Responsabilidades:
	- Crea Workspace.MapBananas y ReplicatedStorage.Remotes.BananaCollected.
	- Usa Workspace.BananaSpawns (si existe) o genera puntos válidos con Raycast hacia abajo
	  en radio MAP_BANANA_AUTO_SPAWN_RADIUS a +2.8 studs del suelo.
	- Construye bananas estilizadas normales (10) y doradas (15% -> 25) con etiqueta
	  CollectionService "CollectibleBanana" para animación ligera en cliente.
	- Al entrar en Hiding genera hasta MAP_BANANA_MAX_COUNT; limpia en Intermission/PostRound.
	- Recolección autoritativa en Heartbeat solo para Survivor vivos, otorgando saldo vía
	  ServerStorage.DataHooks.AddBananas y programando reaparición en 30 s.

	Rojo: src/server/BananaSpawner.server.luau -> ServerScriptService.Server.BananaSpawner
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Carpetas, Remotes y estado de ronda
--------------------------------------------------------------------------------
local function getOrCreateFolder(parent: Instance, name: string): Folder
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return folder
end

local function getOrCreateRemoteEvent(parent: Instance, name: string): RemoteEvent
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("RemoteEvent") then
		return existing
	end
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = parent
	return remote
end

local mapBananasFolder = getOrCreateFolder(workspace, "MapBananas")
local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")
local BananaCollected = getOrCreateRemoteEvent(remotesFolder, "BananaCollected")

local roundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue

--------------------------------------------------------------------------------
-- Estado interno de bananas activas
--------------------------------------------------------------------------------
type ActiveBanana = {
	model: Model,
	position: Vector3,
	value: number,
	isGolden: boolean,
	spawnPart: BasePart?,
}

local BANANA_TAG = "CollectibleBanana"
local FLOAT_HEIGHT = 2.8
local MIN_BANANA_SPACING = 12

local spawnSessionId = 0
local activeBananas: { ActiveBanana } = {}
local occupiedSpawnParts: { [BasePart]: boolean } = {}

--------------------------------------------------------------------------------
-- Integración segura con DataHooks.AddBananas
--------------------------------------------------------------------------------
local function awardMapBananas(player: Player, amount: number)
	local dataHooks = ServerStorage:FindFirstChild("DataHooks")
	local addBananasHook = if dataHooks then dataHooks:FindFirstChild("AddBananas") else nil
	if addBananasHook and addBananasHook:IsA("BindableFunction") then
		local ok = pcall(function()
			addBananasHook:Invoke(player, amount)
		end)
		if ok then
			return
		end
	end

	-- Fallback directo a leaderstats si DataHooks aún no estuviera listo
	local ls = player:FindFirstChild("leaderstats")
	local bananas = if ls then ls:FindFirstChild("Bananas") else nil
	if bananas and bananas:IsA("IntValue") then
		bananas.Value += amount
	end
end

--------------------------------------------------------------------------------
-- Cálculo de posiciones válidas de spawn
--------------------------------------------------------------------------------
local function getMapCenter(): Vector3
	for _, desc in workspace:GetDescendants() do
		if desc:IsA("SpawnLocation") then
			return desc.Position
		end
	end
	local baseplate = workspace:FindFirstChild("Baseplate")
	if baseplate and baseplate:IsA("BasePart") then
		return Vector3.new(baseplate.Position.X, baseplate.Position.Y + baseplate.Size.Y * 0.5, baseplate.Position.Z)
	end
	return Vector3.new(0, 0, 0)
end

local function buildSpawnRaycastParams(): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true

	local exclude: { Instance } = { mapBananasFolder }
	for _, folderName in { "RoundServerFX", "GhostSupportOrbs", "BananaSpawns" } do
		local folder = workspace:FindFirstChild(folderName)
		if folder then
			table.insert(exclude, folder)
		end
	end
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(exclude, p.Character)
		end
	end

	params.FilterDescendantsInstances = exclude
	return params
end

local function isTooCloseToExisting(pos: Vector3): boolean
	for _, b in activeBananas do
		if (b.position - pos).Magnitude < MIN_BANANA_SPACING then
			return true
		end
	end
	return false
end

local function findNextSpawnLocation(): (Vector3?, BasePart?)
	-- 1) Preferencia: Workspace.ActiveMap.BananaSpawns (mapa cargado), luego Workspace.BananaSpawns
	local activeMap = workspace:FindFirstChild("ActiveMap")
	local mapBananaSpawns = if activeMap then activeMap:FindFirstChild("BananaSpawns") else nil
	local customFolder = mapBananaSpawns or workspace:FindFirstChild("BananaSpawns")
	if customFolder then
		local freeParts: { BasePart } = {}
		for _, child in customFolder:GetDescendants() do
			if child:IsA("BasePart") and not occupiedSpawnParts[child] then
				table.insert(freeParts, child)
			end
		end
		if #freeParts > 0 then
			local chosen = freeParts[math.random(1, #freeParts)]
			return chosen.Position + Vector3.new(0, FLOAT_HEIGHT, 0), chosen
		end
	end

	-- 2) Fallback automático: Raycast hacia abajo dentro de MAP_BANANA_AUTO_SPAWN_RADIUS
	local center = getMapCenter()
	local rayParams = buildSpawnRaycastParams()
	local maxRadius = GameConfig.MAP_BANANA_AUTO_SPAWN_RADIUS

	for _ = 1, 24 do
		local angle = math.random() * math.pi * 2
		-- Distribución uniforme en área (evita aglomerarse en el centro)
		local radius = math.sqrt(math.random()) * maxRadius
		local probeX = center.X + math.cos(angle) * radius
		local probeZ = center.Z + math.sin(angle) * radius

		-- Lanzamos desde altura moderada (+38) para evitar techos muy altos o cerrados
		local origin = Vector3.new(probeX, center.Y + 38, probeZ)
		local result = workspace:Raycast(origin, Vector3.new(0, -90, 0), rayParams)
		if not result or not result.Instance then
			continue
		end

		-- Solo superficies caminables (suelo razonablemente plano)
		if result.Normal.Y < 0.65 then
			continue
		end

		-- Comprobar que haya espacio libre sobre el suelo (no atrapado dentro de un techo cerrado)
		local candidatePos = result.Position + Vector3.new(0, FLOAT_HEIGHT, 0)
		local headroom = workspace:Raycast(result.Position + Vector3.new(0, 0.4, 0), Vector3.new(0, 5.5, 0), rayParams)
		if headroom then
			continue
		end

		if not isTooCloseToExisting(candidatePos) then
			return candidatePos, nil
		end
	end

	return nil, nil
end

--------------------------------------------------------------------------------
-- Construcción visual estilizada de una Banana (Normal o Dorada)
--------------------------------------------------------------------------------
local function createBananaModel(position: Vector3, isGolden: boolean): Model
	local value = if isGolden then GameConfig.MAP_GOLDEN_BANANA_VALUE else GameConfig.MAP_BANANA_VALUE

	local model = Instance.new("Model")
	model.Name = if isGolden then "GoldenBanana" else "MapBanana"

	-- Cuerpo principal estilizado en arco sutil (2 segmentos inclinados + puntas oscuras)
	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = Vector3.new(0.65, 0.72, 1.85)
	body.Color = if isGolden then Color3.fromRGB(255, 215, 55) else Color3.fromRGB(255, 224, 58)
	body.Material = if isGolden then Enum.Material.Neon else Enum.Material.SmoothPlastic
	body.Anchored = true
	body.CanCollide = false
	body.CanQuery = false
	body.CanTouch = false
	body.CastShadow = false
	body.CFrame = CFrame.new(position) * CFrame.Angles(0, 0, math.rad(16))
	body.Parent = model

	local stemColor = if isGolden then Color3.fromRGB(255, 245, 165) else Color3.fromRGB(102, 68, 30)

	local tipA = Instance.new("Part")
	tipA.Name = "TipFront"
	tipA.Size = Vector3.new(0.42, 0.44, 0.55)
	tipA.Color = stemColor
	tipA.Material = if isGolden then Enum.Material.Neon else Enum.Material.SmoothPlastic
	tipA.Anchored = true
	tipA.CanCollide = false
	tipA.CanQuery = false
	tipA.CanTouch = false
	tipA.CastShadow = false
	tipA.CFrame = body.CFrame * CFrame.new(0, 0.16, 1.02) * CFrame.Angles(math.rad(-22), 0, 0)
	tipA.Parent = model

	local tipB = Instance.new("Part")
	tipB.Name = "TipBack"
	tipB.Size = Vector3.new(0.42, 0.44, 0.52)
	tipB.Color = stemColor
	tipB.Material = if isGolden then Enum.Material.Neon else Enum.Material.SmoothPlastic
	tipB.Anchored = true
	tipB.CanCollide = false
	tipB.CanQuery = false
	tipB.CanTouch = false
	tipB.CastShadow = false
	tipB.CFrame = body.CFrame * CFrame.new(0, 0.14, -1.0) * CFrame.Angles(math.rad(22), 0, 0)
	tipB.Parent = model

	if isGolden then
		local light = Instance.new("PointLight")
		light.Color = Color3.fromRGB(255, 224, 95)
		light.Brightness = 2.0
		light.Range = 14
		light.Shadows = false
		light.Parent = body

		local sparkles = Instance.new("ParticleEmitter")
		sparkles.Color = ColorSequence.new(Color3.fromRGB(255, 248, 175), Color3.fromRGB(255, 195, 45))
		sparkles.LightEmission = 1
		sparkles.Rate = 8
		sparkles.Lifetime = NumberRange.new(0.6, 1.1)
		sparkles.Speed = NumberRange.new(1, 2.5)
		sparkles.SpreadAngle = Vector2.new(180, 180)
		sparkles.Size = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.28),
			NumberSequenceKeypoint.new(1, 0),
		})
		sparkles.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.1),
			NumberSequenceKeypoint.new(1, 1),
		})
		sparkles.Parent = body
	end

	model.PrimaryPart = body
	model:SetAttribute("BananaValue", value)
	model:SetAttribute("IsGolden", isGolden)
	model:SetAttribute("BasePosition", position)
	model:SetAttribute("PhaseOffset", math.random() * math.pi * 2)
	model.Parent = mapBananasFolder

	CollectionService:AddTag(model, BANANA_TAG)
	return model
end

--------------------------------------------------------------------------------
-- Ciclo de spawn y limpieza
--------------------------------------------------------------------------------
local function clearAllBananas()
	spawnSessionId += 1
	for _, entry in activeBananas do
		if entry.model.Parent then
			entry.model:Destroy()
		end
	end
	table.clear(activeBananas)
	table.clear(occupiedSpawnParts)

	for _, leftover in mapBananasFolder:GetChildren() do
		leftover:Destroy()
	end
end

local function spawnOneBanana(sessionId: number)
	if sessionId ~= spawnSessionId then
		return
	end
	if #activeBananas >= GameConfig.MAP_BANANA_MAX_COUNT then
		return
	end
	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return
	end

	local pos, spawnPart = findNextSpawnLocation()
	if not pos then
		return
	end

	local isGolden = math.random() < GameConfig.MAP_GOLDEN_BANANA_CHANCE
	local value = if isGolden then GameConfig.MAP_GOLDEN_BANANA_VALUE else GameConfig.MAP_BANANA_VALUE
	local model = createBananaModel(pos, isGolden)

	if spawnPart then
		occupiedSpawnParts[spawnPart] = true
	end

	table.insert(activeBananas, {
		model = model,
		position = pos,
		value = value,
		isGolden = isGolden,
		spawnPart = spawnPart,
	})
end

local function populateRoundBananas()
	clearAllBananas()
	local sessionId = spawnSessionId
	for _ = 1, GameConfig.MAP_BANANA_MAX_COUNT do
		spawnOneBanana(sessionId)
	end
end

PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase == "Hiding" then
		populateRoundBananas()
	elseif newPhase ~= "Playing" then
		clearAllBananas()
	end
end)

-- Si el script arranca ya en Hiding o Playing, poblamos de inmediato
if PhaseValue.Value == "Hiding" or PhaseValue.Value == "Playing" then
	populateRoundBananas()
end

--------------------------------------------------------------------------------
-- Recolección autoritativa en servidor (Heartbeat)
--------------------------------------------------------------------------------
RunService.Heartbeat:Connect(function()
	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return
	end
	if #activeBananas == 0 then
		return
	end

	-- Recopilar sobrevivientes vivos con posición válida
	local survivors: { { player: Player, pos: Vector3 } } = {}
	for _, player in Players:GetPlayers() do
		if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true then
			continue
		end
		local char = player.Character
		local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if hum and hum.Health > 0 and root and root:IsA("BasePart") then
			table.insert(survivors, { player = player, pos = root.Position })
		end
	end

	if #survivors == 0 then
		return
	end

	local pickupRadius = GameConfig.MAP_BANANA_PICKUP_RADIUS

	-- Recorrer de atrás hacia adelante para poder eliminar sin saltar índices
	for i = #activeBananas, 1, -1 do
		local entry = activeBananas[i]
		if not entry.model.Parent then
			if entry.spawnPart then
				occupiedSpawnParts[entry.spawnPart] = nil
			end
			table.remove(activeBananas, i)
			continue
		end

		for _, surv in survivors do
			if (surv.pos - entry.position).Magnitude <= pickupRadius then
				-- Recolección autoritativa
				table.remove(activeBananas, i)
				if entry.spawnPart then
					occupiedSpawnParts[entry.spawnPart] = nil
				end

				local collectedPos = entry.position
				local collectedValue = entry.value
				local collectedGolden = entry.isGolden
				entry.model:Destroy()

				awardMapBananas(surv.player, collectedValue)
				BananaCollected:FireClient(surv.player, collectedValue, collectedGolden, collectedPos)

				local capturedSession = spawnSessionId
				task.delay(GameConfig.MAP_BANANA_RESPAWN_TIME, function()
					spawnOneBanana(capturedSession)
				end)
				break
			end
		end
	end
end)
