--!strict
--[[
	RoundManager.server.luau
	Motor central autoritativo de rondas en el servidor (Bloque 1).

	Responsabilidades:
	- Leaderstats (Bananas, Cazas) y función centralizada GiveCoins(player, amount).
	- Creación de ReplicatedStorage.Remotes y ReplicatedStorage.RoundState.
	- Ciclo completo: Waiting -> Intermission -> Hiding -> Playing -> PostRound.
	- Modos Survival e Infection alternando automáticamente cada ronda.
	- Roles, escalado seguro (ScaleTo), congelamiento autoritativo y detección de captura.
	- Seguridad ante desconexiones del último Monstruo y modo prueba en solitario.

	Rojo: src/server/RoundManager.server.luau -> ServerScriptService.Server.RoundManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local RunService = game:GetService("RunService")
local PhysicsService = game:GetService("PhysicsService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Constantes internas
--------------------------------------------------------------------------------
local COLLISION_GROUP_ALIVE = "GorillaAlive"
local COLLISION_GROUP_GHOST = "GorillaGhost"
local DEFAULT_BASE_WALK_SPEED = 12
local GHOST_TRANSPARENCY = 0.72

--------------------------------------------------------------------------------
-- Configuración de grupos de colisión (fantasmas sin colisión entre jugadores)
--------------------------------------------------------------------------------
do
	pcall(function()
		PhysicsService:RegisterCollisionGroup(COLLISION_GROUP_ALIVE)
	end)
	pcall(function()
		PhysicsService:RegisterCollisionGroup(COLLISION_GROUP_GHOST)
	end)
	pcall(function()
		PhysicsService:CollisionGroupSetCollidable(COLLISION_GROUP_GHOST, COLLISION_GROUP_ALIVE, false)
		PhysicsService:CollisionGroupSetCollidable(COLLISION_GROUP_GHOST, COLLISION_GROUP_GHOST, false)
	end)
end

--------------------------------------------------------------------------------
-- Carpeta de efectos del servidor
--------------------------------------------------------------------------------
local serverFxFolder = workspace:FindFirstChild("RoundServerFX") :: Folder?
if not serverFxFolder then
	local folder = Instance.new("Folder")
	folder.Name = "RoundServerFX"
	folder.Parent = workspace
	serverFxFolder = folder
end

--------------------------------------------------------------------------------
-- Creación de ReplicatedStorage.Remotes y ReplicatedStorage.RoundState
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

local function getOrCreateValue<T>(parent: Instance, className: string, name: string, defaultValue: T): ValueBase
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA(className) then
		return existing :: ValueBase
	end
	local val = Instance.new(className) :: any
	val.Name = name
	val.Value = defaultValue
	val.Parent = parent
	return val :: ValueBase
end

local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")
local RoundStateChanged = getOrCreateRemoteEvent(remotesFolder, "RoundStateChanged")
local PlayerCaught = getOrCreateRemoteEvent(remotesFolder, "PlayerCaught")
local ShowNotification = getOrCreateRemoteEvent(remotesFolder, "ShowNotification")
local ShowOffer = getOrCreateRemoteEvent(remotesFolder, "ShowOffer")

local roundStateFolder = getOrCreateFolder(ReplicatedStorage, "RoundState")
local PhaseValue = getOrCreateValue(roundStateFolder, "StringValue", "Phase", "Waiting") :: StringValue
local GameModeValue = getOrCreateValue(roundStateFolder, "StringValue", "GameMode", GameConfig.DEFAULT_MODE) :: StringValue
local TimeLeftValue = getOrCreateValue(roundStateFolder, "IntValue", "TimeLeft", 0) :: IntValue
local SurvivorsAliveValue = getOrCreateValue(roundStateFolder, "IntValue", "SurvivorsAlive", 0) :: IntValue
local GlobalVisionActiveValue = getOrCreateValue(roundStateFolder, "BoolValue", "GlobalVisionActive", false) :: BoolValue
local BossHealthValue = getOrCreateValue(roundStateFolder, "NumberValue", "BossHealth", 0) :: NumberValue
local BossMaxHealthValue = getOrCreateValue(roundStateFolder, "NumberValue", "BossMaxHealth", 0) :: NumberValue
local BossNameValue = getOrCreateValue(roundStateFolder, "StringValue", "BossName", "") :: StringValue

--------------------------------------------------------------------------------
-- Estado interno del motor de rondas
--------------------------------------------------------------------------------
local currentPhase: GameConfig.RoundPhase = "Waiting"
local currentMode: GameConfig.GameMode = GameConfig.DEFAULT_MODE
local currentRoundId = 0
local isSoloTestRound = false
local mainBossPlayer: Player? = nil
local monsterDefeatedVictory = false

local lastCatchTime: { [Player]: number } = {}
local minionRespawnReadyAt: { [Player]: number } = {}
local characterHealthConnections: { [Player]: RBXScriptConnection } = {}

--------------------------------------------------------------------------------
-- Economía y estadísticas (leaderstats)
--------------------------------------------------------------------------------
local function ensureLeaderstats(player: Player): (IntValue, IntValue)
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats or not leaderstats:IsA("Folder") then
		local folder = Instance.new("Folder")
		folder.Name = "leaderstats"
		folder.Parent = player
		leaderstats = folder
	end

	local bananas = leaderstats:FindFirstChild("Bananas")
	if not bananas or not bananas:IsA("IntValue") then
		local val = Instance.new("IntValue")
		val.Name = "Bananas"
		val.Value = 0
		val.Parent = leaderstats
		bananas = val
	end

	local cazas = leaderstats:FindFirstChild("Cazas")
	if not cazas or not cazas:IsA("IntValue") then
		local val = Instance.new("IntValue")
		val.Name = "Cazas"
		val.Value = 0
		val.Parent = leaderstats
		cazas = val
	end

	return bananas :: IntValue, cazas :: IntValue
end

-- Función centralizada de recompensas (lista para futuros multiplicadores VIP / 2x)
local function GiveCoins(player: Player, amount: number): number
	if not player.Parent or amount <= 0 then
		return 0
	end
	local bananas = ensureLeaderstats(player)
	local multiplierAttr = player:GetAttribute("CoinMultiplier")
	local multiplier = if typeof(multiplierAttr) == "number" and multiplierAttr > 0 then multiplierAttr else 1
	local finalAmount = math.max(1, math.floor(amount * multiplier + 0.5))
	bananas.Value += finalAmount
	return finalAmount
end

local function addHuntCount(player: Player, delta: number)
	if not player.Parent or delta == 0 then
		return
	end
	local _, cazas = ensureLeaderstats(player)
	cazas.Value += delta
end

--------------------------------------------------------------------------------
-- Notificaciones y difusión de estado
--------------------------------------------------------------------------------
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
		Duration = duration or 3.5,
	})
end

local function broadcastRoundState(extra: { [string]: any }?)
	local payload: { [string]: any } = {
		Phase = PhaseValue.Value,
		GameMode = GameModeValue.Value,
		TimeLeft = TimeLeftValue.Value,
		SurvivorsAlive = SurvivorsAliveValue.Value,
		GlobalVisionActive = GlobalVisionActiveValue.Value,
	}
	if extra then
		for k, v in extra do
			payload[k] = v
		end
	end
	RoundStateChanged:FireAllClients(payload)
end

local function setPhase(newPhase: GameConfig.RoundPhase, timeLeft: number?, extra: { [string]: any }?)
	currentPhase = newPhase
	PhaseValue.Value = newPhase
	if timeLeft ~= nil then
		TimeLeftValue.Value = math.max(0, math.floor(timeLeft + 0.5))
	end
	broadcastRoundState(extra)
end

local function setGlobalVision(active: boolean)
	if GlobalVisionActiveValue.Value == active then
		return
	end
	GlobalVisionActiveValue.Value = active
	broadcastRoundState()
end

--------------------------------------------------------------------------------
-- Utilidades de atributos, escalado, congelamiento y fantasmas
--------------------------------------------------------------------------------
local function setAttributeOnPlayerAndCharacter(player: Player, name: string, value: any)
	player:SetAttribute(name, value)
	local character = player.Character
	if character then
		character:SetAttribute(name, value)
	end
end

local function safeScaleCharacter(character: Model, targetScale: number)
	if not character.Parent then
		return
	end
	local currentScale = character:GetAttribute("AppliedScale")
	if typeof(currentScale) == "number" and math.abs(currentScale - targetScale) < 0.005 then
		return
	end
	local ok = pcall(function()
		character:ScaleTo(targetScale)
	end)
	if ok then
		character:SetAttribute("AppliedScale", targetScale)
	end
end

local function applyCollisionGroup(character: Model, groupName: string)
	for _, descendant in character:GetDescendants() do
		if descendant:IsA("BasePart") then
			pcall(function()
				descendant.CollisionGroup = groupName
			end)
		end
	end
end

local function applyGhostVisuals(character: Model, isGhost: boolean)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if isGhost then
		applyCollisionGroup(character, COLLISION_GROUP_GHOST)
		for _, descendant in character:GetDescendants() do
			if descendant:IsA("BasePart") then
				descendant.CanTouch = false
				descendant.CanQuery = false
				if descendant.Name ~= "HumanoidRootPart" then
					descendant.Transparency = GHOST_TRANSPARENCY
				end
			elseif descendant:IsA("Decal") or descendant:IsA("Texture") then
				descendant.Transparency = GHOST_TRANSPARENCY
			end
		end
		if humanoid then
			humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		end
	else
		applyCollisionGroup(character, COLLISION_GROUP_ALIVE)
		for _, descendant in character:GetDescendants() do
			if descendant:IsA("BasePart") then
				descendant.CanTouch = true
				descendant.CanQuery = true
			end
		end
		if humanoid then
			humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Viewer
		end
	end
end

local function setFrozen(player: Player, frozen: boolean)
	setAttributeOnPlayerAndCharacter(player, "IsFrozen", frozen)

	local character = player.Character
	if not character then
		return
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")

	if root and root:IsA("BasePart") then
		if frozen then
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
		end
		root.Anchored = frozen
	end

	if humanoid then
		if frozen then
			humanoid.WalkSpeed = 0
		else
			local multAttr = player:GetAttribute("SpeedMultiplier")
			local mult = if typeof(multAttr) == "number" and multAttr > 0 then multAttr else 1
			humanoid.WalkSpeed = DEFAULT_BASE_WALK_SPEED * mult
		end
	end
end

local function syncBossBarFromPlayer(player: Player?)
	if not player or not player.Parent then
		BossHealthValue.Value = 0
		BossMaxHealthValue.Value = 0
		BossNameValue.Value = ""
		return
	end
	local role = player:GetAttribute("Role") :: string?
	local roleCfg = GameConfig.GetRoleConfig(role)
	local maxHpAttr = player:GetAttribute("MonsterMaxHealth")
	local hpAttr = player:GetAttribute("MonsterHealth")
	local maxHp = if typeof(maxHpAttr) == "number" and maxHpAttr > 0
		then maxHpAttr
		elseif roleCfg then roleCfg.MaxHealth
		else 100
	local hp = if typeof(hpAttr) == "number" then math.clamp(hpAttr, 0, maxHp) else maxHp

	BossMaxHealthValue.Value = maxHp
	BossHealthValue.Value = hp
	BossNameValue.Value = if roleCfg then string.upper(roleCfg.DisplayName) else "MONSTRUO"
end

local function setMainBoss(player: Player?)
	mainBossPlayer = player
	syncBossBarFromPlayer(player)
end

local function bindMonsterHealthSync(player: Player, humanoid: Humanoid)
	if characterHealthConnections[player] then
		characterHealthConnections[player]:Disconnect()
		characterHealthConnections[player] = nil
	end
	characterHealthConnections[player] = humanoid.HealthChanged:Connect(function(newHealth: number)
		local role = player:GetAttribute("Role")
		if typeof(role) == "string" and GameConfig.IsMonsterRole(role) then
			local clamped = math.max(0, math.floor(newHealth + 0.5))
			setAttributeOnPlayerAndCharacter(player, "MonsterHealth", clamped)
			if player == mainBossPlayer then
				BossHealthValue.Value = clamped
			end
		end
	end)
end

local function applyRoleToCharacter(player: Player, character: Model)
	local role = (player:GetAttribute("Role") :: string?) or "Lobby"
	local roleConfig = GameConfig.GetRoleConfig(role)
	local isGhost = player:GetAttribute("IsGhost") == true
	local isFrozen = player:GetAttribute("IsFrozen") == true
	local hasShield = player:GetAttribute("HasShield") == true
	local freezeAmmoAttr = player:GetAttribute("FreezeAmmo")
	local freezeAmmo = if typeof(freezeAmmoAttr) == "number" then freezeAmmoAttr else 0

	local speedMultiplier = if roleConfig then roleConfig.SpeedMultiplier else 1.0
	local targetScale = if roleConfig then roleConfig.Scale else 1.0
	local maxHealth = if roleConfig then roleConfig.MaxHealth else 100
	local monsterMaxHealth = if GameConfig.IsMonsterRole(role) then maxHealth else 0
	local monsterHealth = monsterMaxHealth

	-- Copiamos todos los atributos al Player y al Character
	setAttributeOnPlayerAndCharacter(player, "Role", role)
	setAttributeOnPlayerAndCharacter(player, "SpeedMultiplier", speedMultiplier)
	setAttributeOnPlayerAndCharacter(player, "MonsterMaxHealth", monsterMaxHealth)
	setAttributeOnPlayerAndCharacter(player, "MonsterHealth", monsterHealth)
	setAttributeOnPlayerAndCharacter(player, "IsGhost", isGhost)
	setAttributeOnPlayerAndCharacter(player, "IsFrozen", isFrozen)
	setAttributeOnPlayerAndCharacter(player, "HasShield", hasShield)
	setAttributeOnPlayerAndCharacter(player, "FreezeAmmo", freezeAmmo)
	setAttributeOnPlayerAndCharacter(player, "IsRespawning", player:GetAttribute("IsRespawning") == true)

	local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5) :: Humanoid?
	local root = character:FindFirstChild("HumanoidRootPart") or character:WaitForChild("HumanoidRootPart", 5)
	if not character.Parent then
		return
	end

	if root and root:IsA("BasePart") then
		safeScaleCharacter(character, targetScale)
	end

	if humanoid and humanoid:IsA("Humanoid") then
		humanoid.MaxHealth = maxHealth
		humanoid.Health = maxHealth
		bindMonsterHealthSync(player, humanoid)
	end

	applyGhostVisuals(character, isGhost)
	setFrozen(player, isFrozen)
	if player == mainBossPlayer then
		syncBossBarFromPlayer(player)
	end
