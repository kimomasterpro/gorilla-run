--!strict
--[[
	Minimap.client.luau
	Minimapa táctico circular para Sobrevivientes y Fantasmas (Bloque 2).

	Características:
	- Ubicado en la esquina superior izquierda (debajo de botones nativos de Roblox).
	- Visible para Survivor y Ghost durante Hiding y Playing.
	- Rotación relativa a la cámara ("arriba" = hacia donde miras), con indicador N.
	- Muestra: flecha central local, puntos verde/celeste de sobrevivientes aliados
	  dentro de MINIMAP_RANGE, puntos amarillos de orbes de luz de fantasmas y
	  marcador rojo pulsante temporal al recibir MonsterPinged.
	- Nunca muestra al Monstruo de forma permanente.
	- Interferencia EMP: oculta todos los puntos y muestra estática animada con
	  "EMP - SIN SEÑAL" mientras EMPMinimapJammed == true.

	Rojo: src/client/Minimap.client.luau -> StarterPlayer.StarterPlayerScripts.Client.Minimap
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local EMPMinimapJammedValue = RoundStateFolder:WaitForChild("EMPMinimapJammed") :: BoolValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local MonsterPinged = RemotesFolder:WaitForChild("MonsterPinged") :: RemoteEvent

--------------------------------------------------------------------------------
-- Constantes visuales
--------------------------------------------------------------------------------
local MAP_SIZE = 142
local RADAR_SCALE = 0.44 -- fracción del diámetro para mantener puntos dentro del borde
local SURVIVOR_COLOR = Color3.fromRGB(75, 225, 165)
local ORB_COLOR = Color3.fromRGB(255, 224, 82)
local PING_COLOR = Color3.fromRGB(255, 58, 58)
local BORDER_NORMAL = Color3.fromRGB(72, 82, 108)
local BORDER_JAMMED = Color3.fromRGB(255, 72, 72)
local BORDER_PROTECTED = Color3.fromRGB(72, 224, 130)

--------------------------------------------------------------------------------
-- Construcción de UI del Minimapa
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("MinimapHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "MinimapHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 14
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

-- Contenedor principal circular en esquina superior izquierda
local mapFrame = Instance.new("Frame")
mapFrame.Name = "MinimapContainer"
mapFrame.BackgroundColor3 = Color3.fromRGB(12, 15, 22)
mapFrame.BackgroundTransparency = 0.16
mapFrame.Position = UDim2.new(0, 14, 0, 66)
mapFrame.Size = UDim2.fromOffset(MAP_SIZE, MAP_SIZE)
mapFrame.ClipsDescendants = true
mapFrame.Visible = false
mapFrame.Parent = screenGui

local frameCorner = Instance.new("UICorner")
frameCorner.CornerRadius = UDim.new(1, 0)
frameCorner.Parent = mapFrame

local frameStroke = Instance.new("UIStroke")
frameStroke.Color = BORDER_NORMAL
frameStroke.Thickness = 2
frameStroke.Transparency = 0.25
frameStroke.Parent = mapFrame

-- Anillo interior decorativo de radar (50% del alcance)
local innerRing = Instance.new("Frame")
innerRing.Name = "InnerRing"
innerRing.BackgroundTransparency = 1
innerRing.AnchorPoint = Vector2.new(0.5, 0.5)
innerRing.Position = UDim2.fromScale(0.5, 0.5)
innerRing.Size = UDim2.fromScale(0.5, 0.5)
innerRing.ZIndex = 1
innerRing.Parent = mapFrame

local ringCorner = Instance.new("UICorner")
ringCorner.CornerRadius = UDim.new(1, 0)
ringCorner.Parent = innerRing

local ringStroke = Instance.new("UIStroke")
ringStroke.Color = Color3.fromRGB(70, 82, 110)
ringStroke.Thickness = 1
ringStroke.Transparency = 0.65
ringStroke.Parent = innerRing

-- Cruz tenue del radar
local function makeAxisLine(size: UDim2)
	local line = Instance.new("Frame")
	line.BackgroundColor3 = Color3.fromRGB(70, 82, 110)
	line.BackgroundTransparency = 0.72
	line.BorderSizePixel = 0
	line.AnchorPoint = Vector2.new(0.5, 0.5)
	line.Position = UDim2.fromScale(0.5, 0.5)
	line.Size = size
	line.ZIndex = 1
	line.Parent = mapFrame
end

makeAxisLine(UDim2.new(0.86, 0, 0, 1))
makeAxisLine(UDim2.new(0, 1, 0.86, 0))

-- Capa de marcadores dinámicos
local markersLayer = Instance.new("Frame")
markersLayer.Name = "MarkersLayer"
markersLayer.BackgroundTransparency = 1
markersLayer.Size = UDim2.fromScale(1, 1)
markersLayer.ZIndex = 3
markersLayer.Parent = mapFrame

-- Indicador cardinal Norte (rota con la cámara para dar orientación)
local northLabel = Instance.new("TextLabel")
northLabel.Name = "NorthIndicator"
northLabel.BackgroundTransparency = 1
northLabel.AnchorPoint = Vector2.new(0.5, 0.5)
northLabel.Position = UDim2.fromScale(0.5, 0.09)
northLabel.Size = UDim2.fromOffset(16, 16)
northLabel.Font = Enum.Font.GothamBlack
northLabel.TextSize = 10
northLabel.TextColor3 = Color3.fromRGB(165, 180, 210)
northLabel.Text = "N"
northLabel.ZIndex = 4
northLabel.Parent = mapFrame

-- Flecha del jugador local en el centro (apunta siempre hacia arriba = dirección de cámara)
local playerArrow = Instance.new("TextLabel")
playerArrow.Name = "PlayerArrow"
playerArrow.BackgroundTransparency = 1
playerArrow.AnchorPoint = Vector2.new(0.5, 0.5)
playerArrow.Position = UDim2.fromScale(0.5, 0.5)
playerArrow.Size = UDim2.fromOffset(18, 18)
playerArrow.Font = Enum.Font.GothamBlack
playerArrow.TextSize = 15
playerArrow.TextColor3 = Color3.fromRGB(255, 255, 255)
playerArrow.Text = "▲"
playerArrow.ZIndex = 5
playerArrow.Parent = mapFrame

-- Marcador rojo pulsante de MonsterPinged (oculto por defecto)
local pingContainer = Instance.new("Frame")
pingContainer.Name = "MonsterPingMarker"
pingContainer.BackgroundTransparency = 1
pingContainer.AnchorPoint = Vector2.new(0.5, 0.5)
pingContainer.Size = UDim2.fromOffset(24, 24)
pingContainer.Visible = false
pingContainer.ZIndex = 6
pingContainer.Parent = markersLayer

local pingRing = Instance.new("Frame")
pingRing.Name = "PulseRing"
pingRing.BackgroundTransparency = 1
pingRing.AnchorPoint = Vector2.new(0.5, 0.5)
pingRing.Position = UDim2.fromScale(0.5, 0.5)
pingRing.Size = UDim2.fromOffset(18, 18)
pingRing.Parent = pingContainer

local pingRingCorner = Instance.new("UICorner")
pingRingCorner.CornerRadius = UDim.new(1, 0)
pingRingCorner.Parent = pingRing

local pingRingStroke = Instance.new("UIStroke")
pingRingStroke.Color = PING_COLOR
pingRingStroke.Thickness = 2
pingRingStroke.Parent = pingRing

local pingCore = Instance.new("Frame")
pingCore.Name = "Core"
pingCore.BackgroundColor3 = PING_COLOR
pingCore.BorderSizePixel = 0
pingCore.AnchorPoint = Vector2.new(0.5, 0.5)
pingCore.Position = UDim2.fromScale(0.5, 0.5)
pingCore.Size = UDim2.fromOffset(10, 10)
pingCore.Parent = pingContainer

local pingCoreCorner = Instance.new("UICorner")
pingCoreCorner.CornerRadius = UDim.new(1, 0)
pingCoreCorner.Parent = pingCore

--------------------------------------------------------------------------------
-- Overlay de interferencia EMP ("EMP - SIN SEÑAL")
--------------------------------------------------------------------------------
local jamOverlay = Instance.new("Frame")
jamOverlay.Name = "EMPJamOverlay"
jamOverlay.BackgroundColor3 = Color3.fromRGB(16, 10, 14)
jamOverlay.BackgroundTransparency = 0.08
jamOverlay.Size = UDim2.fromScale(1, 1)
jamOverlay.Visible = false
jamOverlay.ZIndex = 10
jamOverlay.Parent = mapFrame

local jamCorner = Instance.new("UICorner")
jamCorner.CornerRadius = UDim.new(1, 0)
jamCorner.Parent = jamOverlay

-- Barras de estática que parpadean aleatoriamente cada frame durante el EMP
local staticBars: { Frame } = {}
for i = 1, 9 do
	local bar = Instance.new("Frame")
	bar.Name = "StaticBar_" .. tostring(i)
	bar.BackgroundColor3 = Color3.fromRGB(235, 240, 255)
	bar.BackgroundTransparency = 0.78
	bar.BorderSizePixel = 0
	bar.Size = UDim2.new(1, 0, 0, 4)
	bar.Position = UDim2.fromScale(0, (i - 1) / 9)
	bar.ZIndex = 11
	bar.Parent = jamOverlay
	table.insert(staticBars, bar)
end

local jamLabel = Instance.new("TextLabel")
jamLabel.Name = "JamText"
jamLabel.BackgroundColor3 = Color3.fromRGB(130, 18, 28)
jamLabel.BackgroundTransparency = 0.25
jamLabel.AnchorPoint = Vector2.new(0.5, 0.5)
jamLabel.Position = UDim2.fromScale(0.5, 0.5)
jamLabel.Size = UDim2.new(0.9, 0, 0, 34)
jamLabel.Font = Enum.Font.GothamBlack
jamLabel.TextSize = 11
jamLabel.TextWrapped = true
jamLabel.TextColor3 = Color3.fromRGB(255, 235, 235)
jamLabel.Text = "EMP - SIN SEÑAL"
jamLabel.ZIndex = 12
jamLabel.Parent = jamOverlay

local jamLabelCorner = Instance.new("UICorner")
jamLabelCorner.CornerRadius = UDim.new(0, 8)
jamLabelCorner.Parent = jamLabel

-- Etiqueta verde "PEM PROTEGIDO" visible durante el EMP cuando tienes Inhibidor PEM
local protectedTag = Instance.new("TextLabel")
protectedTag.Name = "EMPProtectedTag"
protectedTag.BackgroundColor3 = Color3.fromRGB(16, 46, 28)
protectedTag.BackgroundTransparency = 0.14
protectedTag.AnchorPoint = Vector2.new(0.5, 0)
protectedTag.Position = UDim2.new(0, 14 + MAP_SIZE * 0.5, 0, 66 + MAP_SIZE + 6)
protectedTag.Size = UDim2.fromOffset(124, 22)
protectedTag.Font = Enum.Font.GothamBlack
protectedTag.TextSize = 10
protectedTag.TextColor3 = BORDER_PROTECTED
protectedTag.Text = "🛡️ PEM PROTEGIDO"
protectedTag.Visible = false
protectedTag.ZIndex = 12
protectedTag.Parent = screenGui

local protectedTagCorner = Instance.new("UICorner")
protectedTagCorner.CornerRadius = UDim.new(1, 0)
protectedTagCorner.Parent = protectedTag

local protectedTagStroke = Instance.new("UIStroke")
protectedTagStroke.Color = BORDER_PROTECTED
protectedTagStroke.Thickness = 1.2
protectedTagStroke.Transparency = 0.25
protectedTagStroke.Parent = protectedTag

--------------------------------------------------------------------------------
-- Pools de puntos (Sobrevivientes aliados y Orbes de luz)
--------------------------------------------------------------------------------
local survivorDots: { [Player]: Frame } = {}
local orbDots: { [BasePart]: Frame } = {}

type ActivePing = {
	position: Vector3,
	expireAt: number,
}
local activePing: ActivePing? = nil

local function createDot(color: Color3, diameter: number, zIndex: number): Frame
	local dot = Instance.new("Frame")
	dot.BackgroundColor3 = color
	dot.BorderSizePixel = 0
	dot.AnchorPoint = Vector2.new(0.5, 0.5)
	dot.Size = UDim2.fromOffset(diameter, diameter)
	dot.ZIndex = zIndex
	dot.Parent = markersLayer

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = dot

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(10, 12, 18)
	stroke.Thickness = 1.2
	stroke.Transparency = 0.2
	stroke.Parent = dot

	return dot
end

local function clearPools()
	for player, dot in survivorDots do
		dot:Destroy()
		survivorDots[player] = nil
	end
	for orb, dot in orbDots do
		dot:Destroy()
		orbDots[orb] = nil
	end
	pingContainer.Visible = false
end

Players.PlayerRemoving:Connect(function(player: Player)
	local dot = survivorDots[player]
	if dot then
		dot:Destroy()
		survivorDots[player] = nil
	end
end)

MonsterPinged.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) ~= "table" or typeof(payload.Position) ~= "Vector3" then
		return
	end
	local duration = if typeof(payload.Duration) == "number" then payload.Duration else GameConfig.GHOST_PING_DURATION
	activePing = {
		position = payload.Position,
		expireAt = os.clock() + duration,
	}
end)

--------------------------------------------------------------------------------
-- Proyección relativa a la cámara
--------------------------------------------------------------------------------
local function getCameraBasis(localRoot: BasePart): (Vector3, Vector3)
	local camera = workspace.CurrentCamera
	local look = if camera then camera.CFrame.LookVector else localRoot.CFrame.LookVector
	local forward = Vector3.new(look.X, 0, look.Z)
	if forward.Magnitude < 1e-3 then
		forward = Vector3.new(localRoot.CFrame.LookVector.X, 0, localRoot.CFrame.LookVector.Z)
	end
	if forward.Magnitude < 1e-3 then
		forward = Vector3.new(0, 0, -1)
	else
		forward = forward.Unit
	end
	local right = forward:Cross(Vector3.yAxis).Unit
	return forward, right
end

local function projectToRadar(
	localPos: Vector3,
	targetPos: Vector3,
	forward: Vector3,
	right: Vector3,
	clampToEdge: boolean
): (boolean, number, number)
	local delta = targetPos - localPos
	local relRight = delta:Dot(right)
	local relForward = delta:Dot(forward)

	local nx = relRight / GameConfig.MINIMAP_RANGE
	local ny = -relForward / GameConfig.MINIMAP_RANGE
	local mag = math.sqrt(nx * nx + ny * ny)

	if mag > 1 then
		if not clampToEdge then
			return false, 0, 0
		end
		nx /= mag
		ny /= mag
	end

	return true, 0.5 + nx * RADAR_SCALE, 0.5 + ny * RADAR_SCALE
end

--------------------------------------------------------------------------------
-- Visibilidad y actualización por frame
--------------------------------------------------------------------------------
local function shouldShowMinimap(): boolean
	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return false
	end
	local role = LocalPlayer:GetAttribute("Role")
	return role == "Survivor" or role == "Ghost"
end

RunService.RenderStepped:Connect(function()
	local visible = shouldShowMinimap()
	mapFrame.Visible = visible
	if not visible then
		protectedTag.Visible = false
		if next(survivorDots) ~= nil or next(orbDots) ~= nil or pingContainer.Visible then
			clearPools()
		end
		activePing = nil
		return
	end

	local hasInhibitor = LocalPlayer:GetAttribute("HasEMPInhibitor") == true
	local empJammed = EMPMinimapJammedValue.Value

	-- Interferencia EMP: ignorada si el jugador tiene el Inhibidor de Señal PEM
	if empJammed and not hasInhibitor then
		protectedTag.Visible = false
		markersLayer.Visible = false
		playerArrow.Visible = false
		northLabel.Visible = false
		jamOverlay.Visible = true
		frameStroke.Color = BORDER_JAMMED

		for _, bar in staticBars do
			bar.Position = UDim2.fromScale(0, math.random())
			bar.Size = UDim2.new(1, 0, 0, math.random(2, 9))
			bar.BackgroundTransparency = 0.55 + math.random() * 0.4
		end
		jamLabel.TextTransparency = if math.random() < 0.22 then 0.45 else 0
		return
	end

	jamOverlay.Visible = false
	markersLayer.Visible = true
	playerArrow.Visible = true
	northLabel.Visible = true
	protectedTag.Visible = empJammed and hasInhibitor
	frameStroke.Color = if empJammed and hasInhibitor then BORDER_PROTECTED else BORDER_NORMAL

	local localChar = LocalPlayer.Character
	local localRoot = if localChar then localChar:FindFirstChild("HumanoidRootPart") else nil
	if not localRoot or not localRoot:IsA("BasePart") then
		return
	end

	local localPos = localRoot.Position
	local forward, right = getCameraBasis(localRoot)

	-- Actualizar posición del indicador Norte en el borde del radar (Norte = -Z)
	local northDir = Vector3.new(0, 0, -1)
	local northX = northDir:Dot(right)
	local northY = -northDir:Dot(forward)
	northLabel.Position = UDim2.fromScale(0.5 + northX * 0.43, 0.5 + northY * 0.43)

	-- 1) Sobrevivientes aliados dentro de MINIMAP_RANGE (nunca Monstruos)
	local seenPlayers: { [Player]: boolean } = {}
	for _, player in Players:GetPlayers() do
		if player == LocalPlayer then
			continue
		end
		if player:GetAttribute("Role") ~= "Survivor" or player:GetAttribute("IsGhost") == true then
			continue
		end
		local char = player.Character
		local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if not hum or hum.Health <= 0 or not root or not root:IsA("BasePart") then
			continue
		end

		local inRange, ux, uy = projectToRadar(localPos, root.Position, forward, right, false)
		if inRange then
			seenPlayers[player] = true
			local dot = survivorDots[player]
			if not dot then
				dot = createDot(SURVIVOR_COLOR, 8, 4)
				survivorDots[player] = dot
			end
			dot.Position = UDim2.fromScale(ux, uy)
			dot.Visible = true
		end
	end

	for player, dot in survivorDots do
		if not seenPlayers[player] then
			dot:Destroy()
			survivorDots[player] = nil
		end
	end

	-- 2) Orbes de luz de fantasmas dentro de MINIMAP_RANGE
	local seenOrbs: { [BasePart]: boolean } = {}
	local orbsFolder = workspace:FindFirstChild("GhostSupportOrbs")
	if orbsFolder then
		for _, child in orbsFolder:GetChildren() do
			if child:IsA("BasePart") then
				local inRange, ux, uy = projectToRadar(localPos, child.Position, forward, right, false)
				if inRange then
					seenOrbs[child] = true
					local dot = orbDots[child]
					if not dot then
						dot = createDot(ORB_COLOR, 7, 3)
						orbDots[child] = dot
					end
					dot.Position = UDim2.fromScale(ux, uy)
					dot.Visible = true
				end
			end
		end
	end

	for orb, dot in orbDots do
		if not seenOrbs[orb] or orb.Parent == nil then
			dot:Destroy()
			orbDots[orb] = nil
		end
	end

	-- 3) Marcador rojo pulsante temporal por MonsterPinged
	local now = os.clock()
	local ping = activePing
	if ping and now < ping.expireAt then
		local _, ux, uy = projectToRadar(localPos, ping.position, forward, right, true)
		pingContainer.Position = UDim2.fromScale(ux, uy)
		pingContainer.Visible = true

		-- Pulso visual suave en el anillo exterior
		local pulse = (now * 2.4) % 1
		local ringSize = 10 + pulse * 18
		pingRing.Size = UDim2.fromOffset(ringSize, ringSize)
		pingRingStroke.Transparency = pulse
	else
		activePing = nil
		pingContainer.Visible = false
	end
end)
