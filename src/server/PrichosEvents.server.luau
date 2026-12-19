--!strict
--[[
	PrichosEvents.server.luau
	Autoridad en servidor para las mecánicas especiales de la Sala de Prichos (Bloque 6):
	- Pozole de Lavadero: cura vida, otorga HasPozoleArmor (1 golpe extra) y boost de
	  velocidad de 1.28x por 10 s (máx. 1 vez por jugador por ronda).
	- Bebé de AimeP3: otorga HasBabyProjectile (máx. 1 vez por jugador por ronda).
	- ThrowBaby: Spherecast autoritativo, stun seguro de 2.5 s y PoopScreenSplat de 6 s
	  en la cámara del Monstruo impactado.

	Rojo: src/server/PrichosEvents.server.luau -> ServerScriptService.Server.PrichosEvents
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local ProximityPromptService = game:GetService("ProximityPromptService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Remotes y RoundState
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

local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")
local ThrowBaby = getOrCreateRemoteEvent(remotesFolder, "ThrowBaby")
local BabyProjectileVisual = getOrCreateRemoteEvent(remotesFolder, "BabyProjectileVisual")
local PoopScreenSplat = getOrCreateRemoteEvent(remotesFolder, "PoopScreenSplat")
local ShowNotification = getOrCreateRemoteEvent(remotesFolder, "ShowNotification")

local roundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue

--------------------------------------------------------------------------------
-- Estado por ronda
--------------------------------------------------------------------------------
local MAX_ORIGIN_OFFSET_FROM_HEAD = 16

local roundToken = 0
local usedPozole: { [Player]: boolean } = {}
local usedBaby: { [Player]: boolean } = {}
local pozoleBoostTokens: { [Player]: number } = {}

--------------------------------------------------------------------------------
-- Utilidades
--------------------------------------------------------------------------------
local function setAttr(player: Player, name: string, value: any)
	player:SetAttribute(name, value)
	local char = player.Character
	if char then
		char:SetAttribute(name, value)
	end
end

local function notifyPlayer(player: Player, text: string, kind: string?, duration: number?)
	if player.Parent then
		ShowNotification:FireClient(player, {
			Text = text,
			Kind = kind or "info",
			Duration = duration or 3.5,
		})
	end
end

local function notifyAll(text: string, kind: string?, duration: number?)
	ShowNotification:FireAllClients({
		Text = text,
		Kind = kind or "info",
		Duration = duration or 4.5,
	})
end

local function isFiniteVector(v: Vector3): boolean
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z
		and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

local function isAliveSurvivor(player: Player): (boolean, Model?, Humanoid?, BasePart?)
	if not player.Parent then
		return false, nil, nil, nil
	end
	if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true then
		return false, nil, nil, nil
	end
	local char = player.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	if not char or not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
		return false, nil, nil, nil
	end
	return true, char, hum, root
end

local function clearPrichosForPlayer(player: Player)
	pozoleBoostTokens[player] = (pozoleBoostTokens[player] or 0) + 1
	if player.Parent then
		setAttr(player, "HasPozoleArmor", false)
		setAttr(player, "HasPozoleBoost", false)
		setAttr(player, "HasBabyProjectile", false)
	end
end

local function resetAllPrichosState()
	roundToken += 1
	table.clear(usedPozole)
	table.clear(usedBaby)
	table.clear(pozoleBoostTokens)
	for _, player in Players:GetPlayers() do
		clearPrichosForPlayer(player)
	end
end

local function applySafeTimedFreeze(target: Player, duration: number)
	local roundHooks = ServerStorage:FindFirstChild("RoundHooks")
	local freezeHook = if roundHooks then roundHooks:FindFirstChild("ApplyTimedFreeze") else nil
	if freezeHook and freezeHook:IsA("BindableFunction") then
		pcall(function()
			freezeHook:Invoke(target, duration)
		end)
		return
	end

	-- Fallback directo seguro si el hook aún no existe
	setAttr(target, "IsFrozen", true)
	local char = target.Character
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	if root and root:IsA("BasePart") then
		root.AssemblyLinearVelocity = Vector3.zero
		root.Anchored = true
	end
	if hum then
		hum.WalkSpeed = 0
	end
	local capturedToken = roundToken
	task.delay(duration, function()
		if capturedToken == roundToken and PhaseValue.Value == "Playing" and target.Parent then
			if target:GetAttribute("IsRespawning") ~= true then
				setAttr(target, "IsFrozen", false)
				local c = target.Character
				local r = if c then c:FindFirstChild("HumanoidRootPart") else nil
				if r and r:IsA("BasePart") then
					r.Anchored = false
				end
			end
		end
	end)
end

local function findPlayerFromHitInstance(hitInstance: Instance): Player?
	local current: Instance? = hitInstance
	while current and current ~= workspace do
		if current:IsA("Model") then
			local player = Players:GetPlayerFromCharacter(current)
			if player then
				return player
			end
		end
		current = current.Parent
	end
	return nil
end

local function buildBabyCastParams(shooter: Player): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true

	local exclude: { Instance } = {}
	if shooter.Character then
		table.insert(exclude, shooter.Character)
	end
	for _, folderName in { "RoundServerFX", "GhostSupportOrbs", "MapBananas" } do
		local folder = workspace:FindFirstChild(folderName)
		if folder then
			table.insert(exclude, folder)
		end
	end
	for _, other in Players:GetPlayers() do
		if other == shooter or not other.Character then
			continue
		end
		local role = other:GetAttribute("Role")
		if role == "Survivor" or role == "Ghost" or other:GetAttribute("IsGhost") == true or other:GetAttribute("IsRespawning") == true then
			table.insert(exclude, other.Character)
		end
	end
	params.FilterDescendantsInstances = exclude
	return params
end

--------------------------------------------------------------------------------
-- Limpieza al cambiar fase, rol o desconexión
--------------------------------------------------------------------------------
PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase == "Intermission" or newPhase == "PostRound" or newPhase == "Waiting" then
		resetAllPrichosState()
	end
end)

local function bindPlayer(player: Player)
	player:GetAttributeChangedSignal("Role"):Connect(function()
		if player:GetAttribute("Role") ~= "Survivor" then
			clearPrichosForPlayer(player)
		end
	end)
end

Players.PlayerAdded:Connect(bindPlayer)
Players.PlayerRemoving:Connect(function(player: Player)
	usedPozole[player] = nil
	usedBaby[player] = nil
	pozoleBoostTokens[player] = nil
end)
for _, existing in Players:GetPlayers() do
	bindPlayer(existing)
end

--------------------------------------------------------------------------------
-- Interacciones de ProximityPrompt en la Sala de Prichos (Pozole y AimeP3)
--------------------------------------------------------------------------------
ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
	local interaction = prompt:GetAttribute("PrichosInteraction")
	if interaction ~= "Pozole" and interaction ~= "Baby" then
		return
	end

	local activeMap = workspace:FindFirstChild("ActiveMap")
	if not activeMap or not prompt:IsDescendantOf(activeMap) then
		return
	end

	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return
	end

	local alive, _, hum, _ = isAliveSurvivor(player)
	if not alive or not hum then
		notifyPlayer(player, "Solo los Sobrevivientes vivos pueden usar la Sala de Prichos.", "info", 2.5)
		return
	end

	if interaction == "Pozole" then
		if usedPozole[player] then
			notifyPlayer(player, "Ya comiste Pozole de Lavadero en esta ronda.", "info", 2.5)
			return
		end
		usedPozole[player] = true

		-- Curar vida + Armadura de 1 golpe + Boost de velocidad 1.28x durante 10 s
		hum.Health = hum.MaxHealth
		setAttr(player, "HasPozoleArmor", true)
		setAttr(player, "HasPozoleBoost", true)
		setAttr(player, "SpeedMultiplier", GameConfig.PRICHOS.POZOLE_SPEED_MULTIPLIER)

		notifyPlayer(player, "+Pozole de Lavadero: ¡Velocidad y 1 golpe extra!", "success", 4)

		local capturedRound = roundToken
		local boostToken = (pozoleBoostTokens[player] or 0) + 1
		pozoleBoostTokens[player] = boostToken

		task.delay(GameConfig.PRICHOS.POZOLE_SPEED_DURATION, function()
			if roundToken ~= capturedRound or pozoleBoostTokens[player] ~= boostToken then
				return
			end
			if not player.Parent or player:GetAttribute("Role") ~= "Survivor" then
				return
			end
			setAttr(player, "HasPozoleBoost", false)
			setAttr(player, "SpeedMultiplier", GameConfig.ROLES.Survivor.SpeedMultiplier)
		end)
	elseif interaction == "Baby" then
		if usedBaby[player] then
			notifyPlayer(player, "AimeP3 ya te prestó a su bebé en esta ronda.", "info", 2.5)
			return
		end
		usedBaby[player] = true
		setAttr(player, "HasBabyProjectile", true)
		notifyPlayer(player, "¡AimeP3 te dio a su bebé! Presiona [G] para lanzarlo al Monstruo", "reward", 4.5)
	end
end)

--------------------------------------------------------------------------------
-- RemoteEvent: ThrowBaby (lanzamiento autoritativo con Spherecast)
--------------------------------------------------------------------------------
ThrowBaby.OnServerEvent:Connect(function(player: Player, aimOrigin: any, aimDirection: any)
	if typeof(aimOrigin) ~= "Vector3" or typeof(aimDirection) ~= "Vector3" then
		return
	end
	if not isFiniteVector(aimOrigin) or not isFiniteVector(aimDirection) or aimDirection.Magnitude < 1e-3 then
		return
	end
	if PhaseValue.Value ~= "Playing" then
		return
	end
	if player:GetAttribute("HasBabyProjectile") ~= true or player:GetAttribute("IsFrozen") == true then
		return
	end

	local alive, char, _, root = isAliveSurvivor(player)
	if not alive or not char or not root then
		return
	end

	local head = char:FindFirstChild("Head")
	local refPos = if head and head:IsA("BasePart") then head.Position else (root.Position + Vector3.new(0, 1.5, 0))
	if (aimOrigin - refPos).Magnitude > MAX_ORIGIN_OFFSET_FROM_HEAD then
		return
	end

	-- Consumir el bebé inmediatamente
	setAttr(player, "HasBabyProjectile", false)

	local unitDir = aimDirection.Unit
	local castParams = buildBabyCastParams(player)
	local result = workspace:Spherecast(
		aimOrigin,
		GameConfig.PRICHOS.BABY_HIT_RADIUS,
		unitDir * GameConfig.PRICHOS.BABY_THROW_RANGE,
		castParams
	)

	local startPos = refPos + unitDir * 1.5
	local endPos = if result then result.Position else (aimOrigin + unitDir * GameConfig.PRICHOS.BABY_THROW_RANGE)
	local hitMonster: Player? = nil

	if result and result.Instance then
		local candidate = findPlayerFromHitInstance(result.Instance)
		if candidate and candidate ~= player then
			local targetRole = candidate:GetAttribute("Role")
			if typeof(targetRole) == "string"
				and GameConfig.IsMonsterRole(targetRole)
				and candidate:GetAttribute("IsRespawning") ~= true
				and candidate:GetAttribute("IsGhost") ~= true
			then
				hitMonster = candidate
			end
		end
	end

	BabyProjectileVisual:FireAllClients(startPos, endPos, hitMonster ~= nil)

	if not hitMonster then
		notifyPlayer(player, "¡Fallaste el lanzamiento del bebé!", "info", 2.5)
		return
	end

	-- Stun seguro (sin desincronizar otros freezes) + cámara llena de caca solo al Monstruo impactado
	applySafeTimedFreeze(hitMonster, GameConfig.PRICHOS.BABY_STUN_DURATION)
	PoopScreenSplat:FireClient(hitMonster, GameConfig.PRICHOS.BABY_POOP_SPLAT_DURATION)
	notifyAll("¡Le aventaron el bebé al Monstruo y le llenaron la cámara de caca!", "reward", 4.5)
end)