end

local function assignRole(player: Player, role: string, options: { IsFrozen: boolean?, IsGhost: boolean?, FreezeAmmo: number?, HasShield: boolean? }?)
	local isGhost = if options and options.IsGhost ~= nil then options.IsGhost else (role == "Ghost")
	local isFrozen = if options and options.IsFrozen ~= nil then options.IsFrozen else false
	local hasShield = if options and options.HasShield ~= nil then options.HasShield else false
	local freezeAmmo = if options and options.FreezeAmmo ~= nil
		then options.FreezeAmmo
		elseif role == "Survivor" then GameConfig.FREEZE_GUN_AMMO
		else 0
	local roleConfig = GameConfig.GetRoleConfig(role)

	local speedMultiplier = if roleConfig then roleConfig.SpeedMultiplier else 1.0
	local maxHealth = if roleConfig then roleConfig.MaxHealth else 100
	local monsterMaxHealth = if GameConfig.IsMonsterRole(role) then maxHealth else 0

	setAttributeOnPlayerAndCharacter(player, "Role", role)
	setAttributeOnPlayerAndCharacter(player, "SpeedMultiplier", speedMultiplier)
	setAttributeOnPlayerAndCharacter(player, "MonsterMaxHealth", monsterMaxHealth)
	setAttributeOnPlayerAndCharacter(player, "MonsterHealth", monsterMaxHealth)
	setAttributeOnPlayerAndCharacter(player, "IsGhost", isGhost)
	setAttributeOnPlayerAndCharacter(player, "IsFrozen", isFrozen)
	setAttributeOnPlayerAndCharacter(player, "HasShield", hasShield)
	setAttributeOnPlayerAndCharacter(player, "FreezeAmmo", freezeAmmo)
	setAttributeOnPlayerAndCharacter(player, "IsRespawning", false)

	local character = player.Character
	if character then
		applyRoleToCharacter(player, character)
	end
