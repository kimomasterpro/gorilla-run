--!strict
--[[
	CombatManager.server.luau
	Autoridad en servidor para el Arma Congeladora de los Sobrevivientes (Bloque 3).

	Responsabilidades:
	- Remotes: FireFreezeGun, FreezeBeamFired, MonsterFrozenEffect.
	- Validación anti-exploit (fase, rol, munición, cooldown y origen cercano a la cabeza).
	- Spherecast tolerante en servidor (FREEZE_GUN_HIT_RADIUS y FREEZE_GUN_RANGE).
	- Daño, congelamiento de 3 s a Monstruo/Alfa, derribo de Minion en 1 tiro (+10 Bananas)
	  y derrota del Boss (Victoria con bono en Survival / +30 Bananas y respawn de 10 s en Infection).

	Rojo: src/server/CombatManager.server.luau -> ServerScriptService.Server.CombatManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Helpers para Remotes y RoundState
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
local FireFreezeGun = getOrCreateRemoteEvent(remotesFolder, "FireFreezeGun")
local FreezeBeamFired = getOrCreateRemoteEvent(remotesFolder, "FreezeBeamFired")
local MonsterFrozenEffect = getOrCreateRemoteEvent(remotesFolder, "MonsterFrozenEffect")
local ShowNotification = getOrCreateRemoteEvent(remotesFolder, "ShowNotification")

local roundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue
local GameModeValue = roundStateFolder:WaitForChild("GameMode") :: StringValue

local hooksFolder = ServerStorage:WaitForChild("RoundHooks")
local RespawnMinionHook = hooksFolder:WaitForChild("RespawnMinion") :: BindableFunction
local TriggerMonsterDefeatedVictoryHook = hooksFolder:WaitForChild("TriggerMonsterDefeatedVictory") :: BindableFunction
local AwardCoinsHook = hooksFolder:WaitForChild("AwardCoins") :: BindableFunction
local SetBossHealthHook = hooksFolder:WaitForChild("SetBossHealth") :: BindableFunction

--------------------------------------------------------------------------------
-- Constantes y estado interno
--------------------------------------------------------------------------------
local DEFAULT_BASE_WALK_SPEED = 12
local MAX_ORIGIN_OFFSET_FROM_HEAD = 16

local lastFireTime: { [Player]: number } = {}
local stunTokens: { [Player]: number } = {}

--------------------------------------------------------------------------------
-- Utilidades
--------------------------------------------------------------------------------
local function notifyPlayer(player: Player, text: string, kind: string?, duration: number?)
	if player.Parent then
		ShowNotification:FireClient(player, {
			Text = text,
			Kind = kind or "info",
			Duration = duration or 3,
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

local function isFiniteVector(v: Vector3): boolean
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z
		and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

local function setMonsterFreezeState(target: Player, frozen: boolean)
	target:SetAttribute("IsFrozen", frozen)
	local char = target.Character
	if not char then
		return
	end
	char:SetAttribute("IsFrozen", frozen)

	local root = char:FindFirstChild("HumanoidRootPart")
	local hum = char:FindFirstChildOfClass("Humanoid")

	if root and root:IsA("BasePart") then
		if frozen then
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
		end
		root.Anchored = frozen
	end

	if hum then
		if frozen then
			hum.WalkSpeed = 0
		else
			local multAttr = target:GetAttribute("SpeedMultiplier")
			local mult = if typeof(multAttr) == "number" and multAttr > 0 then multAttr else 1
			hum.WalkSpeed = DEFAULT_BASE_WALK_SPEED * mult
		end
	end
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

local function buildSpherecastParams(shooter: Player): RaycastParams
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true

	local exclude: { Instance } = {}
	if shooter.Character then
		table.insert(exclude, shooter.Character)
	end

	-- Excluir efectos, orbes, fantasmas, personajes en respawn y sobrevivientes aliados
	for _, folderName in { "RoundServerFX", "GhostSupportOrbs" } do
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
-- Limpieza al cambiar de fase o desconexión
--------------------------------------------------------------------------------
PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase ~= "Playing" then
		table.clear(lastFireTime)
		table.clear(stunTokens)
		for _, player in Players:GetPlayers() do
			player:SetAttribute("FreezeGunReadyAt", 0)
		end
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	lastFireTime[player] = nil
	stunTokens[player] = nil
end)

--------------------------------------------------------------------------------
-- RemoteEvent: FireFreezeGun
--------------------------------------------------------------------------------
FireFreezeGun.OnServerEvent:Connect(function(player: Player, aimOrigin: any, aimDirection: any)
	-- 1) Validaciones estrictas de tipo y estado
	if typeof(aimOrigin) ~= "Vector3" or typeof(aimDirection) ~= "Vector3" then
		return
	end
	if not isFiniteVector(aimOrigin) or not isFiniteVector(aimDirection) or aimDirection.Magnitude < 1e-3 then
		return
	end
	if PhaseValue.Value ~= "Playing" then
		return
	end
	if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true or player:GetAttribute("IsFrozen") == true then
		return
	end

	local now = os.clock()
	if now < (lastFireTime[player] or 0) + GameConfig.FREEZE_GUN_COOLDOWN then
		return
	end

	local ammoAttr = player:GetAttribute("FreezeAmmo")
	local ammo = if typeof(ammoAttr) == "number" then ammoAttr else 0
	if ammo <= 0 then
		return
	end

	local char = player.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	local head = if char then char:FindFirstChild("Head") else nil
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	if not char or not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
		return
	end

	-- 2) Validación anti-exploit del origen del disparo (cercano a la cabeza/cámara)
	local referencePos = if head and head:IsA("BasePart") then head.Position else (root.Position + Vector3.new(0, 1.5, 0))
	if (aimOrigin - referencePos).Magnitude > MAX_ORIGIN_OFFSET_FROM_HEAD then
		return
	end

	local unitDir = aimDirection.Unit

	-- 3) Consumir bala y aplicar cooldown
	local newAmmo = math.max(0, ammo - 1)
	player:SetAttribute("FreezeAmmo", newAmmo)
	char:SetAttribute("FreezeAmmo", newAmmo)
	lastFireTime[player] = now
	player:SetAttribute("FreezeGunReadyAt", workspace:GetServerTimeNow() + GameConfig.FREEZE_GUN_COOLDOWN)

	-- 4) Spherecast autoritativo en servidor
	local castParams = buildSpherecastParams(player)
	local result = workspace:Spherecast(
		aimOrigin,
		GameConfig.FREEZE_GUN_HIT_RADIUS,
		unitDir * GameConfig.FREEZE_GUN_RANGE,
		castParams
	)

	local endPos = if result then result.Position else (aimOrigin + unitDir * GameConfig.FREEZE_GUN_RANGE)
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

	-- 5) Replicar rayo de hielo a todos los clientes
	FreezeBeamFired:FireAllClients({
		Shooter = player,
		StartPos = referencePos + unitDir * 1.2,
		EndPos = endPos,
		HitMonster = hitMonster ~= nil,
	})

	if not hitMonster then
		return
	end

	-- 6) Aplicar daño y efectos al objetivo alcanzado
	local targetRole = hitMonster:GetAttribute("Role") :: string
	local targetChar = hitMonster.Character
	local targetRoot = if targetChar then targetChar:FindFirstChild("HumanoidRootPart") else nil
	local targetPos = if targetRoot and targetRoot:IsA("BasePart") then targetRoot.Position else endPos

	local currentHpAttr = hitMonster:GetAttribute("MonsterHealth")
	local roleCfg = GameConfig.GetRoleConfig(targetRole)
	local fallbackHp = if roleCfg then roleCfg.MaxHealth else 100
	local currentHp = if typeof(currentHpAttr) == "number" then currentHpAttr else fallbackHp
	local remainingHp: number = SetBossHealthHook:Invoke(hitMonster, currentHp - GameConfig.FREEZE_GUN_DAMAGE)

	if targetRole == "Minion" then
		if remainingHp <= 0 then
			local gained: number = AwardCoinsHook:Invoke(player, GameConfig.FREEZE_GUN_MINION_KILL_REWARD)
			notifyPlayer(
				player,
				("❄️ ¡Derribaste al Infectado %s! +%d Bananas"):format(hitMonster.DisplayName, gained),
				"reward",
				3.5
			)
			MonsterFrozenEffect:FireAllClients({
				Target = hitMonster,
				Position = targetPos,
				Duration = 1.2,
				Shattered = true,
			})
			local respawnDelay = if roleCfg and roleCfg.RespawnDelay then roleCfg.RespawnDelay else 6
			RespawnMinionHook:Invoke(hitMonster, respawnDelay)
		end
		return
	end

	-- Monster o ApexMonster
	if remainingHp <= 0 then
		MonsterFrozenEffect:FireAllClients({
			Target = hitMonster,
			Position = targetPos,
			Duration = 1.8,
			Shattered = true,
		})

		if GameModeValue.Value == "Survival" then
			TriggerMonsterDefeatedVictoryHook:Invoke(player)
		else
			-- Modo Infection: +30 Bananas al tirador y respawn tras INFECTION_BOSS_RESPAWN_DELAY s
			local gained: number = AwardCoinsHook:Invoke(player, GameConfig.FREEZE_GUN_INFECTION_BOSS_REWARD)
			notifyPlayer(
				player,
				("❄️ ¡Derribaste al Monstruo %s! +%d Bananas"):format(hitMonster.DisplayName, gained),
				"reward",
				4
			)
			notifyAll(
				("❄️ ¡%s congeló y derribó a %s! Reaparece en %ds"):format(
					player.DisplayName,
					hitMonster.DisplayName,
					GameConfig.INFECTION_BOSS_RESPAWN_DELAY
				),
				"success",
				4
			)
			RespawnMinionHook:Invoke(hitMonster, GameConfig.INFECTION_BOSS_RESPAWN_DELAY)
		end
		return
	end

	-- Congelamiento temporal de FREEZE_GUN_STUN_DURATION segundos
	local nextToken = (stunTokens[hitMonster] or 0) + 1
	stunTokens[hitMonster] = nextToken
	setMonsterFreezeState(hitMonster, true)

	MonsterFrozenEffect:FireAllClients({
		Target = hitMonster,
		Position = targetPos,
		Duration = GameConfig.FREEZE_GUN_STUN_DURATION,
		Shattered = false,
	})

	notifyPlayer(
		player,
		("❄️ ¡Impacto congelante! (-%d HP · %ds congelado)"):format(
			GameConfig.FREEZE_GUN_DAMAGE,
			GameConfig.FREEZE_GUN_STUN_DURATION
		),
		"success",
		2.8
	)
	notifyPlayer(
		hitMonster,
		("❄️ ¡Te congelaron por %ds! (%d HP restantes)"):format(GameConfig.FREEZE_GUN_STUN_DURATION, remainingHp),
		"danger",
		2.8
	)

	task.delay(GameConfig.FREEZE_GUN_STUN_DURATION, function()
		if stunTokens[hitMonster] ~= nextToken then
			return
		end
		if PhaseValue.Value ~= "Playing" or not hitMonster.Parent then
			return
		end
		if hitMonster:GetAttribute("IsRespawning") == true then
			return
		end
		setMonsterFreezeState(hitMonster, false)
	end)
end)
