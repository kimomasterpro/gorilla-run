--!strict
--[[
	AbilitiesManager.server.luau
	Autoridad en servidor para habilidades del Bloque 2:
	- Pulso EMP de Monster / ApexMonster (energía, apagón de Lighting/Workspace,
	  interferencia de minimapa y visión EMP en paralelo).
	- Fantasmas de Apoyo: GhostPing (marca al Monstruo más cercano en minimapa)
	  y GhostLight (orbe de luz anti-apagón).

	Rojo: src/server/AbilitiesManager.server.luau -> ServerScriptService.Server.AbilitiesManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Helpers para crear/reutilizar Remotes y RoundState sin condiciones de carrera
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

local function getOrCreateBoolValue(parent: Instance, name: string, defaultValue: boolean): BoolValue
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("BoolValue") then
		return existing
	end
	local val = Instance.new("BoolValue")
	val.Name = name
	val.Value = defaultValue
	val.Parent = parent
	return val
end

local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")
local TriggerEMP = getOrCreateRemoteEvent(remotesFolder, "TriggerEMP")
local GhostPing = getOrCreateRemoteEvent(remotesFolder, "GhostPing")
local GhostLight = getOrCreateRemoteEvent(remotesFolder, "GhostLight")
local EMPActivated = getOrCreateRemoteEvent(remotesFolder, "EMPActivated")
local MonsterPinged = getOrCreateRemoteEvent(remotesFolder, "MonsterPinged")
local ShowNotification = getOrCreateRemoteEvent(remotesFolder, "ShowNotification")

local roundStateFolder = getOrCreateFolder(ReplicatedStorage, "RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue
local EMPBlackoutActiveValue = getOrCreateBoolValue(roundStateFolder, "EMPBlackoutActive", false)
local EMPMinimapJammedValue = getOrCreateBoolValue(roundStateFolder, "EMPMinimapJammed", false)
local EMPVisionActiveValue = getOrCreateBoolValue(roundStateFolder, "EMPVisionActive", false)

-- Carpeta dedicada en Workspace para las orbes de luz de fantasmas (leída también por el Minimapa)
local ghostLightsFolder = getOrCreateFolder(workspace, "GhostSupportOrbs")

--------------------------------------------------------------------------------
-- Estado interno del EMP y habilidades de fantasma
--------------------------------------------------------------------------------
type LightingSnapshot = {
	Brightness: number,
	Ambient: Color3,
	OutdoorAmbient: Color3,
	FogEnd: number,
	FogStart: number,
	FogColor: Color3,
}

local empActive = false
local empSessionId = 0
local savedLighting: LightingSnapshot? = nil
local baseLighting: LightingSnapshot? = nil
local activeLightingTween: Tween? = nil
local disabledWorkspaceLights: { [Light]: boolean } = {}

local ghostPingReadyAt: { [Player]: number } = {}
local ghostPingThrottleAt: { [Player]: number } = {}
local ghostLightReadyAt: { [Player]: number } = {}

--------------------------------------------------------------------------------
-- Utilidades de notificación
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

--------------------------------------------------------------------------------
-- Gestión de apagón en Lighting y luces de Workspace
--------------------------------------------------------------------------------
local function cancelLightingTween()
	if activeLightingTween then
		activeLightingTween:Cancel()
		activeLightingTween = nil
	end
end

local function isProtectedLight(light: Light): boolean
	if light:GetAttribute("IsGhostLight") == true then
		return true
	end
	if light:IsDescendantOf(ghostLightsFolder) then
		return true
	end
	local serverFx = workspace:FindFirstChild("RoundServerFX")
	if serverFx and light:IsDescendantOf(serverFx) then
		return true
	end
	return false
end

local function captureCurrentLighting(): LightingSnapshot
	return {
		Brightness = Lighting.Brightness,
		Ambient = Lighting.Ambient,
		OutdoorAmbient = Lighting.OutdoorAmbient,
		FogEnd = Lighting.FogEnd,
		FogStart = Lighting.FogStart,
		FogColor = Lighting.FogColor,
	}
end

local function refreshBaseLighting(): boolean
	-- Si no hay un apagón EMP activo, actualizamos la iluminación base del mapa actual
	if not empActive then
		cancelLightingTween()
		savedLighting = nil
		baseLighting = captureCurrentLighting()
	end
	return true
end

do
	local abilityHooks = getOrCreateFolder(ServerStorage, "AbilityHooks")
	local existing = abilityHooks:FindFirstChild("RefreshBaseLighting")
	if existing then
		existing:Destroy()
	end
	local fn = Instance.new("BindableFunction")
	fn.Name = "RefreshBaseLighting"
	fn.OnInvoke = refreshBaseLighting
	fn.Parent = abilityHooks
	baseLighting = captureCurrentLighting()
end

local function applyEMPBlackout()
	-- Guardamos la iluminación base del mapa actual antes de oscurecer
	if savedLighting == nil then
		savedLighting = baseLighting or captureCurrentLighting()
	end

	-- Apagamos temporalmente todas las luces del mapa excepto bengalas/orbes de fantasma
	for _, descendant in workspace:GetDescendants() do
		if descendant:IsA("PointLight") or descendant:IsA("SpotLight") or descendant:IsA("SurfaceLight") then
			if descendant.Enabled and not isProtectedLight(descendant) then
				disabledWorkspaceLights[descendant] = true
				descendant.Enabled = false
			end
		end
	end

	-- Oscurecimiento dramático con niebla cerrada de terror
	cancelLightingTween()
	local darkenTween = TweenService:Create(
		Lighting,
		TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{
			Brightness = 0.05,
			Ambient = Color3.fromRGB(4, 4, 8),
			OutdoorAmbient = Color3.fromRGB(5, 5, 10),
			FogStart = 6,
			FogEnd = 42,
			FogColor = Color3.fromRGB(4, 5, 10),
		}
	)
	activeLightingTween = darkenTween
	darkenTween:Play()
end

local function restoreEMPBlackout(smooth: boolean)
	-- Restauramos luces del mapa
	for light in disabledWorkspaceLights do
		if light.Parent ~= nil then
			light.Enabled = true
		end
	end
	table.clear(disabledWorkspaceLights)

	-- Restauramos Lighting original
	local snapshot = savedLighting
	if snapshot then
		savedLighting = nil
		cancelLightingTween()
		if smooth then
			local restoreTween = TweenService:Create(
				Lighting,
				TweenInfo.new(1.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{
					Brightness = snapshot.Brightness,
					Ambient = snapshot.Ambient,
					OutdoorAmbient = snapshot.OutdoorAmbient,
					FogStart = snapshot.FogStart,
					FogEnd = snapshot.FogEnd,
					FogColor = snapshot.FogColor,
				}
			)
			activeLightingTween = restoreTween
			restoreTween:Play()
		else
			Lighting.Brightness = snapshot.Brightness
			Lighting.Ambient = snapshot.Ambient
			Lighting.OutdoorAmbient = snapshot.OutdoorAmbient
			Lighting.FogStart = snapshot.FogStart
			Lighting.FogEnd = snapshot.FogEnd
			Lighting.FogColor = snapshot.FogColor
		end
	end
end

local function stopActiveEMP(smoothRestore: boolean)
	empSessionId += 1
	empActive = false
	EMPBlackoutActiveValue.Value = false
	EMPMinimapJammedValue.Value = false
	EMPVisionActiveValue.Value = false
	restoreEMPBlackout(smoothRestore)
end

local function clearGhostLights()
	for _, child in ghostLightsFolder:GetChildren() do
		child:Destroy()
	end
end

--------------------------------------------------------------------------------
-- Inicialización y recarga de energía EMP
--------------------------------------------------------------------------------
local function getInitialEMPEnergy(): number
	if GameConfig.SOLO_TEST_MODE and GameConfig.EMP_START_FULL_IN_SOLO then
		return GameConfig.EMP_MAX_ENERGY
	end
	return 0
end

local function initializeEMPEnergyForRound()
	local initialEnergy = getInitialEMPEnergy()
	for _, player in Players:GetPlayers() do
		local role = player:GetAttribute("Role")
		if typeof(role) == "string" and GameConfig.CanUseEMP(role) then
			player:SetAttribute("EMPEnergy", initialEnergy)
		else
			player:SetAttribute("EMPEnergy", 0)
		end
	end
end

local function resetCooldowns()
	table.clear(ghostPingReadyAt)
	table.clear(ghostPingThrottleAt)
	table.clear(ghostLightReadyAt)
	for _, player in Players:GetPlayers() do
		player:SetAttribute("GhostPingReadyAt", 0)
		player:SetAttribute("GhostLightReadyAt", 0)
	end
end

PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase == "Hiding" then
		stopActiveEMP(false)
		clearGhostLights()
		resetCooldowns()
		initializeEMPEnergyForRound()
	elseif newPhase == "Playing" then
		-- Asegura que cualquier Monstruo sin atributo inicializado arranque correctamente
		local initialEnergy = getInitialEMPEnergy()
		for _, player in Players:GetPlayers() do
			local role = player:GetAttribute("Role")
			if typeof(role) == "string" and GameConfig.CanUseEMP(role) then
				local current = player:GetAttribute("EMPEnergy")
				if typeof(current) ~= "number" then
					player:SetAttribute("EMPEnergy", initialEnergy)
				end
			end
		end
	else
		-- Waiting, Intermission o PostRound: restaurar luces, apagar EMP y limpiar orbes
		stopActiveEMP(false)
		clearGhostLights()
		resetCooldowns()
		for _, player in Players:GetPlayers() do
			player:SetAttribute("EMPEnergy", 0)
		end
	end
end)

-- Si un jugador cambia a Monster/ApexMonster a mitad de ronda (p. ej. reemplazo por desconexión)
local function bindPlayer(player: Player)
	player:SetAttribute("EMPEnergy", 0)
	player:SetAttribute("GhostPingReadyAt", 0)
	player:SetAttribute("GhostLightReadyAt", 0)

	player:GetAttributeChangedSignal("Role"):Connect(function()
		local role = player:GetAttribute("Role")
		if typeof(role) == "string" and GameConfig.CanUseEMP(role) then
			local current = player:GetAttribute("EMPEnergy")
			if typeof(current) ~= "number" or current < 0 then
				player:SetAttribute("EMPEnergy", getInitialEMPEnergy())
			end
		else
			player:SetAttribute("EMPEnergy", 0)
		end
	end)
end

Players.PlayerAdded:Connect(bindPlayer)
Players.PlayerRemoving:Connect(function(player: Player)
	ghostPingReadyAt[player] = nil
	ghostPingThrottleAt[player] = nil
	ghostLightReadyAt[player] = nil
end)
for _, existingPlayer in Players:GetPlayers() do
	bindPlayer(existingPlayer)
end

-- Bucle de recarga pasiva de EMPEnergy durante Playing (cada 0.2 s para eficiencia de red)
task.spawn(function()
	local STEP = 0.2
	while true do
		local dt = task.wait(STEP)
		if PhaseValue.Value ~= "Playing" then
			continue
		end

		for _, player in Players:GetPlayers() do
			local role = player:GetAttribute("Role")
			if typeof(role) ~= "string" or not GameConfig.CanUseEMP(role) then
				continue
			end
			if player:GetAttribute("IsGhost") == true then
				continue
			end

			local currentAttr = player:GetAttribute("EMPEnergy")
			local current = if typeof(currentAttr) == "number" then currentAttr else 0
			if current < GameConfig.EMP_MAX_ENERGY then
				local updated = math.min(GameConfig.EMP_MAX_ENERGY, current + GameConfig.EMP_PASSIVE_RATE * dt)
				player:SetAttribute("EMPEnergy", updated)
			end
		end
	end
end)

--------------------------------------------------------------------------------
-- RemoteEvent: TriggerEMP (Pulso EMP del Monstruo)
--------------------------------------------------------------------------------
TriggerEMP.OnServerEvent:Connect(function(player: Player)
	if PhaseValue.Value ~= "Playing" then
		return
	end
	local role = player:GetAttribute("Role")
	if typeof(role) ~= "string" or not GameConfig.CanUseEMP(role) then
		return
	end
	if player:GetAttribute("IsFrozen") == true or player:GetAttribute("IsGhost") == true then
		return
	end
	if empActive then
		notifyPlayer(player, "Ya hay un Pulso EMP activo.", "info", 2)
		return
	end

	local energyAttr = player:GetAttribute("EMPEnergy")
	local energy = if typeof(energyAttr) == "number" then energyAttr else 0
	if energy < GameConfig.EMP_MAX_ENERGY then
		return
	end

	-- Consumir energía y activar las 3 fases en paralelo
	player:SetAttribute("EMPEnergy", 0)
	empSessionId += 1
	local sessionId = empSessionId
	empActive = true

	EMPBlackoutActiveValue.Value = true
	EMPMinimapJammedValue.Value = true
	EMPVisionActiveValue.Value = true
	applyEMPBlackout()

	EMPActivated:FireAllClients({
		TriggeredBy = player,
		BlackoutDuration = GameConfig.EMP_BLACKOUT_DURATION,
		MinimapJamDuration = GameConfig.EMP_MINIMAP_JAM_DURATION,
		VisionDuration = GameConfig.EMP_VISION_DURATION,
	})
	notifyAll("⚡ ¡PULSO EMP ACTIVADO! Apagón total y minimapa interferido", "danger", 4.5)

	-- 1) Visión EMP (4 s)
	task.delay(GameConfig.EMP_VISION_DURATION, function()
		if empSessionId == sessionId then
			EMPVisionActiveValue.Value = false
		end
	end)

	-- 2) Interferencia de minimapa (5 s)
	task.delay(GameConfig.EMP_MINIMAP_JAM_DURATION, function()
		if empSessionId == sessionId then
			EMPMinimapJammedValue.Value = false
		end
	end)

	-- 3) Apagón global (10 s) y restauración suave
	task.delay(GameConfig.EMP_BLACKOUT_DURATION, function()
		if empSessionId == sessionId then
			stopActiveEMP(true)
			notifyAll("💡 La energía del mapa se ha restablecido.", "info", 3)
		end
	end)
end)

