--!strict
--[[
	RoundHUD.client.luau
	Interfaz minimalista y moderna (PC y móvil) para el ciclo de rondas del Bloque 1.

	Elementos:
	- Arriba al centro: pill compacta con modo de juego, fase, temporizador MM:SS y
	  sobrevivientes vivos (+ aviso cuando la Visión Global está activa).
	- Arriba a la derecha: contador de Bananas y badge con tu rol actual.
	- Abajo al centro (solo Survivor): indicador discreto de sigilo ("Silencio" vs "¡Haciendo ruido!").
	- Notificaciones flotantes temporales al cazar o recibir recompensas.

	Rojo: src/client/RoundHUD.client.luau -> StarterPlayer.StarterPlayerScripts.Client.RoundHUD
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local GameModeValue = RoundStateFolder:WaitForChild("GameMode") :: StringValue
local TimeLeftValue = RoundStateFolder:WaitForChild("TimeLeft") :: IntValue
local SurvivorsAliveValue = RoundStateFolder:WaitForChild("SurvivorsAlive") :: IntValue
local GlobalVisionActiveValue = RoundStateFolder:WaitForChild("GlobalVisionActive") :: BoolValue
local EMPVisionActiveValue = RoundStateFolder:WaitForChild("EMPVisionActive") :: BoolValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local ShowNotification = RemotesFolder:WaitForChild("ShowNotification") :: RemoteEvent

--------------------------------------------------------------------------------
-- Paleta minimalista y utilidades de UI
--------------------------------------------------------------------------------
local COLORS = {
	Bg = Color3.fromRGB(16, 18, 24),
	BgSub = Color3.fromRGB(26, 30, 40),
	Stroke = Color3.fromRGB(62, 68, 86),
	TextMain = Color3.fromRGB(245, 247, 252),
	TextMuted = Color3.fromRGB(168, 176, 196),
	ModeSurvival = Color3.fromRGB(70, 175, 255),
	ModeInfection = Color3.fromRGB(155, 225, 65),
	BananaGold = Color3.fromRGB(255, 212, 68),
	StealthQuiet = Color3.fromRGB(72, 224, 130),
	StealthLoud = Color3.fromRGB(255, 148, 52),
	Danger = Color3.fromRGB(255, 78, 78),
	Success = Color3.fromRGB(75, 220, 130),
	Info = Color3.fromRGB(105, 185, 255),
	Ghost = Color3.fromRGB(175, 185, 210),
	Lobby = Color3.fromRGB(140, 150, 170),
}

local function addCorner(parent: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = parent
end

local function addStroke(parent: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Color = color
	stroke.Thickness = thickness
	stroke.Transparency = transparency or 0.45
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = parent
	return stroke
end

local function addPadding(parent: Instance, left: number, right: number, top: number, bottom: number)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, left)
	pad.PaddingRight = UDim.new(0, right)
	pad.PaddingTop = UDim.new(0, top)
	pad.PaddingBottom = UDim.new(0, bottom)
	pad.Parent = parent
end

local function formatTime(seconds: number): string
	local clamped = math.max(0, math.floor(seconds + 0.5))
	local mins = math.floor(clamped / 60)
	local secs = clamped % 60
	return ("%02d:%02d"):format(mins, secs)
end

local function getRoleDisplay(role: string?): (string, Color3)
	if role == "Ghost" then
		return "Fantasma", COLORS.Ghost
	elseif role == "Lobby" or role == nil or role == "" then
		return "Lobby", COLORS.Lobby
	end
	local cfg = GameConfig.GetRoleConfig(role)
	if cfg then
		return cfg.DisplayName, cfg.Color
	end
	return role, COLORS.TextMain
end

--------------------------------------------------------------------------------
-- Construcción de ScreenGui
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("RoundHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "RoundHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 15
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- 1. PILL SUPERIOR CENTRAL (Modo, Fase, Temporizador, Sobrevivientes)
--------------------------------------------------------------------------------
local topCenterContainer = Instance.new("Frame")
topCenterContainer.Name = "TopCenter"
topCenterContainer.BackgroundTransparency = 1
topCenterContainer.AnchorPoint = Vector2.new(0.5, 0)
topCenterContainer.Position = UDim2.new(0.5, 0, 0, 10)
topCenterContainer.Size = UDim2.fromOffset(0, 0)
topCenterContainer.AutomaticSize = Enum.AutomaticSize.XY
topCenterContainer.Parent = screenGui

local topCenterLayout = Instance.new("UIListLayout")
topCenterLayout.FillDirection = Enum.FillDirection.Vertical
topCenterLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
topCenterLayout.Padding = UDim.new(0, 6)
topCenterLayout.Parent = topCenterContainer

local mainPill = Instance.new("Frame")
mainPill.Name = "MainPill"
mainPill.BackgroundColor3 = COLORS.Bg
mainPill.BackgroundTransparency = 0.16
mainPill.AutomaticSize = Enum.AutomaticSize.X
mainPill.Size = UDim2.fromOffset(0, 44)
mainPill.Parent = topCenterContainer
addCorner(mainPill, UDim.new(1, 0))
local mainPillStroke = addStroke(mainPill, COLORS.Stroke, 1.5, 0.35)
addPadding(mainPill, 14, 14, 6, 6)

local pillLayout = Instance.new("UIListLayout")
pillLayout.FillDirection = Enum.FillDirection.Horizontal
pillLayout.VerticalAlignment = Enum.VerticalAlignment.Center
pillLayout.Padding = UDim.new(0, 10)
pillLayout.Parent = mainPill

-- Badge de modo de juego
local modeBadge = Instance.new("TextLabel")
modeBadge.Name = "ModeBadge"
modeBadge.BackgroundColor3 = COLORS.ModeSurvival
modeBadge.BackgroundTransparency = 0.8
modeBadge.Font = Enum.Font.GothamBold
modeBadge.TextSize = 12
modeBadge.TextColor3 = COLORS.ModeSurvival
modeBadge.Text = "SUPERVIVENCIA"
modeBadge.AutomaticSize = Enum.AutomaticSize.X
modeBadge.Size = UDim2.fromOffset(0, 26)
modeBadge.Parent = mainPill
addCorner(modeBadge, UDim.new(1, 0))
local modeBadgeStroke = addStroke(modeBadge, COLORS.ModeSurvival, 1, 0.45)
addPadding(modeBadge, 9, 9, 0, 0)

-- Texto de fase
local phaseLabel = Instance.new("TextLabel")
phaseLabel.Name = "PhaseLabel"
phaseLabel.BackgroundTransparency = 1
phaseLabel.Font = Enum.Font.GothamBold
phaseLabel.TextSize = 14
phaseLabel.TextColor3 = COLORS.TextMain
phaseLabel.Text = "ESPERANDO"
phaseLabel.AutomaticSize = Enum.AutomaticSize.X
phaseLabel.Size = UDim2.fromOffset(0, 26)
phaseLabel.Parent = mainPill

-- Separador 1
local sep1 = Instance.new("Frame")
sep1.Name = "Sep1"
sep1.BackgroundColor3 = COLORS.Stroke
sep1.BackgroundTransparency = 0.35
sep1.BorderSizePixel = 0
sep1.Size = UDim2.fromOffset(1, 20)
sep1.Parent = mainPill

-- Temporizador MM:SS
local timerLabel = Instance.new("TextLabel")
timerLabel.Name = "TimerLabel"
timerLabel.BackgroundTransparency = 1
timerLabel.Font = Enum.Font.GothamBlack
timerLabel.TextSize = 17
timerLabel.TextColor3 = COLORS.TextMain
timerLabel.Text = "00:00"
timerLabel.Size = UDim2.fromOffset(58, 26)
timerLabel.Parent = mainPill

-- Separador 2
local sep2 = Instance.new("Frame")
sep2.Name = "Sep2"
sep2.BackgroundColor3 = COLORS.Stroke
sep2.BackgroundTransparency = 0.35
sep2.BorderSizePixel = 0
sep2.Size = UDim2.fromOffset(1, 20)
sep2.Parent = mainPill

-- Contador de sobrevivientes vivos
local aliveLabel = Instance.new("TextLabel")
aliveLabel.Name = "AliveLabel"
aliveLabel.BackgroundTransparency = 1
aliveLabel.Font = Enum.Font.GothamSemibold
aliveLabel.TextSize = 13
aliveLabel.TextColor3 = COLORS.TextMuted
aliveLabel.Text = "Vivos: 0"
aliveLabel.AutomaticSize = Enum.AutomaticSize.X
aliveLabel.Size = UDim2.fromOffset(0, 26)
aliveLabel.Parent = mainPill

-- Aviso compacto de Visión Global activa (solo visible los 5 s iniciales)
local visionBanner = Instance.new("TextLabel")
visionBanner.Name = "VisionBanner"
visionBanner.BackgroundColor3 = Color3.fromRGB(165, 22, 32)
visionBanner.BackgroundTransparency = 0.15
visionBanner.Font = Enum.Font.GothamBold
visionBanner.TextSize = 12
visionBanner.TextColor3 = Color3.new(1, 1, 1)
visionBanner.Text = "VISIÓN GLOBAL ACTIVA"
visionBanner.AutomaticSize = Enum.AutomaticSize.X
visionBanner.Size = UDim2.fromOffset(0, 24)
visionBanner.Visible = false
visionBanner.Parent = topCenterContainer
addCorner(visionBanner, UDim.new(1, 0))
addStroke(visionBanner, Color3.fromRGB(255, 110, 110), 1, 0.25)
addPadding(visionBanner, 12, 12, 0, 0)

--------------------------------------------------------------------------------
-- 2. PANEL SUPERIOR DERECHO (Bananas + Badge de Rol)
--------------------------------------------------------------------------------
local topRightContainer = Instance.new("Frame")
topRightContainer.Name = "TopRight"
topRightContainer.BackgroundTransparency = 1
topRightContainer.AnchorPoint = Vector2.new(1, 0)
-- Debajo de la barra superior nativa de Roblox para evitar solapamiento en PC y móvil
topRightContainer.Position = UDim2.new(1, -14, 0, 62)
topRightContainer.Size = UDim2.fromOffset(0, 0)
topRightContainer.AutomaticSize = Enum.AutomaticSize.XY
topRightContainer.Parent = screenGui

local topRightLayout = Instance.new("UIListLayout")
topRightLayout.FillDirection = Enum.FillDirection.Vertical
topRightLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
topRightLayout.Padding = UDim.new(0, 6)
topRightLayout.Parent = topRightContainer

-- Pill de Bananas
local bananasPill = Instance.new("Frame")
bananasPill.Name = "BananasPill"
bananasPill.BackgroundColor3 = COLORS.Bg
bananasPill.BackgroundTransparency = 0.16
bananasPill.AutomaticSize = Enum.AutomaticSize.X
bananasPill.Size = UDim2.fromOffset(0, 34)
bananasPill.Parent = topRightContainer
addCorner(bananasPill, UDim.new(1, 0))
addStroke(bananasPill, COLORS.BananaGold, 1.2, 0.45)
addPadding(bananasPill, 12, 12, 0, 0)

local bananasLayout = Instance.new("UIListLayout")
bananasLayout.FillDirection = Enum.FillDirection.Horizontal
bananasLayout.VerticalAlignment = Enum.VerticalAlignment.Center
bananasLayout.Padding = UDim.new(0, 6)
bananasLayout.Parent = bananasPill

local bananaIcon = Instance.new("TextLabel")
bananaIcon.Name = "Icon"
bananaIcon.BackgroundTransparency = 1
bananaIcon.Font = Enum.Font.GothamBold
bananaIcon.TextSize = 15
bananaIcon.Text = "🍌"
bananaIcon.Size = UDim2.fromOffset(20, 24)
bananaIcon.Parent = bananasPill

local bananasValueLabel = Instance.new("TextLabel")
bananasValueLabel.Name = "Count"
bananasValueLabel.BackgroundTransparency = 1
bananasValueLabel.Font = Enum.Font.GothamBlack
bananasValueLabel.TextSize = 15
bananasValueLabel.TextColor3 = COLORS.BananaGold
bananasValueLabel.Text = "0"
bananasValueLabel.AutomaticSize = Enum.AutomaticSize.X
bananasValueLabel.Size = UDim2.fromOffset(0, 24)
bananasValueLabel.Parent = bananasPill

local bananasScale = Instance.new("UIScale")
bananasScale.Scale = 1
bananasScale.Parent = bananasPill

-- Badge de Rol actual
local roleBadge = Instance.new("Frame")
roleBadge.Name = "RoleBadge"
roleBadge.BackgroundColor3 = COLORS.Bg
roleBadge.BackgroundTransparency = 0.16
roleBadge.AutomaticSize = Enum.AutomaticSize.X
roleBadge.Size = UDim2.fromOffset(0, 30)
roleBadge.Parent = topRightContainer
addCorner(roleBadge, UDim.new(1, 0))
local roleStroke = addStroke(roleBadge, COLORS.Lobby, 1.2, 0.35)
addPadding(roleBadge, 11, 11, 0, 0)

local roleLayout = Instance.new("UIListLayout")
roleLayout.FillDirection = Enum.FillDirection.Horizontal
roleLayout.VerticalAlignment = Enum.VerticalAlignment.Center
roleLayout.Padding = UDim.new(0, 7)
roleLayout.Parent = roleBadge

local roleDot = Instance.new("Frame")
roleDot.Name = "Dot"
roleDot.BackgroundColor3 = COLORS.Lobby
roleDot.BorderSizePixel = 0
roleDot.Size = UDim2.fromOffset(9, 9)
roleDot.Parent = roleBadge
addCorner(roleDot, UDim.new(1, 0))

local roleLabel = Instance.new("TextLabel")
roleLabel.Name = "RoleText"
roleLabel.BackgroundTransparency = 1
roleLabel.Font = Enum.Font.GothamBold
roleLabel.TextSize = 13
roleLabel.TextColor3 = COLORS.TextMain
roleLabel.Text = "Lobby"
roleLabel.AutomaticSize = Enum.AutomaticSize.X
roleLabel.Size = UDim2.fromOffset(0, 22)
roleLabel.Parent = roleBadge

--------------------------------------------------------------------------------
-- 3. INDICADOR DE SIGILO (solo Survivor, abajo al centro para no tapar móvil)
--------------------------------------------------------------------------------
local stealthPill = Instance.new("Frame")
stealthPill.Name = "StealthIndicator"
stealthPill.BackgroundColor3 = COLORS.Bg
stealthPill.BackgroundTransparency = 0.2
stealthPill.AnchorPoint = Vector2.new(0.5, 1)
stealthPill.Position = UDim2.new(0.5, 0, 1, -24)
stealthPill.AutomaticSize = Enum.AutomaticSize.X
stealthPill.Size = UDim2.fromOffset(0, 34)
stealthPill.Visible = false
stealthPill.Parent = screenGui
addCorner(stealthPill, UDim.new(1, 0))
local stealthStroke = addStroke(stealthPill, COLORS.StealthQuiet, 1.3, 0.35)
addPadding(stealthPill, 14, 14, 0, 0)

local stealthLayout = Instance.new("UIListLayout")
stealthLayout.FillDirection = Enum.FillDirection.Horizontal
stealthLayout.VerticalAlignment = Enum.VerticalAlignment.Center
stealthLayout.Padding = UDim.new(0, 8)
stealthLayout.Parent = stealthPill

local stealthDot = Instance.new("Frame")
stealthDot.Name = "Dot"
stealthDot.BackgroundColor3 = COLORS.StealthQuiet
stealthDot.BorderSizePixel = 0
stealthDot.Size = UDim2.fromOffset(10, 10)
stealthDot.Parent = stealthPill
addCorner(stealthDot, UDim.new(1, 0))

local stealthText = Instance.new("TextLabel")
stealthText.Name = "Label"
stealthText.BackgroundTransparency = 1
stealthText.Font = Enum.Font.GothamBold
stealthText.TextSize = 13
stealthText.TextColor3 = COLORS.StealthQuiet
stealthText.Text = "Silencio"
stealthText.AutomaticSize = Enum.AutomaticSize.X
stealthText.Size = UDim2.fromOffset(0, 24)
stealthText.Parent = stealthPill

--------------------------------------------------------------------------------
-- 4. CONTENEDOR DE NOTIFICACIONES FLOTANTES
--------------------------------------------------------------------------------
local toastContainer = Instance.new("Frame")
toastContainer.Name = "Notifications"
toastContainer.BackgroundTransparency = 1
toastContainer.AnchorPoint = Vector2.new(0.5, 0)
toastContainer.Position = UDim2.new(0.5, 0, 0, 120)
toastContainer.Size = UDim2.new(0.86, 0, 0, 180)
toastContainer.Parent = screenGui

local toastLayout = Instance.new("UIListLayout")
toastLayout.FillDirection = Enum.FillDirection.Vertical
toastLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
toastLayout.VerticalAlignment = Enum.VerticalAlignment.Top
toastLayout.Padding = UDim.new(0, 6)
toastLayout.Parent = toastContainer

local activeToasts: { Frame } = {}
local MAX_TOASTS = 4

local function getToastAccent(kind: string?): Color3
	if kind == "reward" then
		return COLORS.BananaGold
	elseif kind == "danger" then
		return COLORS.Danger
	elseif kind == "success" then
		return COLORS.Success
	end
	return COLORS.Info
end

local function spawnToast(text: string, kind: string?, duration: number?)
	if #activeToasts >= MAX_TOASTS then
		local oldest = table.remove(activeToasts, 1)
		if oldest then
			oldest:Destroy()
		end
	end

	local accent = getToastAccent(kind)
	local toast = Instance.new("Frame")
	toast.Name = "Toast"
	toast.BackgroundColor3 = COLORS.Bg
	toast.BackgroundTransparency = 1
	toast.AutomaticSize = Enum.AutomaticSize.XY
	toast.Size = UDim2.fromOffset(0, 0)
	toast.Parent = toastContainer
	addCorner(toast, UDim.new(0, 10))
	local stroke = addStroke(toast, accent, 1.4, 1)
	addPadding(toast, 14, 14, 7, 7)

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamSemibold
	label.TextSize = 14
	label.TextColor3 = COLORS.TextMain
	label.TextTransparency = 1
	label.TextWrapped = true
	label.Text = text
	label.AutomaticSize = Enum.AutomaticSize.XY
	label.Size = UDim2.fromOffset(0, 0)
	label.Parent = toast

	local sizeConstraint = Instance.new("UISizeConstraint")
	sizeConstraint.MaxSize = Vector2.new(440, 80)
	sizeConstraint.Parent = label

	table.insert(activeToasts, toast)

	-- Entrada suave
	local inInfo = TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(toast, inInfo, { BackgroundTransparency = 0.14 }):Play()
	TweenService:Create(stroke, inInfo, { Transparency = 0.2 }):Play()
	TweenService:Create(label, inInfo, { TextTransparency = 0 }):Play()

	task.delay(duration or 3.5, function()
		if not toast.Parent then
			return
		end
		local outInfo = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(toast, outInfo, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(stroke, outInfo, { Transparency = 1 }):Play()
		local fadeText = TweenService:Create(label, outInfo, { TextTransparency = 1 })
		fadeText:Play()
		fadeText.Completed:Wait()

		local index = table.find(activeToasts, toast)
		if index then
			table.remove(activeToasts, index)
		end
		if toast.Parent then
			toast:Destroy()
		end
	end)
end

--------------------------------------------------------------------------------
-- Actualización de HUD ante cambios de estado
--------------------------------------------------------------------------------
local function getContextualPhaseText(phase: string, role: string?, isFrozen: boolean): (string, Color3)
	if phase == "Waiting" then
		return "ESPERANDO", COLORS.TextMuted
	elseif phase == "Intermission" then
		return "INTERMISIÓN", COLORS.Info
	elseif phase == "Hiding" then
		if isFrozen or (typeof(role) == "string" and GameConfig.IsMonsterRole(role)) then
			return "CONGELADO", COLORS.Danger
		end
		return "¡ESCÓNDETE!", COLORS.StealthLoud
	elseif phase == "Playing" then
		if role == "Ghost" then
			return "ESPECTANDO", COLORS.Ghost
		elseif typeof(role) == "string" and GameConfig.IsMonsterRole(role) then
			return "¡CAZA!", COLORS.Danger
		end
		return "¡CORRE!", COLORS.StealthQuiet
	elseif phase == "PostRound" then
		return "FIN DE RONDA", COLORS.BananaGold
	end
	return string.upper(phase), COLORS.TextMain
end

local function refreshHUD()
	local phase = PhaseValue.Value
	local mode = GameModeValue.Value
	local timeLeft = TimeLeftValue.Value
	local survivorsAlive = SurvivorsAliveValue.Value
	local globalVision = GlobalVisionActiveValue.Value
	local empVision = EMPVisionActiveValue.Value
	local role = LocalPlayer:GetAttribute("Role") :: string?
	local isFrozen = LocalPlayer:GetAttribute("IsFrozen") == true

	-- Modo de juego
	if mode == "Infection" then
		modeBadge.Text = "INFECCIÓN"
		modeBadge.TextColor3 = COLORS.ModeInfection
		modeBadge.BackgroundColor3 = COLORS.ModeInfection
		modeBadgeStroke.Color = COLORS.ModeInfection
	else
		modeBadge.Text = "SUPERVIVENCIA"
		modeBadge.TextColor3 = COLORS.ModeSurvival
		modeBadge.BackgroundColor3 = COLORS.ModeSurvival
		modeBadgeStroke.Color = COLORS.ModeSurvival
	end

	-- Fase contextual
	local phaseText, phaseColor = getContextualPhaseText(phase, role, isFrozen)
	phaseLabel.Text = phaseText
	phaseLabel.TextColor3 = phaseColor

	-- Temporizador
	timerLabel.Text = formatTime(timeLeft)
	local urgent = (phase == "Hiding" or phase == "Playing") and timeLeft > 0 and timeLeft <= 10
	timerLabel.TextColor3 = if urgent then COLORS.Danger else COLORS.TextMain
	mainPillStroke.Color = if urgent then COLORS.Danger else COLORS.Stroke

	-- Sobrevivientes vivos
	local showAlive = (phase == "Hiding" or phase == "Playing" or phase == "PostRound")
	sep2.Visible = showAlive
	aliveLabel.Visible = showAlive
	aliveLabel.Text = ("Vivos: %d"):format(survivorsAlive)

	-- Aviso de Visión Global / Visión EMP
	if phase == "Playing" and (globalVision or empVision) then
		visionBanner.Visible = true
		if typeof(role) == "string" and GameConfig.IsMonsterRole(role) then
			visionBanner.Text = if empVision and not globalVision then "VISIÓN EMP ACTIVA" else "VISIÓN GLOBAL ACTIVA"
		else
			visionBanner.Text = "¡EL MONSTRUO TE VE!"
		end
	else
		visionBanner.Visible = false
	end

	-- Badge de rol
	local displayRole, roleColor = getRoleDisplay(role)
	roleLabel.Text = displayRole
	roleDot.BackgroundColor3 = roleColor
	roleStroke.Color = roleColor
end

PhaseValue.Changed:Connect(refreshHUD)
GameModeValue.Changed:Connect(refreshHUD)
TimeLeftValue.Changed:Connect(refreshHUD)
SurvivorsAliveValue.Changed:Connect(refreshHUD)
GlobalVisionActiveValue.Changed:Connect(refreshHUD)
EMPVisionActiveValue.Changed:Connect(refreshHUD)
LocalPlayer:GetAttributeChangedSignal("Role"):Connect(refreshHUD)
LocalPlayer:GetAttributeChangedSignal("IsFrozen"):Connect(refreshHUD)
LocalPlayer:GetAttributeChangedSignal("IsGhost"):Connect(refreshHUD)

ShowNotification.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) == "string" then
		spawnToast(payload, "info", 3.5)
	elseif typeof(payload) == "table" and typeof(payload.Text) == "string" then
		spawnToast(payload.Text, payload.Kind, payload.Duration)
	end
end)

--------------------------------------------------------------------------------
-- Vinculación con leaderstats.Bananas
--------------------------------------------------------------------------------
task.spawn(function()
	local leaderstats = LocalPlayer:WaitForChild("leaderstats", 30)
	if not leaderstats then
		return
	end
	local bananas = leaderstats:WaitForChild("Bananas", 15)
	if not bananas or not bananas:IsA("IntValue") then
		return
	end

	local lastValue = bananas.Value
	bananasValueLabel.Text = tostring(lastValue)

	bananas.Changed:Connect(function(newValue: number)
		bananasValueLabel.Text = tostring(newValue)
		if newValue > lastValue then
			bananasScale.Scale = 1.15
			TweenService:Create(
				bananasScale,
				TweenInfo.new(0.25, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Scale = 1 }
			):Play()
		end
		lastValue = newValue
	end)
end)

--------------------------------------------------------------------------------
-- Indicador de sigilo en tiempo real para Survivor
--------------------------------------------------------------------------------
local noisyUntil = 0
local lastNoisyVisual: boolean? = nil

RunService.RenderStepped:Connect(function()
	local role = LocalPlayer:GetAttribute("Role")
	local isGhost = LocalPlayer:GetAttribute("IsGhost") == true
	local phase = PhaseValue.Value

	local showStealth = (role == "Survivor") and (not isGhost) and (phase == "Hiding" or phase == "Playing")
	stealthPill.Visible = showStealth
	if not showStealth then
		lastNoisyVisual = nil
		return
	end

	local now = os.clock()
	local character = LocalPlayer.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") else nil
	local root = if character then character:FindFirstChild("HumanoidRootPart") else nil

	if humanoid and root and root:IsA("BasePart") then
		local speed = root.AssemblyLinearVelocity.Magnitude
		local airborne = humanoid.FloorMaterial == Enum.Material.Air
		if speed > GameConfig.NOISE_SPEED_THRESHOLD or airborne then
			noisyUntil = now + GameConfig.NOISE_LINGER_TIME
		end
	end

	local isNoisy = now < noisyUntil
	if isNoisy ~= lastNoisyVisual then
		lastNoisyVisual = isNoisy
		if isNoisy then
			stealthText.Text = "¡Haciendo ruido!"
			stealthText.TextColor3 = COLORS.StealthLoud
			stealthDot.BackgroundColor3 = COLORS.StealthLoud
			stealthStroke.Color = COLORS.StealthLoud
		else
			stealthText.Text = "Silencio"
			stealthText.TextColor3 = COLORS.StealthQuiet
			stealthDot.BackgroundColor3 = COLORS.StealthQuiet
			stealthStroke.Color = COLORS.StealthQuiet
		end
	end
end)

refreshHUD()
