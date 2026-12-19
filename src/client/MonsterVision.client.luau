--!strict
--[[
	MonsterVision.client.luau
	Visión absoluta inicial (5 s) y detección por radio de escucha para roles Monstruo.

	Comportamiento:
	- Solo activo si el jugador local es Monster, ApexMonster o Minion en fase Playing.
	- GlobalVisionActive == true: Highlight rojo brillante visible a través de paredes
	  a todos los Survivor vivos del mapa.
	- GlobalVisionActive == false: detecta Survivor dentro de HEARING_RADIUS que
	  superen NOISE_SPEED_THRESHOLD o estén en el aire/saltando, mostrando un Highlight
	  blanco/naranja tenue durante NOISE_LINGER_TIME segundos y desvaneciéndolo suavemente.
	- Limpia todos los Highlight al cambiar de rol o terminar la ronda.

	Rojo: src/client/MonsterVision.client.luau -> StarterPlayer.StarterPlayerScripts.Client.MonsterVision
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local GlobalVisionActiveValue = RoundStateFolder:WaitForChild("GlobalVisionActive") :: BoolValue
local EMPVisionActiveValue = RoundStateFolder:WaitForChild("EMPVisionActive") :: BoolValue

--------------------------------------------------------------------------------
-- Constantes visuales
--------------------------------------------------------------------------------
local GLOBAL_FILL_COLOR = Color3.fromRGB(255, 35, 35)
local GLOBAL_OUTLINE_COLOR = Color3.fromRGB(255, 115, 115)
local GLOBAL_FILL_TRANSPARENCY = 0.5
local GLOBAL_OUTLINE_TRANSPARENCY = 0

local NOISE_FILL_COLOR = Color3.fromRGB(255, 195, 130)
local NOISE_OUTLINE_COLOR = Color3.fromRGB(255, 228, 190)
local NOISE_FILL_TRANSPARENCY = 0.82
local NOISE_OUTLINE_TRANSPARENCY = 0.45
local NOISE_FADE_OUT_TIME = 0.5

--------------------------------------------------------------------------------
-- Carpeta local y estado de Highlights
--------------------------------------------------------------------------------
local visionFolder = Instance.new("Folder")
visionFolder.Name = "MonsterVisionHighlights"
visionFolder.Parent = workspace

local activeHighlights: { [Player]: Highlight } = {}
local noiseLingerUntil: { [Player]: number } = {}

--------------------------------------------------------------------------------
-- Gestión de Highlights
--------------------------------------------------------------------------------
local function removeHighlightFor(player: Player)
	local existing = activeHighlights[player]
	if existing then
		existing:Destroy()
		activeHighlights[player] = nil
	end
end

local function clearAllHighlights()
	for player, highlight in activeHighlights do
		highlight:Destroy()
		activeHighlights[player] = nil
	end
	table.clear(noiseLingerUntil)
end

local function getOrCreateHighlight(player: Player, character: Model): Highlight
	local existing = activeHighlights[player]
	if existing and existing.Parent then
		if existing.Adornee ~= character then
			existing.Adornee = character
		end
		return existing
	end

	local highlight = Instance.new("Highlight")
	highlight.Name = "Vision_" .. player.Name
	highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	highlight.Adornee = character
	highlight.Enabled = true
	highlight.Parent = visionFolder
	activeHighlights[player] = highlight
	return highlight
end

--------------------------------------------------------------------------------
-- Consultas de estado
--------------------------------------------------------------------------------
local function isLocalMonsterActive(): boolean
	if PhaseValue.Value ~= "Playing" then
		return false
	end
	local role = LocalPlayer:GetAttribute("Role")
	return typeof(role) == "string" and GameConfig.IsMonsterRole(role)
end

local function isAliveSurvivor(player: Player): (boolean, Model?, Humanoid?, BasePart?)
	if player == LocalPlayer or not player.Parent then
		return false, nil, nil, nil
	end
	if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true then
		return false, nil, nil, nil
	end
	local character = player.Character
	if not character then
		return false, nil, nil, nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character:FindFirstChild("HumanoidRootPart")
	if not humanoid or humanoid.Health <= 0 or not root or not root:IsA("BasePart") then
		return false, nil, nil, nil
	end
	return true, character, humanoid, root
end

local function isSurvivorMakingNoise(humanoid: Humanoid, root: BasePart): boolean
	if root.AssemblyLinearVelocity.Magnitude > GameConfig.NOISE_SPEED_THRESHOLD then
		return true
	end
	if humanoid.FloorMaterial == Enum.Material.Air then
		return true
	end
	local state = humanoid:GetState()
	if state == Enum.HumanoidStateType.Jumping or state == Enum.HumanoidStateType.Freefall then
		return true
	end
	return false
end

--------------------------------------------------------------------------------
-- Limpieza reactiva por cambios de rol, fase o desconexión
--------------------------------------------------------------------------------
LocalPlayer:GetAttributeChangedSignal("Role"):Connect(function()
	if not isLocalMonsterActive() then
		clearAllHighlights()
	end
end)

PhaseValue.Changed:Connect(function()
	if not isLocalMonsterActive() then
		clearAllHighlights()
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	removeHighlightFor(player)
	noiseLingerUntil[player] = nil
end)

--------------------------------------------------------------------------------
-- Actualización por frame
--------------------------------------------------------------------------------
RunService.RenderStepped:Connect(function()
	if not isLocalMonsterActive() then
		if next(activeHighlights) ~= nil or next(noiseLingerUntil) ~= nil then
			clearAllHighlights()
		end
		return
	end

	local localChar = LocalPlayer.Character
	local localRoot = if localChar then localChar:FindFirstChild("HumanoidRootPart") else nil
	local localPos = if localRoot and localRoot:IsA("BasePart") then localRoot.Position else nil

	local now = os.clock()
	local globalVision = GlobalVisionActiveValue.Value
	local empVision = EMPVisionActiveValue.Value

	for _, player in Players:GetPlayers() do
		if player == LocalPlayer then
			continue
		end

		local alive, character, humanoid, root = isAliveSurvivor(player)
		if not alive or not character or not humanoid or not root then
			removeHighlightFor(player)
			noiseLingerUntil[player] = nil
			continue
		end

		-- Bloque 5: el Inhibidor PEM oculta al Sobreviviente de la visión EMP (no de la visión inicial ni del ruido)
		local hasInhibitor = player:GetAttribute("HasEMPInhibitor") == true
		local showAbsoluteVision = globalVision or (empVision and not hasInhibitor)

		if showAbsoluteVision then
			-- Visión absoluta roja (5 s iniciales o 4 s de EMP sin inhibidor)
			local highlight = getOrCreateHighlight(player, character)
			highlight.FillColor = GLOBAL_FILL_COLOR
			highlight.OutlineColor = GLOBAL_OUTLINE_COLOR
			highlight.FillTransparency = GLOBAL_FILL_TRANSPARENCY
			highlight.OutlineTransparency = GLOBAL_OUTLINE_TRANSPARENCY
			highlight.Enabled = true
		else
			-- Visión por radio de escucha
			if localPos then
				local distance = (localPos - root.Position).Magnitude
				if distance <= GameConfig.HEARING_RADIUS and isSurvivorMakingNoise(humanoid, root) then
					noiseLingerUntil[player] = now + GameConfig.NOISE_LINGER_TIME
				end
			end

			local lingerUntil = noiseLingerUntil[player]
			if lingerUntil then
				local fadeEnd = lingerUntil + NOISE_FADE_OUT_TIME
				if now <= lingerUntil then
					-- Visible de forma tenue durante NOISE_LINGER_TIME
					local highlight = getOrCreateHighlight(player, character)
					highlight.FillColor = NOISE_FILL_COLOR
					highlight.OutlineColor = NOISE_OUTLINE_COLOR
					highlight.FillTransparency = NOISE_FILL_TRANSPARENCY
					highlight.OutlineTransparency = NOISE_OUTLINE_TRANSPARENCY
					highlight.Enabled = true
				elseif now < fadeEnd then
					-- Desvanecimiento suave tras expirar NOISE_LINGER_TIME
					local fadeAlpha = math.clamp((now - lingerUntil) / NOISE_FADE_OUT_TIME, 0, 1)
					local highlight = getOrCreateHighlight(player, character)
					highlight.FillColor = NOISE_FILL_COLOR
					highlight.OutlineColor = NOISE_OUTLINE_COLOR
					highlight.FillTransparency = NOISE_FILL_TRANSPARENCY + (1 - NOISE_FILL_TRANSPARENCY) * fadeAlpha
					highlight.OutlineTransparency = NOISE_OUTLINE_TRANSPARENCY + (1 - NOISE_OUTLINE_TRANSPARENCY) * fadeAlpha
					highlight.Enabled = true
				else
					noiseLingerUntil[player] = nil
					removeHighlightFor(player)
				end
			else
				removeHighlightFor(player)
			end
		end
	end
end)