end

--------------------------------------------------------------------------------
-- Efecto estilizado seguro para Roblox (bloques y partículas de energía, sin sangre)
--------------------------------------------------------------------------------
local function spawnEnergyBurst(position: Vector3, primaryColor: Color3, secondaryColor: Color3)
	local folder = serverFxFolder
	if not folder then
		return
	end

	-- Destello central + emisor de partículas de energía
	local core = Instance.new("Part")
	core.Name = "EnergyBurstCore"
	core.Shape = Enum.PartType.Ball
	core.Size = Vector3.one * 1.4
	core.Material = Enum.Material.Neon
	core.Color = primaryColor
	core.Transparency = 0.15
	core.Anchored = true
	core.CanCollide = false
	core.CanQuery = false
	core.CanTouch = false
	core.Position = position
	core.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = primaryColor
	light.Brightness = 3
	light.Range = 16
	light.Parent = core

	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	emitter.Color = ColorSequence.new(primaryColor, secondaryColor)
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.4, 0.85)
	emitter.Speed = NumberRange.new(12, 26)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Drag = 3
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.7),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = core
	emitter:Emit(28)

	TweenService:Create(core, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 6.5,
		Transparency = 1,
	}):Play()
	TweenService:Create(light, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Brightness = 0,
	}):Play()
	Debris:AddItem(core, 1.4)

	-- Bloques geométricos de energía que salen disparados y se desvanecen
	for i = 1, 10 do
		local cube = Instance.new("Part")
		cube.Name = "EnergyCube"
		cube.Size = Vector3.one * (0.45 + math.random() * 0.45)
		cube.Material = Enum.Material.Neon
		cube.Color = if i % 2 == 0 then primaryColor else secondaryColor
		cube.Anchored = true
		cube.CanCollide = false
		cube.CanQuery = false
		cube.CanTouch = false
		cube.CFrame = CFrame.new(position) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		cube.Parent = folder

		local angle = (i / 10) * math.pi * 2 + (math.random() - 0.5) * 0.4
		local dist = 3.5 + math.random() * 4.0
		local targetPos = position + Vector3.new(math.cos(angle) * dist, 1.5 + math.random() * 3.5, math.sin(angle) * dist)
		local targetRot = CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)

		TweenService:Create(cube, TweenInfo.new(0.55 + math.random() * 0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = CFrame.new(targetPos) * targetRot,
			Size = Vector3.one * 0.05,
			Transparency = 1,
		}):Play()
		Debris:AddItem(cube, 1.0)
	end
end

--------------------------------------------------------------------------------
-- Consultas de jugadores por bando
--------------------------------------------------------------------------------
local function getRequiredPlayers(): number
	return if GameConfig.SOLO_TEST_MODE then 1 else GameConfig.MIN_PLAYERS
end

local function isAliveSurvivor(player: Player): boolean
	if not player.Parent then
		return false
	end
	if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true then
		return false
	end
	local character = player.Character
	if not character then
		return false
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	return humanoid ~= nil and humanoid.Health > 0
end

local function getSurvivorsAlive(): { Player }
	local list: { Player } = {}
	for _, player in Players:GetPlayers() do
		if isAliveSurvivor(player) then
			table.insert(list, player)
		end
	end
	return list
end

local function getActiveMonsters(): { Player }
	local list: { Player } = {}
	for _, player in Players:GetPlayers() do
		local role = player:GetAttribute("Role")
		if typeof(role) == "string" and GameConfig.IsMonsterRole(role) and player:GetAttribute("IsGhost") ~= true then
			table.insert(list, player)
		end
	end
	return list