--------------------------------------------------------------------------------
-- RemoteEvent: GhostPing (Marcar al Monstruo más cercano en el minimapa)
--------------------------------------------------------------------------------
GhostPing.OnServerEvent:Connect(function(player: Player)
	if PhaseValue.Value ~= "Playing" then
		return
	end
	if player:GetAttribute("Role") ~= "Ghost" or player:GetAttribute("IsGhost") ~= true then
		return
	end

	local now = os.clock()
	if now < (ghostPingThrottleAt[player] or 0) then
		return
	end
	ghostPingThrottleAt[player] = now + 0.75

	if EMPMinimapJammedValue.Value then
		notifyPlayer(player, "⚡ Interferencia EMP activa: no puedes marcar al Monstruo ahora.", "danger", 2.5)
		return
	end

	if now < (ghostPingReadyAt[player] or 0) then
		return
	end

	local ghostChar = player.Character
	local ghostRoot = if ghostChar then ghostChar:FindFirstChild("HumanoidRootPart") else nil
	if not ghostRoot or not ghostRoot:IsA("BasePart") then
		return
	end

	local ghostPos = ghostRoot.Position
	local closestMonster: Player? = nil
	local closestPos: Vector3? = nil
	local closestDistance = GameConfig.GHOST_PING_RANGE

	for _, candidate in Players:GetPlayers() do
		if candidate == player then
			continue
		end
		local candidateRole = candidate:GetAttribute("Role")
		if typeof(candidateRole) ~= "string" or not GameConfig.IsMonsterRole(candidateRole) then
			continue
		end
		local monsterChar = candidate.Character
		local monsterHum = if monsterChar then monsterChar:FindFirstChildOfClass("Humanoid") else nil
		local monsterRoot = if monsterChar then monsterChar:FindFirstChild("HumanoidRootPart") else nil
		if not monsterHum or monsterHum.Health <= 0 or not monsterRoot or not monsterRoot:IsA("BasePart") then
			continue
		end

		local dist = (ghostPos - monsterRoot.Position).Magnitude
		if dist <= closestDistance then
			closestDistance = dist
			closestMonster = candidate
			closestPos = monsterRoot.Position
		end
	end

	if not closestMonster or not closestPos then
		notifyPlayer(
			player,
			("Ningún Monstruo a menos de %d studs. ¡Acércate más!"):format(GameConfig.GHOST_PING_RANGE),
			"info",
			2.5
		)
		return
	end

	ghostPingReadyAt[player] = now + GameConfig.GHOST_PING_COOLDOWN
	player:SetAttribute("GhostPingReadyAt", workspace:GetServerTimeNow() + GameConfig.GHOST_PING_COOLDOWN)

	MonsterPinged:FireAllClients({
		Position = closestPos,
		Target = closestMonster,
		Duration = GameConfig.GHOST_PING_DURATION,
		PingedBy = player,
	})
	notifyAll("📡 ¡Un Fantasma marcó la ubicación del Monstruo en el minimapa!", "info", 3)
end)