end

local function refreshSurvivorsAlive(): number
	local count = #getSurvivorsAlive()
	if SurvivorsAliveValue.Value ~= count then
		SurvivorsAliveValue.Value = count
	end
	return count
end

--------------------------------------------------------------------------------
-- Seguridad de partida: si el último Monstruo se desconecta, elegir relevo
--------------------------------------------------------------------------------
local function ensureMonsterExists()
	if currentPhase ~= "Hiding" and currentPhase ~= "Playing" then
		return
	end

	if #getActiveMonsters() > 0 then
		return
	end

	local candidates: { Player } = {}
	for _, player in Players:GetPlayers() do
		if player:GetAttribute("Role") == "Survivor" and player:GetAttribute("IsGhost") ~= true then
			table.insert(candidates, player)
		end
	end

	-- Si no quedan sobrevivientes vivos, elegimos cualquier jugador disponible en la sala
	if #candidates == 0 then
		for _, player in Players:GetPlayers() do
			if player.Parent then
				table.insert(candidates, player)
			end
		end
	end

	if #candidates == 0 then
		return
	end

	local replacement = candidates[math.random(1, #candidates)]
	local wasGhost = replacement:GetAttribute("IsGhost") == true
	local shouldFreeze = (currentPhase == "Hiding")

	assignRole(replacement, "Monster", {
		IsFrozen = shouldFreeze,
		IsGhost = false,
	})
	setMainBoss(replacement)

	if wasGhost then
		-- Recargar personaje para limpiar completamente transparencias de fantasma
		task.spawn(function()
			pcall(function()
				replacement:LoadCharacter()
			end)
		end)
	end

	refreshSurvivorsAlive()
	notifyAll(
		("El Monstruo se desconectó. ¡%s es el nuevo Monstruo!"):format(replacement.DisplayName),
		"danger",
		4.5
	)
	broadcastRoundState({ MonsterName = replacement.DisplayName })
end

--------------------------------------------------------------------------------
-- Lógica de captura autoritativa en servidor
--------------------------------------------------------------------------------
local function handleCatch(attacker: Player, victim: Player, victimPos: Vector3)
	local attackerRole = (attacker:GetAttribute("Role") :: string?) or "Monster"
	local roleConfig = GameConfig.GetRoleConfig(attackerRole)
	local baseReward = if roleConfig and roleConfig.TagReward then roleConfig.TagReward else 10
	local rewardGiven = GiveCoins(attacker, baseReward)
	addHuntCount(attacker, 1)

	-- Bloque 2: bonificación de energía EMP al Monstruo Principal / Alfa al cazar
	if GameConfig.CanUseEMP(attackerRole) then
		local currentEnergy = attacker:GetAttribute("EMPEnergy")
		local baseEnergy = if typeof(currentEnergy) == "number" then currentEnergy else 0
		attacker:SetAttribute(
			"EMPEnergy",
			math.min(GameConfig.EMP_MAX_ENERGY, baseEnergy + GameConfig.EMP_CATCH_BONUS)
		)
	end

	if currentMode == "Survival" then
		-- Modo Supervivencia: eliminación a fantasma con efecto de energía sin sangre
		spawnEnergyBurst(victimPos, Color3.fromRGB(90, 225, 255), Color3.fromRGB(255, 255, 255))
		assignRole(victim, "Ghost", {
			IsFrozen = false,
			IsGhost = true,
		})
		notifyPlayer(victim, "¡Fuiste eliminado! Ahora eres fantasma espectador.", "danger", 4)
	else
		-- Modo Infección: el sobreviviente pasa a Minion con congelamiento de 2.0 s
		spawnEnergyBurst(victimPos, Color3.fromRGB(165, 240, 65), Color3.fromRGB(255, 175, 50))
		assignRole(victim, "Minion", {
			IsFrozen = true,
			IsGhost = false,
		})
		notifyPlayer(victim, "¡Has sido infectado! Te transformas en Infectado Menor...", "danger", 4)

		local capturedRoundId = currentRoundId
		task.delay(GameConfig.INFECTION_FREEZE_TIME, function()
			if currentRoundId ~= capturedRoundId or currentPhase ~= "Playing" then
				return
			end
			if victim.Parent and victim:GetAttribute("Role") == "Minion" then
				setFrozen(victim, false)
				notifyPlayer(victim, "¡Despertaste como Infectado! ¡Caza a los sobrevivientes!", "info", 3)
			end
		end)
	end

	refreshSurvivorsAlive()

	-- Bloque 3: enviar ofertas de 10 R$ según modo, tiempo restante y límite por ronda
	if currentPhase == "Playing" and SurvivorsAliveValue.Value > 0 then
		if currentMode == "Survival" then
			if TimeLeftValue.Value > GameConfig.REVIVE_MIN_TIME_LEFT and victim:GetAttribute("UsedReviveThisRound") ~= true then
				ShowOffer:FireClient(victim, {
					OfferType = "Revive",
					Duration = GameConfig.OFFER_DISPLAY_TIME,
					ShieldDuration = GameConfig.REVIVE_SHIELD_DURATION,
				})
			end
		elseif currentMode == "Infection" then
			if TimeLeftValue.Value > GameConfig.APEX_MIN_TIME_LEFT and victim:GetAttribute("UsedApexThisRound") ~= true then
				ShowOffer:FireClient(victim, {
					OfferType = "ApexUpgrade",
					Duration = GameConfig.OFFER_DISPLAY_TIME,
				})
			end
		end
	end

	notifyPlayer(
		attacker,
		("¡Cazaste a %s! +%d Bananas"):format(victim.DisplayName, rewardGiven),
		"reward",
		3.5
	)

	PlayerCaught:FireAllClients({
		Attacker = attacker,
		AttackerRole = attackerRole,
		Victim = victim,
		GameMode = currentMode,
		Reward = rewardGiven,
		Position = victimPos,
		SurvivorsAlive = SurvivorsAliveValue.Value,
	})
end

RunService.Heartbeat:Connect(function()
	if currentPhase ~= "Playing" then
		return
	end

	local now = os.clock()
	local monsters = getActiveMonsters()
	if #monsters == 0 then
		return
	end

	local survivors = getSurvivorsAlive()
	if #survivors == 0 then
		return
	end

	for _, attacker in monsters do
		if attacker:GetAttribute("IsFrozen") == true or attacker:GetAttribute("IsRespawning") == true then
			continue
		end

		local lastTime = lastCatchTime[attacker] or 0
		if (now - lastTime) < GameConfig.CATCH_COOLDOWN then
			continue
		end

		local attackerChar = attacker.Character
		if not attackerChar then
			continue
		end
		local attackerHumanoid = attackerChar:FindFirstChildOfClass("Humanoid")
		local attackerRoot = attackerChar:FindFirstChild("HumanoidRootPart")
		if not attackerHumanoid or attackerHumanoid.Health <= 0 or not attackerRoot or not attackerRoot:IsA("BasePart") then
			continue
		end

		local attackerPos = attackerRoot.Position

		for _, victim in survivors do
			if victim == attacker or not isAliveSurvivor(victim) or victim:GetAttribute("HasShield") == true then
				continue
			end
			local victimChar = victim.Character
			if not victimChar then
				continue
			end
			local victimRoot = victimChar:FindFirstChild("HumanoidRootPart")
			if not victimRoot or not victimRoot:IsA("BasePart") then
				continue
			end

			local distance = (attackerPos - victimRoot.Position).Magnitude
			if distance <= GameConfig.CATCH_DISTANCE then
				lastCatchTime[attacker] = now
				handleCatch(attacker, victim, victimRoot.Position)
				break
			end
		end
	end
end)

--------------------------------------------------------------------------------
-- Ciclo de vida de jugadores y personajes
--------------------------------------------------------------------------------
local function onCharacterAdded(player: Player, character: Model)
	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if not player.Parent or not character.Parent or not humanoid or not humanoid:IsA("Humanoid") or not root then
		return
	end

	applyRoleToCharacter(player, character)

	-- Si un Minion murió y reaparece antes de cumplir su RespawnDelay, lo retenemos brevemente
	local readyAt = minionRespawnReadyAt[player]
	if readyAt and player:GetAttribute("Role") == "Minion" and currentPhase == "Playing" then
		local remaining = readyAt - os.clock()
		minionRespawnReadyAt[player] = nil
		if remaining > 0.1 then
			setFrozen(player, true)
			local capturedRoundId = currentRoundId
			task.delay(remaining, function()
				if currentRoundId == capturedRoundId and currentPhase == "Playing" and player.Parent then
					if player:GetAttribute("Role") == "Minion" then
						setFrozen(player, false)
					end
				end
			end)
		end
	end

	if currentPhase == "Hiding" or currentPhase == "Playing" then
		refreshSurvivorsAlive()
	end

	humanoid.Died:Connect(function()
		local diedRoundId = currentRoundId
		if currentPhase ~= "Hiding" and currentPhase ~= "Playing" then
			return
		end

		local role = player:GetAttribute("Role")
		if role == "Survivor" then
			if currentMode == "Survival" then
				assignRole(player, "Ghost", { IsFrozen = false, IsGhost = true })
			else
				assignRole(player, "Minion", { IsFrozen = false, IsGhost = false })
				local minionCfg = GameConfig.ROLES.Minion
				if minionCfg.RespawnDelay then
					minionRespawnReadyAt[player] = os.clock() + minionCfg.RespawnDelay
				end
			end
			refreshSurvivorsAlive()
		elseif role == "Minion" then
			local minionCfg = GameConfig.ROLES.Minion
			if minionCfg.RespawnDelay then
				minionRespawnReadyAt[player] = os.clock() + minionCfg.RespawnDelay
			end
		elseif role == "Monster" or role == "ApexMonster" then
			-- Si el Monstruo cae al vacío, reaparece rápido con su rol intacto para no romper la partida
			task.delay(2, function()
				if currentRoundId ~= diedRoundId or not player.Parent then
					return
				end
				local currentChar = player.Character
				local currentHum = if currentChar then currentChar:FindFirstChildOfClass("Humanoid") else nil
				if not currentHum or currentHum.Health <= 0 then
					pcall(function()
						player:LoadCharacter()
					end)
				end
			end)
		end
	end)
end

local function onPlayerAdded(player: Player)
	ensureLeaderstats(player)

	-- Si entra a mitad de una ronda activa, entra como fantasma hasta la siguiente ronda
	if currentPhase == "Hiding" or currentPhase == "Playing" then
		assignRole(player, "Ghost", { IsFrozen = false, IsGhost = true })
	else
		assignRole(player, "Lobby", { IsFrozen = false, IsGhost = false })
	end

	player.CharacterAdded:Connect(function(character: Model)
		onCharacterAdded(player, character)
	end)

	if player.Character then
		task.spawn(onCharacterAdded, player, player.Character)
	end
end

local function onPlayerRemoving(player: Player)
	lastCatchTime[player] = nil
	minionRespawnReadyAt[player] = nil
	if characterHealthConnections[player] then
		characterHealthConnections[player]:Disconnect()
		characterHealthConnections[player] = nil
	end

	task.defer(function()
		refreshSurvivorsAlive()
		ensureMonsterExists()
	end)
end

Players.PlayerAdded:Connect(onPlayerAdded)
Players.PlayerRemoving:Connect(onPlayerRemoving)
for _, existingPlayer in Players:GetPlayers() do
	task.spawn(onPlayerAdded, existingPlayer)
end

--------------------------------------------------------------------------------
-- Restauración entre rondas
--------------------------------------------------------------------------------
local function resetAllPlayersToLobby(respawnCharacters: boolean)
	table.clear(lastCatchTime)
	table.clear(minionRespawnReadyAt)

	for _, player in Players:GetPlayers() do
		local wasGhost = player:GetAttribute("IsGhost") == true
		player:SetAttribute("EMPEnergy", 0)
		player:SetAttribute("GhostPingReadyAt", 0)
		player:SetAttribute("GhostLightReadyAt", 0)
		player:SetAttribute("HasShield", false)
		player:SetAttribute("FreezeAmmo", 0)
		player:SetAttribute("IsRespawning", false)
		player:SetAttribute("UsedReviveThisRound", false)
		player:SetAttribute("UsedApexThisRound", false)
		assignRole(player, "Lobby", {
			IsFrozen = false,
			IsGhost = false,
			FreezeAmmo = 0,
			HasShield = false,
		})

		local character = player.Character
		if character then
			safeScaleCharacter(character, 1.0)
		end

		if respawnCharacters or wasGhost or not character then
			task.spawn(function()
				if player.Parent then
					pcall(function()
						player:LoadCharacter()
					end)
				end
			end)
		end
	end
end

local function ensureCharactersSpawned(participants: { Player })
	for _, player in participants do
		local char = player.Character
		local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
		if not char or not hum or hum.Health <= 0 then
			task.spawn(function()
				if player.Parent then
					pcall(function()
						player:LoadCharacter()
					end)
				end
			end)
		end
	end

	-- Espera breve a que los personajes estén listos en Workspace
	local deadline = os.clock() + 4
	while os.clock() < deadline do
		local allReady = true
		for _, player in participants do
			if player.Parent then
				local char = player.Character
				if not char or not char:FindFirstChild("HumanoidRootPart") then
					allReady = false
					break
				end
			end
		end
		if allReady then
			break
		end
		task.wait(0.1)
	end
end

--------------------------------------------------------------------------------
-- Bucle principal de rondas
--------------------------------------------------------------------------------
local function runRoundLoop()
	GameModeValue.Value = currentMode

	while true do
		------------------------------------------------------------------------
		-- 1. WAITING: esperar jugadores suficientes
		------------------------------------------------------------------------
		setGlobalVision(false)
		SurvivorsAliveValue.Value = 0
		if #Players:GetPlayers() < getRequiredPlayers() then
			setPhase("Waiting", 0)
			while #Players:GetPlayers() < getRequiredPlayers() do
				task.wait(0.5)
			end
		end

		------------------------------------------------------------------------
		-- 2. INTERMISSION
		------------------------------------------------------------------------
		GameModeValue.Value = currentMode
		setGlobalVision(false)
		SurvivorsAliveValue.Value = 0
		setPhase("Intermission", GameConfig.INTERMISSION_TIME)

		local aborted = false
		for remaining = GameConfig.INTERMISSION_TIME, 1, -1 do
			if #Players:GetPlayers() < getRequiredPlayers() then
				aborted = true
				break
			end
			TimeLeftValue.Value = remaining
			task.wait(1)
		end

		if aborted then
			continue
		end

		------------------------------------------------------------------------
		-- 3. SELECCIÓN DE ROLES Y PREPARACIÓN
		------------------------------------------------------------------------
		local participants = Players:GetPlayers()
		if #participants < getRequiredPlayers() then
			continue
		end

		currentRoundId += 1
		local roundId = currentRoundId
		monsterDefeatedVictory = false
		table.clear(lastCatchTime)
		table.clear(minionRespawnReadyAt)

		for _, p in Players:GetPlayers() do
			p:SetAttribute("UsedReviveThisRound", false)
			p:SetAttribute("UsedApexThisRound", false)
			p:SetAttribute("HasShield", false)
			p:SetAttribute("IsRespawning", false)
		end

		ensureCharactersSpawned(participants)

		-- Filtrar jugadores que sigan conectados tras el spawn
		local activeParticipants: { Player } = {}
		for _, p in participants do
			if p.Parent then
				table.insert(activeParticipants, p)
			end
		end
		if #activeParticipants < getRequiredPlayers() then
			continue
		end

		isSoloTestRound = GameConfig.SOLO_TEST_MODE and (#activeParticipants == 1)

		local monsterPlayer = activeParticipants[math.random(1, #activeParticipants)]
		-- Soporte preparado para pase/producto Monstruo Alfa (10 R$)
		local monsterRole: string = "Monster"
		if monsterPlayer:GetAttribute("NextRoundApex") == true then
			monsterRole = "ApexMonster"
			monsterPlayer:SetAttribute("NextRoundApex", false)
		end

		for _, player in activeParticipants do
			if player == monsterPlayer then
				assignRole(player, monsterRole, {
					IsFrozen = true,
					IsGhost = false,
					FreezeAmmo = 0,
					HasShield = false,
				})
			else
				assignRole(player, "Survivor", {
					IsFrozen = false,
					IsGhost = false,
					FreezeAmmo = GameConfig.FREEZE_GUN_AMMO,
					HasShield = false,
				})
			end
		end

		setMainBoss(monsterPlayer)
		refreshSurvivorsAlive()

		------------------------------------------------------------------------
		-- 4. HIDING: Monstruo congelado mientras los sobrevivientes se esconden
		------------------------------------------------------------------------
		setGlobalVision(false)
		setPhase("Hiding", GameConfig.HIDE_TIME, {
			MonsterName = monsterPlayer.DisplayName,
			MonsterRole = monsterRole,
		})

		local modeLabel = if currentMode == "Survival" then "Supervivencia" else "Infección"
		local monsterRoleConfig = GameConfig.GetRoleConfig(monsterRole)
		local monsterDisplayName = if monsterRoleConfig then monsterRoleConfig.DisplayName else "Monstruo"
		for _, player in activeParticipants do
			if player == monsterPlayer then
				notifyPlayer(
					player,
					("Modo %s: ¡Eres el %s! Espera mientras se esconden..."):format(modeLabel, monsterDisplayName),
					"danger",
					4.5
				)
			else
				notifyPlayer(
					player,
					("Modo %s: ¡Escóndete! El Monstruo despierta en %ds"):format(modeLabel, GameConfig.HIDE_TIME),
					"info",
					4.5
				)
			end
		end

		for remaining = GameConfig.HIDE_TIME, 1, -1 do
			if #Players:GetPlayers() == 0 then
				aborted = true
				break
			end
			ensureMonsterExists()
			refreshSurvivorsAlive()
			TimeLeftValue.Value = remaining
			task.wait(1)
		end

		if aborted then
			resetAllPlayersToLobby(false)
			continue
		end

		------------------------------------------------------------------------
		-- 5. PLAYING: Liberar Monstruo + Visión Global inicial de 5 s
		------------------------------------------------------------------------
		for _, monster in getActiveMonsters() do
			setFrozen(monster, false)
		end

		setGlobalVision(true)
		setPhase("Playing", GameConfig.ROUND_TIME)
		notifyAll(
			("¡La caza ha comenzado! Visión del Monstruo activa por %ds"):format(GameConfig.INITIAL_VISION_TIME),
			"danger",
			4
		)

		-- Desactivar visión absoluta tras INITIAL_VISION_TIME segundos
		task.delay(GameConfig.INITIAL_VISION_TIME, function()
			if currentRoundId == roundId and currentPhase == "Playing" then
				setGlobalVision(false)
				for _, monster in getActiveMonsters() do
					notifyPlayer(monster, "Visión global terminada. ¡Usa tu oído para rastrear ruido!", "info", 3.5)
				end
			end
		end)

		local winner: "Survivors" | "Monsters" | "SoloTest" = "Survivors"

		for remaining = GameConfig.ROUND_TIME, 1, -1 do
			if #Players:GetPlayers() == 0 then
				aborted = true
				break
			end

			ensureMonsterExists()
			local aliveCount = refreshSurvivorsAlive()

			if monsterDefeatedVictory then
				winner = "Survivors"
				TimeLeftValue.Value = remaining
				break
			end

			if not isSoloTestRound and aliveCount == 0 then
				winner = "Monsters"
				TimeLeftValue.Value = remaining
				break
			end

			TimeLeftValue.Value = remaining
			-- Sub-ticks cortos para reaccionar de inmediato si el Monstruo es derrotado
			for _ = 1, 5 do
				task.wait(0.2)
				if monsterDefeatedVictory or #Players:GetPlayers() == 0 then
					break
				end
				if not isSoloTestRound and refreshSurvivorsAlive() == 0 then
					break
				end
			end
			if monsterDefeatedVictory then
				winner = "Survivors"
				break
			end
		end

		if aborted then
			setGlobalVision(false)
			setMainBoss(nil)
			resetAllPlayersToLobby(false)
			continue
		end

		if monsterDefeatedVictory then
			winner = "Survivors"
		elseif isSoloTestRound then
			winner = "SoloTest"
		elseif refreshSurvivorsAlive() == 0 then
			winner = "Monsters"
		else
			winner = "Survivors"
		end

		------------------------------------------------------------------------
		-- 6. POST_ROUND: Recompensas y limpieza
		------------------------------------------------------------------------
		setGlobalVision(false)
		setMainBoss(nil)
		for _, player in Players:GetPlayers() do
			setFrozen(player, false)
		end

		setPhase("PostRound", GameConfig.POST_ROUND_TIME, {
			Winner = winner,
			MonsterDefeated = monsterDefeatedVictory,
		})

		if winner == "Survivors" then
			local totalReward = GameConfig.WIN_SURVIVOR_REWARD
				+ (if monsterDefeatedVictory then GameConfig.MONSTER_DEFEAT_BONUS else 0)

			if monsterDefeatedVictory then
				notifyAll(
					("❄️ ¡EL MONSTRUO FUE DERROTADO! +%d Bananas (+%d bono) a los sobrevivientes"):format(
						GameConfig.WIN_SURVIVOR_REWARD,
						GameConfig.MONSTER_DEFEAT_BONUS
					),
					"success",
					5.5
				)
			else
				notifyAll(
					("¡Ganaron los Sobrevivientes! +%d Bananas a quienes sobrevivieron"):format(GameConfig.WIN_SURVIVOR_REWARD),
					"success",
					5
				)
			end

			for _, player in Players:GetPlayers() do
				if isAliveSurvivor(player) then
					local gained = GiveCoins(player, totalReward)
					local msg = if monsterDefeatedVictory
						then ("¡Monstruo derrotado! +%d Bananas"):format(gained)
						else ("¡Sobreviviste! +%d Bananas"):format(gained)
					notifyPlayer(player, msg, "reward", 4)
				end
			end
		elseif winner == "Monsters" then
			notifyAll(
				("¡Ganaron los Monstruos! +%d Bananas al bando cazador"):format(GameConfig.WIN_MONSTER_REWARD),
				"danger",
				5
			)
			for _, player in Players:GetPlayers() do
				local role = player:GetAttribute("Role")
				if typeof(role) == "string" and GameConfig.IsMonsterRole(role) then
					local gained = GiveCoins(player, GameConfig.WIN_MONSTER_REWARD)
					notifyPlayer(player, ("¡Victoria de caza! +%d Bananas"):format(gained), "reward", 4)
				end
			end
		else
			notifyAll("Prueba en solitario finalizada. Reiniciando ronda...", "info", 4)
		end

		for remaining = GameConfig.POST_ROUND_TIME, 1, -1 do
			if #Players:GetPlayers() == 0 then
				break
			end
			TimeLeftValue.Value = remaining
			task.wait(1)
		end

		-- Restaurar tamaños, atributos y personajes antes de alternar modo
		resetAllPlayersToLobby(true)
		currentMode = GameConfig.GetNextMode(currentMode)
		GameModeValue.Value = currentMode
		task.wait(1)
	end
end

--------------------------------------------------------------------------------
-- Ganchos internos en ServerStorage.RoundHooks (Bloque 3)
--------------------------------------------------------------------------------
local function findSafestPointFromMonsters(): Vector3
	local monsterPositions: { Vector3 } = {}
	for _, monster in getActiveMonsters() do
		local char = monster.Character
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if root and root:IsA("BasePart") then
			table.insert(monsterPositions, root.Position)
		end
	end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local exclude: { Instance } = {}
	for _, p in Players:GetPlayers() do
		if p.Character then
			table.insert(exclude, p.Character)
		end
	end
	rayParams.FilterDescendantsInstances = exclude

	local candidates: { Vector3 } = {}

	-- 1) SpawnLocations existentes en el mapa
	for _, desc in workspace:GetDescendants() do
		if desc:IsA("SpawnLocation") then
			table.insert(candidates, desc.Position + Vector3.new(0, 3, 0))
		end
	end

	-- 2) Anillo de puntos seguros alrededor del centro del mapa proyectados al suelo
	local center = Vector3.new(0, 0, 0)
	local baseplate = workspace:FindFirstChild("Baseplate")
	if baseplate and baseplate:IsA("BasePart") then
		center = Vector3.new(baseplate.Position.X, baseplate.Position.Y + baseplate.Size.Y * 0.5, baseplate.Position.Z)
	end

	for _, radius in { 35, 70, 110 } do
		for i = 1, 8 do
			local angle = (i / 8) * math.pi * 2
			local probeOrigin = Vector3.new(center.X + math.cos(angle) * radius, center.Y + 90, center.Z + math.sin(angle) * radius)
			local hit = workspace:Raycast(probeOrigin, Vector3.new(0, -140, 0), rayParams)
			if hit then
				table.insert(candidates, hit.Position + Vector3.new(0, 3, 0))
			end
		end
	end

	if #candidates == 0 then
		return center + Vector3.new(0, 5, 0)
	end

	if #monsterPositions == 0 then
		return candidates[math.random(1, #candidates)]
	end

	local bestPoint = candidates[1]
	local bestMinDist = -1
	for _, pt in candidates do
		local minDist = math.huge
		for _, mPos in monsterPositions do
			local d = (pt - mPos).Magnitude
			if d < minDist then
				minDist = d
			end
		end
		if minDist > bestMinDist then
			bestMinDist = minDist
			bestPoint = pt
		end
	end

	return bestPoint
end

local function revivePlayerInternal(player: Player): boolean
	if currentPhase ~= "Playing" or currentMode ~= "Survival" then
		return false
	end
	if not player.Parent or player:GetAttribute("Role") ~= "Ghost" then
		return false
	end

	local capturedRoundId = currentRoundId

	-- Asignar rol Survivor con escudo y 2 balas de Arma Congeladora
	assignRole(player, "Survivor", {
		IsFrozen = false,
		IsGhost = false,
		FreezeAmmo = 2,
		HasShield = true,
	})

	-- Recargar personaje para restaurar completamente apariencia, escala y colisiones
	pcall(function()
		player:LoadCharacter()
	end)

	local deadline = os.clock() + 3.5
	local char: Model? = nil
	local root: BasePart? = nil
	while os.clock() < deadline do
		if not player.Parent or currentRoundId ~= capturedRoundId then
			return false
		end
		local c = player.Character
		local r = if c then c:FindFirstChild("HumanoidRootPart") else nil
		if c and r and r:IsA("BasePart") then
			char = c
			root = r
			break
		end
		task.wait(0.05)
	end

	if char and root then
		local safePos = findSafestPointFromMonsters()
		root.CFrame = CFrame.new(safePos + Vector3.new(0, 2, 0))
		root.AssemblyLinearVelocity = Vector3.zero

		setAttributeOnPlayerAndCharacter(player, "FreezeAmmo", 2)
		setAttributeOnPlayerAndCharacter(player, "HasShield", true)

		local shield = Instance.new("ForceField")
		shield.Name = "ReviveShield"
		shield.Visible = true
		shield.Parent = char

		spawnEnergyBurst(safePos, Color3.fromRGB(80, 235, 175), Color3.fromRGB(255, 255, 255))

		task.delay(GameConfig.REVIVE_SHIELD_DURATION, function()
			if shield.Parent then
				shield:Destroy()
			end
			if player.Parent and currentRoundId == capturedRoundId then
				setAttributeOnPlayerAndCharacter(player, "HasShield", false)
			end
		end)
	end

	refreshSurvivorsAlive()
	notifyAll(("✨ ¡%s ha revivido con %ds de escudo!"):format(player.DisplayName, GameConfig.REVIVE_SHIELD_DURATION), "success", 4)
	return true
end

local function upgradeToApexInternal(player: Player): boolean
	if currentPhase ~= "Playing" or currentMode ~= "Infection" then
		return false
	end
	if not player.Parent or player:GetAttribute("Role") ~= "Minion" then
		return false
	end

	assignRole(player, "ApexMonster", {
		IsFrozen = false,
		IsGhost = false,
		FreezeAmmo = 0,
		HasShield = false,
	})

	-- Inicializa EMPEnergy para que AbilitiesManager lo recargue de inmediato
	local startEnergy = if GameConfig.SOLO_TEST_MODE and GameConfig.EMP_START_FULL_IN_SOLO
		then GameConfig.EMP_MAX_ENERGY
		else 0
	player:SetAttribute("EMPEnergy", startEnergy)

	local char = player.Character
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	if root and root:IsA("BasePart") then
		spawnEnergyBurst(root.Position, Color3.fromRGB(205, 65, 255), Color3.fromRGB(255, 215, 75))
	end

	if not mainBossPlayer or not mainBossPlayer.Parent or mainBossPlayer:GetAttribute("Role") ~= "ApexMonster" then
		setMainBoss(player)
	end

	notifyAll(("👑 ¡%s ha evolucionado a MONSTRUO ALFA!"):format(player.DisplayName), "danger", 5)
	return true
end

local function respawnMinionInternal(player: Player, delaySeconds: number): boolean
	if currentPhase ~= "Playing" or not player.Parent then
		return false
	end
	local role = player:GetAttribute("Role")
	if typeof(role) ~= "string" or not GameConfig.IsMonsterRole(role) then
		return false
	end
	if player:GetAttribute("IsRespawning") == true then
		return false
	end

	local capturedRoundId = currentRoundId
	local waitDelay = math.max(1, delaySeconds)

	setAttributeOnPlayerAndCharacter(player, "IsRespawning", true)
	setAttributeOnPlayerAndCharacter(player, "MonsterHealth", 0)
	if player == mainBossPlayer then
		BossHealthValue.Value = 0
	end
	setFrozen(player, true)

	-- Ocultar e inmovilizar brevemente mientras espera su respawn
	local char = player.Character
	if char then
		for _, desc in char:GetDescendants() do
			if desc:IsA("BasePart") then
				desc.Transparency = 1
				desc.CanCollide = false
				desc.CanTouch = false
				desc.CanQuery = false
			elseif desc:IsA("Decal") or desc:IsA("Texture") then
				desc.Transparency = 1
			end
		end
	end

	notifyPlayer(player, ("❄️ Fuiste derribado. Reapareces en %ds..."):format(math.ceil(waitDelay)), "info", 3.5)

	task.delay(waitDelay, function()
		if currentRoundId ~= capturedRoundId or currentPhase ~= "Playing" or not player.Parent then
			return
		end
		local currentRole = player:GetAttribute("Role")
		if typeof(currentRole) ~= "string" or not GameConfig.IsMonsterRole(currentRole) then
			return
		end

		setAttributeOnPlayerAndCharacter(player, "IsRespawning", false)
		assignRole(player, currentRole, {
			IsFrozen = false,
			IsGhost = false,
			FreezeAmmo = 0,
			HasShield = false,
		})

		pcall(function()
			player:LoadCharacter()
		end)

		if player == mainBossPlayer then
			syncBossBarFromPlayer(player)
		end
		notifyPlayer(player, "¡Has reaparecido con vida completa!", "success", 3)
	end)

	return true
end

local function triggerMonsterDefeatedVictoryInternal(_defeatedBy: Player?): boolean
	if currentPhase ~= "Playing" or currentMode ~= "Survival" or monsterDefeatedVictory then
		return false
	end
	monsterDefeatedVictory = true
	BossHealthValue.Value = 0
	return true
end

local function setBossHealthInternal(player: Player, newHealth: number): number
	if not player.Parent then
		return 0
	end
	local maxHpAttr = player:GetAttribute("MonsterMaxHealth")
	local maxHp = if typeof(maxHpAttr) == "number" and maxHpAttr > 0 then maxHpAttr else 100
	local clamped = math.clamp(math.floor(newHealth + 0.5), 0, maxHp)

	setAttributeOnPlayerAndCharacter(player, "MonsterHealth", clamped)

	local char = player.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	if hum and hum.Health > 0 then
		-- Mantenemos al menos 1 HP en Humanoid si no murió para no activar Humanoid.Died de forma inesperada
		if clamped > 0 then
			hum.Health = clamped
		end
	end

	if player == mainBossPlayer then
		BossHealthValue.Value = clamped
	end
	return clamped
end

-- Exponer ganchos en ServerStorage.RoundHooks
do
	local hooksFolder = getOrCreateFolder(ServerStorage, "RoundHooks")

	local function registerHook(name: string, callback: (...any) -> ...any)
		local existing = hooksFolder:FindFirstChild(name)
		if existing then
			existing:Destroy()
		end
		local fn = Instance.new("BindableFunction")
		fn.Name = name
		fn.OnInvoke = callback
		fn.Parent = hooksFolder
	end

	registerHook("RevivePlayer", revivePlayerInternal)
	registerHook("UpgradeToApex", upgradeToApexInternal)
	registerHook("RespawnMinion", respawnMinionInternal)
	registerHook("TriggerMonsterDefeatedVictory", triggerMonsterDefeatedVictoryInternal)
	registerHook("AwardCoins", GiveCoins)
	registerHook("SetBossHealth", setBossHealthInternal)
end

task.spawn(runRoundLoop)