--------------------------------------------------------------------------------
-- RemoteEvent: GhostLight (Orbe de luz anti-apagón)
--------------------------------------------------------------------------------
GhostLight.OnServerEvent:Connect(function(player: Player)
	if PhaseValue.Value ~= "Hiding" and PhaseValue.Value ~= "Playing" then
		return
	end
	if player:GetAttribute("Role") ~= "Ghost" or player:GetAttribute("IsGhost") ~= true then
		return
	end

	local now = os.clock()
	if now < (ghostLightReadyAt[player] or 0) then
		return
	end

	local ghostChar = player.Character
	local ghostRoot = if ghostChar then ghostChar:FindFirstChild("HumanoidRootPart") else nil
	if not ghostRoot or not ghostRoot:IsA("BasePart") then
		return
	end

	ghostLightReadyAt[player] = now + GameConfig.GHOST_LIGHT_COOLDOWN
	player:SetAttribute("GhostLightReadyAt", workspace:GetServerTimeNow() + GameConfig.GHOST_LIGHT_COOLDOWN)

	local spawnPos = ghostRoot.Position + Vector3.new(0, 1.5, 0)

	local orb = Instance.new("Part")
	orb.Name = "GhostLightOrb_" .. player.Name
	orb.Shape = Enum.PartType.Ball
	orb.Size = Vector3.one * 0.4
	orb.Material = Enum.Material.Neon
	orb.Color = Color3.fromRGB(255, 232, 125)
	orb.Transparency = 0.1
	orb.Anchored = true
	orb.CanCollide = false
	orb.CanQuery = false
	orb.CanTouch = false
	orb.CastShadow = false
	orb.Position = spawnPos
	orb:SetAttribute("IsGhostLight", true)
	orb.Parent = ghostLightsFolder

	local pointLight = Instance.new("PointLight")
	pointLight.Color = Color3.fromRGB(255, 240, 165)
	pointLight.Brightness = 3.2
	pointLight.Range = GameConfig.GHOST_LIGHT_RANGE
	pointLight.Shadows = false
	pointLight:SetAttribute("IsGhostLight", true)
	pointLight.Parent = orb

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(Color3.fromRGB(255, 244, 175), Color3.fromRGB(255, 195, 85))
	emitter.LightEmission = 1
	emitter.Rate = 14
	emitter.Lifetime = NumberRange.new(0.8, 1.4)
	emitter.Speed = NumberRange.new(1.5, 3.5)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = orb

	TweenService:Create(orb, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = Vector3.one * 2.1,
	}):Play()

	notifyPlayer(
		player,
		("✨ Luz de apoyo invocada (%ds)"):format(GameConfig.GHOST_LIGHT_DURATION),
		"success",
		2.5
	)

	-- Desvanecimiento suave al final de GHOST_LIGHT_DURATION
	local fadeDuration = 0.8
	local stayTime = math.max(0.1, GameConfig.GHOST_LIGHT_DURATION - fadeDuration)
	task.delay(stayTime, function()
		if not orb.Parent then
			return
		end
		emitter.Enabled = false
		TweenService:Create(orb, TweenInfo.new(fadeDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Size = Vector3.one * 0.1,
			Transparency = 1,
		}):Play()
		TweenService:Create(pointLight, TweenInfo.new(fadeDuration, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Brightness = 0,
		}):Play()
		Debris:AddItem(orb, fadeDuration + 0.1)
	end)
end)
