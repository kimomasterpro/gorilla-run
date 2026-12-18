--!strict
--[[
	AbilitiesHUD.client.luau
	Controles, HUD y efectos visuales/sonoros del Bloque 2:
	- Monster / ApexMonster: barra limpia de Pulso EMP (activa con tecla Q o toque).
	- Ghost: botones con cooldown para [E] Marcar Monstruo y [R] Luz de Apoyo,
	  más vuelo/flotación libre cómoda (WASD/Joystick + Space/LeftControl o botones táctiles)
	  que se restaura completamente al dejar de ser Ghost.
	- Feedback ligero de pantalla y sonido cuando se dispara un Pulso EMP.

	Rojo: src/client/AbilitiesHUD.client.luau -> StarterPlayer.StarterPlayerScripts.Client.AbilitiesHUD
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local EMPBlackoutActiveValue = RoundStateFolder:WaitForChild("EMPBlackoutActive") :: BoolValue
local EMPMinimapJammedValue = RoundStateFolder:WaitForChild("EMPMinimapJammed") :: BoolValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local TriggerEMP = RemotesFolder:WaitForChild("TriggerEMP") :: RemoteEvent
local GhostPing = RemotesFolder:WaitForChild("GhostPing") :: RemoteEvent
local GhostLight = RemotesFolder:WaitForChild("GhostLight") :: RemoteEvent
local EMPActivated = RemotesFolder:WaitForChild("EMPActivated") :: RemoteEvent

--------------------------------------------------------------------------------
-- Constantes de diseño y vuelo de Fantasma
--------------------------------------------------------------------------------
local COLORS = {
	Bg = Color3.fromRGB(16, 18, 25),
	BarBg = Color3.fromRGB(32, 36, 50),
	Stroke = Color3.fromRGB(68, 76, 98),
	TextMain = Color3.fromRGB(245, 248, 255),
	TextMuted = Color3.fromRGB(170, 180, 200),
	EMPCharging = Color3.fromRGB(95, 165, 255),
	EMPReady = Color3.fromRGB(255, 78, 92),
	EMPActive = Color3.fromRGB(190, 95, 255),
	PingAccent = Color3.fromRGB(255, 92, 92),
	LightAccent = Color3.fromRGB(255, 215, 78),
	FlightAccent = Color3.fromRGB(125, 215, 255),
}

local GHOST_FLY_SPEED = 34
local GHOST_VERTICAL_SPEED = 26
local GHOST_FLY_SMOOTHING = 12
local EMP_SOUND_ID = "rbxassetid://12222084" -- Sonido público clásico de pulso electrónico en Roblox

--------------------------------------------------------------------------------
-- Utilidades de UI
--------------------------------------------------------------------------------
local function addCorner(parent: Instance, radius: UDim)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = radius
	corner.Parent = parent
end

local function addStroke(parent: Instance, color: Color3, thickness: number, transparency: number?): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Color = color
	stroke.Thickness = thickness
	stroke.Transparency = transparency or 0.35
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = parent
	return stroke
end

--------------------------------------------------------------------------------
-- ScreenGui principal
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("AbilitiesHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "AbilitiesHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 16
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- 1. FEEDBACK DE PANTALLA EMP (destello + alerta breve + sonido ligero)
--------------------------------------------------------------------------------
local empFlashFrame = Instance.new("Frame")
empFlashFrame.Name = "EMPFlashOverlay"
empFlashFrame.BackgroundColor3 = Color3.fromRGB(165, 220, 255)
empFlashFrame.BackgroundTransparency = 1
empFlashFrame.BorderSizePixel = 0
empFlashFrame.Size = UDim2.fromScale(1, 1)
empFlashFrame.ZIndex = 50
empFlashFrame.Visible = false
empFlashFrame.Parent = screenGui

local empAlertBanner = Instance.new("TextLabel")
empAlertBanner.Name = "EMPAlertBanner"
empAlertBanner.BackgroundColor3 = Color3.fromRGB(125, 18, 30)
empAlertBanner.BackgroundTransparency = 1
empAlertBanner.AnchorPoint = Vector2.new(0.5, 0)
empAlertBanner.Position = UDim2.new(0.5, 0, 0.22, 0)
empAlertBanner.Size = UDim2.fromOffset(310, 38)
empAlertBanner.Font = Enum.Font.GothamBlack
empAlertBanner.TextSize = 15
empAlertBanner.TextColor3 = Color3.new(1, 1, 1)
empAlertBanner.TextTransparency = 1
empAlertBanner.Text = "⚡ PULSO EMP — APAGÓN ACTIVO"
empAlertBanner.ZIndex = 45
empAlertBanner.Visible = false
empAlertBanner.Parent = screenGui
addCorner(empAlertBanner, UDim.new(1, 0))
local empAlertStroke = addStroke(empAlertBanner, Color3.fromRGB(255, 125, 125), 1.5, 1)

local empSound = Instance.new("Sound")
empSound.Name = "EMPPulseSound"
empSound.SoundId = EMP_SOUND_ID
empSound.Volume = 0.55
empSound.PlaybackSpeed = 0.72
empSound.Parent = screenGui

local function playEMPFeedback()
	-- Sonido ligero (envuelto en pcall para máxima seguridad)
	pcall(function()
		SoundService:PlayLocalSound(empSound)
	end)

	-- Destello breve de pantalla
	empFlashFrame.Visible = true
	empFlashFrame.BackgroundColor3 = Color3.fromRGB(175, 225, 255)
	empFlashFrame.BackgroundTransparency = 0.25
	local flashTween = TweenService:Create(
		empFlashFrame,
		TweenInfo.new(0.65, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ BackgroundTransparency = 1 }
	)
	flashTween:Play()
	flashTween.Completed:Connect(function()
		if empFlashFrame.BackgroundTransparency >= 0.99 then
			empFlashFrame.Visible = false
		end
	end)

	-- Aviso breve de tensión en pantalla
	empAlertBanner.Visible = true
	empAlertBanner.BackgroundTransparency = 1
	empAlertBanner.TextTransparency = 1
	empAlertStroke.Transparency = 1

	local inInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(empAlertBanner, inInfo, { BackgroundTransparency = 0.16, TextTransparency = 0 }):Play()
	TweenService:Create(empAlertStroke, inInfo, { Transparency = 0.25 }):Play()

	task.delay(2.4, function()
		if not empAlertBanner.Parent then
			return
		end
		local outInfo = TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		local fade = TweenService:Create(empAlertBanner, outInfo, { BackgroundTransparency = 1, TextTransparency = 1 })
		TweenService:Create(empAlertStroke, outInfo, { Transparency = 1 }):Play()
		fade:Play()
		fade.Completed:Connect(function()
			if empAlertBanner.TextTransparency >= 0.99 then
				empAlertBanner.Visible = false
			end
		end)
	end)
end

EMPActivated.OnClientEvent:Connect(playEMPFeedback)

--------------------------------------------------------------------------------
-- 2. BARRA DE PULSO EMP (Monster / ApexMonster)
-- Ubicada abajo al centro para no tapar los botones táctiles de manos en móvil
--------------------------------------------------------------------------------
local empButton = Instance.new("TextButton")
empButton.Name = "EMPBarButton"
empButton.AutoButtonColor = false
empButton.Text = ""
empButton.BackgroundColor3 = COLORS.Bg
empButton.BackgroundTransparency = 0.14
empButton.AnchorPoint = Vector2.new(0.5, 1)
empButton.Position = UDim2.new(0.5, 0, 1, -24)
empButton.Size = UDim2.fromOffset(248, 54)
empButton.Visible = false
empButton.Parent = screenGui
addCorner(empButton, UDim.new(0, 14))
local empStroke = addStroke(empButton, COLORS.Stroke, 1.6, 0.3)

local empHeader = Instance.new("TextLabel")
empHeader.Name = "Header"
empHeader.BackgroundTransparency = 1
empHeader.Position = UDim2.fromOffset(12, 6)
empHeader.Size = UDim2.new(0.62, -12, 0, 18)
empHeader.Font = Enum.Font.GothamBlack
empHeader.TextSize = 12
empHeader.TextXAlignment = Enum.TextXAlignment.Left
empHeader.TextColor3 = COLORS.TextMain
empHeader.Text = "⚡ PULSO EMP"
empHeader.Parent = empButton

local empStatusLabel = Instance.new("TextLabel")
empStatusLabel.Name = "Status"
empStatusLabel.BackgroundTransparency = 1
empStatusLabel.Position = UDim2.new(0.55, 0, 0, 6)
empStatusLabel.Size = UDim2.new(0.45, -12, 0, 18)
empStatusLabel.Font = Enum.Font.GothamBold
empStatusLabel.TextSize = 12
empStatusLabel.TextXAlignment = Enum.TextXAlignment.Right
empStatusLabel.TextColor3 = COLORS.TextMuted
empStatusLabel.Text = "0%"
empStatusLabel.Parent = empButton

local empTrack = Instance.new("Frame")
empTrack.Name = "Track"
empTrack.BackgroundColor3 = COLORS.BarBg
empTrack.BorderSizePixel = 0
empTrack.Position = UDim2.fromOffset(12, 30)
empTrack.Size = UDim2.new(1, -24, 0, 14)
empTrack.ClipsDescendants = true
empTrack.Parent = empButton
addCorner(empTrack, UDim.new(1, 0))

local empFill = Instance.new("Frame")
empFill.Name = "Fill"
empFill.BackgroundColor3 = COLORS.EMPCharging
empFill.BorderSizePixel = 0
empFill.Size = UDim2.fromScale(0, 1)
empFill.Parent = empTrack
addCorner(empFill, UDim.new(1, 0))

local function tryTriggerEMP()
	if PhaseValue.Value ~= "Playing" then
		return
	end
	local role = LocalPlayer:GetAttribute("Role")
	if typeof(role) ~= "string" or not GameConfig.CanUseEMP(role) then
		return
	end
	if LocalPlayer:GetAttribute("IsFrozen") == true then
		return
	end
	local energyAttr = LocalPlayer:GetAttribute("EMPEnergy")
	local energy = if typeof(energyAttr) == "number" then energyAttr else 0
	if energy >= GameConfig.EMP_MAX_ENERGY and not EMPBlackoutActiveValue.Value then
		TriggerEMP:FireServer()
	end
end

empButton.Activated:Connect(tryTriggerEMP)

--------------------------------------------------------------------------------
-- 3. BOTONES DE FANTASMA DE APOYO ([E] Marcar Monstruo y [R] Luz de Apoyo)
--------------------------------------------------------------------------------
local ghostPanel = Instance.new("Frame")
ghostPanel.Name = "GhostAbilitiesPanel"
ghostPanel.BackgroundTransparency = 1
ghostPanel.AnchorPoint = Vector2.new(0.5, 1)
ghostPanel.Position = UDim2.new(0.5, 0, 1, -20)
ghostPanel.Size = UDim2.fromOffset(320, 62)
ghostPanel.Visible = false
ghostPanel.Parent = screenGui

local ghostPanelLayout = Instance.new("UIListLayout")
ghostPanelLayout.FillDirection = Enum.FillDirection.Horizontal
ghostPanelLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
ghostPanelLayout.VerticalAlignment = Enum.VerticalAlignment.Center
ghostPanelLayout.Padding = UDim.new(0, 10)
ghostPanelLayout.Parent = ghostPanel

type AbilityButtonRefs = {
	button: TextButton,
	stroke: UIStroke,
	title: TextLabel,
	sub: TextLabel,
	cooldownOverlay: Frame,
	cooldownText: TextLabel,
}

local function createGhostAbilityButton(name: string, labelText: string, accent: Color3): AbilityButtonRefs
	local button = Instance.new("TextButton")
	button.Name = name
	button.AutoButtonColor = false
	button.Text = ""
	button.BackgroundColor3 = COLORS.Bg
	button.BackgroundTransparency = 0.14
	button.Size = UDim2.fromOffset(152, 54)
	button.ClipsDescendants = true
	button.Parent = ghostPanel
	addCorner(button, UDim.new(0, 12))
	local stroke = addStroke(button, accent, 1.5, 0.3)

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Position = UDim2.fromOffset(8, 7)
	title.Size = UDim2.new(1, -16, 0, 20)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 12
	title.TextColor3 = COLORS.TextMain
	title.Text = labelText
	title.Parent = button

	local sub = Instance.new("TextLabel")
	sub.Name = "Sub"
	sub.BackgroundTransparency = 1
	sub.Position = UDim2.fromOffset(8, 28)
	sub.Size = UDim2.new(1, -16, 0, 18)
	sub.Font = Enum.Font.GothamSemibold
	sub.TextSize = 11
	sub.TextColor3 = accent
	sub.Text = "Listo"
	sub.Parent = button

	local cooldownOverlay = Instance.new("Frame")
	cooldownOverlay.Name = "CooldownOverlay"
	cooldownOverlay.BackgroundColor3 = Color3.fromRGB(8, 10, 15)
	cooldownOverlay.BackgroundTransparency = 0.28
	cooldownOverlay.BorderSizePixel = 0
	cooldownOverlay.Size = UDim2.fromScale(1, 1)
	cooldownOverlay.Visible = false
	cooldownOverlay.ZIndex = 5
	cooldownOverlay.Parent = button

	local cooldownText = Instance.new("TextLabel")
	cooldownText.Name = "CooldownText"
	cooldownText.BackgroundTransparency = 1
	cooldownText.Size = UDim2.fromScale(1, 1)
	cooldownText.Font = Enum.Font.GothamBlack
	cooldownText.TextSize = 18
	cooldownText.TextColor3 = Color3.new(1, 1, 1)
	cooldownText.Text = ""
	cooldownText.ZIndex = 6
	cooldownText.Parent = cooldownOverlay

	return {
		button = button,
		stroke = stroke,
		title = title,
		sub = sub,
		cooldownOverlay = cooldownOverlay,
		cooldownText = cooldownText,
	}
end

local pingBtn = createGhostAbilityButton("GhostPingButton", "[E] Marcar Monstruo", COLORS.PingAccent)
local lightBtn = createGhostAbilityButton("GhostLightButton", "[R] Luz de Apoyo", COLORS.LightAccent)

-- Hint compacto de vuelo en PC (se oculta en táctil donde hay botones)
local flightHint = Instance.new("TextLabel")
flightHint.Name = "GhostFlightHint"
flightHint.BackgroundColor3 = COLORS.Bg
flightHint.BackgroundTransparency = 0.28
flightHint.AnchorPoint = Vector2.new(0.5, 1)
flightHint.Position = UDim2.new(0.5, 0, 1, -86)
flightHint.Size = UDim2.fromOffset(250, 22)
flightHint.Font = Enum.Font.GothamSemibold
flightHint.TextSize = 11
flightHint.TextColor3 = COLORS.TextMuted
flightHint.Text = "Vuelo Fantasma: Space Subir · Ctrl Bajar"
flightHint.Visible = false
flightHint.Parent = screenGui
addCorner(flightHint, UDim.new(1, 0))

-- Botones táctiles de subida/bajada para Fantasma en móvil (debajo de botones de mano)
local touchUpHeld = false
local touchDownHeld = false

local touchFlightContainer = Instance.new("Frame")
touchFlightContainer.Name = "GhostTouchFlight"
touchFlightContainer.BackgroundTransparency = 1
touchFlightContainer.AnchorPoint = Vector2.new(1, 1)
touchFlightContainer.Position = UDim2.new(1, -20, 1, -24)
touchFlightContainer.Size = UDim2.fromOffset(56, 122)
touchFlightContainer.Visible = false
touchFlightContainer.Parent = screenGui

local function createFlightTouchButton(name: string, text: string, yPos: number, onChanged: (boolean) -> ())
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.AutoButtonColor = false
	btn.BackgroundColor3 = COLORS.Bg
	btn.BackgroundTransparency = 0.2
	btn.Position = UDim2.fromOffset(0, yPos)
	btn.Size = UDim2.fromOffset(56, 56)
	btn.Font = Enum.Font.GothamBlack
	btn.TextSize = 20
	btn.TextColor3 = COLORS.FlightAccent
	btn.Text = text
	btn.Parent = touchFlightContainer
	addCorner(btn, UDim.new(1, 0))
	addStroke(btn, COLORS.FlightAccent, 1.5, 0.35)

	btn.InputBegan:Connect(function(input: InputObject)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			onChanged(true)
			btn.BackgroundTransparency = 0.05
		end
	end)
	btn.InputEnded:Connect(function(input: InputObject)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			onChanged(false)
			btn.BackgroundTransparency = 0.2
		end
	end)
end

createFlightTouchButton("UpButton", "▲", 0, function(held: boolean)
	touchUpHeld = held
end)
createFlightTouchButton("DownButton", "▼", 64, function(held: boolean)
	touchDownHeld = held
end)

local function isLocalGhost(): boolean
	return LocalPlayer:GetAttribute("Role") == "Ghost" and LocalPlayer:GetAttribute("IsGhost") == true
end

local function tryGhostPing()
	if not isLocalGhost() or PhaseValue.Value ~= "Playing" then
		return
	end
	GhostPing:FireServer()
end

local function tryGhostLight()
	if not isLocalGhost() then
		return
	end
	if PhaseValue.Value ~= "Hiding" and PhaseValue.Value ~= "Playing" then
		return
	end
	GhostLight:FireServer()
end

pingBtn.button.Activated:Connect(tryGhostPing)
lightBtn.button.Activated:Connect(tryGhostLight)

--------------------------------------------------------------------------------
-- Teclas de PC: Q (EMP), E (GhostPing), R (GhostLight)
--------------------------------------------------------------------------------
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.Q then
		tryTriggerEMP()
	elseif input.KeyCode == Enum.KeyCode.E then
		tryGhostPing()
	elseif input.KeyCode == Enum.KeyCode.R then
		tryGhostLight()
	end
end)

--------------------------------------------------------------------------------
-- Sistema de vuelo libre cómodo para Fantasmas (se limpia al dejar de ser Ghost)
--------------------------------------------------------------------------------
local flightAttachment: Attachment? = nil
local flightVelocity: LinearVelocity? = nil
local flightRoot: BasePart? = nil
local currentFlyVector = Vector3.zero

local function disableGhostFlight()
	if flightVelocity then
		flightVelocity:Destroy()
		flightVelocity = nil
	end
	if flightAttachment then
		flightAttachment:Destroy()
		flightAttachment = nil
	end
	if flightRoot and flightRoot.Parent then
		flightRoot.AssemblyLinearVelocity = Vector3.zero
	end
	flightRoot = nil
	currentFlyVector = Vector3.zero
	touchUpHeld = false
	touchDownHeld = false
end

local function ensureGhostFlight(root: BasePart)
	if flightRoot == root and flightVelocity and flightVelocity.Parent then
		return
	end
	disableGhostFlight()

	local attachment = Instance.new("Attachment")
	attachment.Name = "GhostFlightAttachment"
	attachment.Parent = root

	local linearVel = Instance.new("LinearVelocity")
	linearVel.Name = "GhostFlightVelocity"
	linearVel.Attachment0 = attachment
	linearVel.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	linearVel.MaxForce = math.huge
	linearVel.VectorVelocity = Vector3.zero
	linearVel.Parent = root

	flightAttachment = attachment
	flightVelocity = linearVel
	flightRoot = root
	currentFlyVector = Vector3.zero
end

LocalPlayer.CharacterRemoving:Connect(disableGhostFlight)

LocalPlayer:GetAttributeChangedSignal("Role"):Connect(function()
	if not isLocalGhost() then
		disableGhostFlight()
	end
end)

LocalPlayer:GetAttributeChangedSignal("IsGhost"):Connect(function()
	if not isLocalGhost() then
		disableGhostFlight()
	end
end)

--------------------------------------------------------------------------------
-- Actualización por frame: HUD de habilidades + vuelo de fantasma
--------------------------------------------------------------------------------
RunService.RenderStepped:Connect(function(dt: number)
	local phase = PhaseValue.Value
	local inActiveRound = (phase == "Hiding" or phase == "Playing")
	local role = LocalPlayer:GetAttribute("Role") :: string?

	----------------------------------------------------------------------------
	-- A) Barra de Pulso EMP (Monster / ApexMonster)
	----------------------------------------------------------------------------
	local showEMP = inActiveRound and typeof(role) == "string" and GameConfig.CanUseEMP(role)
	empButton.Visible = showEMP
	if showEMP then
		local energyAttr = LocalPlayer:GetAttribute("EMPEnergy")
		local energy = if typeof(energyAttr) == "number" then math.clamp(energyAttr, 0, GameConfig.EMP_MAX_ENERGY) else 0
		local ratio = energy / GameConfig.EMP_MAX_ENERGY
		local isReady = (energy >= GameConfig.EMP_MAX_ENERGY) and (phase == "Playing") and not EMPBlackoutActiveValue.Value

		empFill.Size = UDim2.fromScale(ratio, 1)

		if EMPBlackoutActiveValue.Value then
			empFill.BackgroundColor3 = COLORS.EMPActive
			empStroke.Color = COLORS.EMPActive
			empStatusLabel.Text = "ACTIVO"
			empStatusLabel.TextColor3 = COLORS.EMPActive
		elseif isReady then
			local pulse = 0.5 + 0.5 * math.sin(os.clock() * 8)
			empFill.BackgroundColor3 = COLORS.EMPReady:Lerp(Color3.fromRGB(255, 165, 110), pulse * 0.45)
			empStroke.Color = COLORS.EMPReady
			empStroke.Transparency = 0.05 + pulse * 0.25
			empStatusLabel.Text = if UserInputService.TouchEnabled then "¡TOCA!" else "¡LISTO! [Q]"
			empStatusLabel.TextColor3 = COLORS.EMPReady
		else
			empFill.BackgroundColor3 = COLORS.EMPCharging
			empStroke.Color = COLORS.Stroke
			empStroke.Transparency = 0.35
			empStatusLabel.Text = ("%d%%"):format(math.floor(ratio * 100 + 0.5))
			empStatusLabel.TextColor3 = COLORS.TextMuted
		end
	end

	----------------------------------------------------------------------------
	-- B) Panel y vuelo de Fantasma de Apoyo
	----------------------------------------------------------------------------
	local ghostActive = inActiveRound and isLocalGhost()
	ghostPanel.Visible = ghostActive
	flightHint.Visible = ghostActive and not UserInputService.TouchEnabled
	touchFlightContainer.Visible = ghostActive and UserInputService.TouchEnabled

	if ghostActive then
		local serverNow = workspace:GetServerTimeNow()

		-- Cooldown de GhostPing
		local pingReadyAttr = LocalPlayer:GetAttribute("GhostPingReadyAt")
		local pingRem = if typeof(pingReadyAttr) == "number" then math.max(0, pingReadyAttr - serverNow) else 0
		if EMPMinimapJammedValue.Value then
			pingBtn.cooldownOverlay.Visible = true
			pingBtn.cooldownText.Text = "EMP"
			pingBtn.cooldownText.TextColor3 = COLORS.EMPReady
			pingBtn.sub.Text = "Interferido"
		elseif pingRem > 0.05 then
			pingBtn.cooldownOverlay.Visible = true
			pingBtn.cooldownText.Text = ("%ds"):format(math.ceil(pingRem))
			pingBtn.cooldownText.TextColor3 = Color3.new(1, 1, 1)
			pingBtn.sub.Text = "Enfriando..."
		else
			pingBtn.cooldownOverlay.Visible = false
			pingBtn.sub.Text = ("Listo · %d studs"):format(GameConfig.GHOST_PING_RANGE)
		end

		-- Cooldown de GhostLight
		local lightReadyAttr = LocalPlayer:GetAttribute("GhostLightReadyAt")
		local lightRem = if typeof(lightReadyAttr) == "number" then math.max(0, lightReadyAttr - serverNow) else 0
		if lightRem > 0.05 then
			lightBtn.cooldownOverlay.Visible = true
			lightBtn.cooldownText.Text = ("%ds"):format(math.ceil(lightRem))
			lightBtn.cooldownText.TextColor3 = Color3.new(1, 1, 1)
			lightBtn.sub.Text = "Enfriando..."
		else
			lightBtn.cooldownOverlay.Visible = false
			lightBtn.sub.Text = ("Listo · %ds luz"):format(GameConfig.GHOST_LIGHT_DURATION)
		end

		-- Vuelo libre del Fantasma
		local char = LocalPlayer.Character
		local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if hum and hum.Health > 0 and root and root:IsA("BasePart") then
			ensureGhostFlight(root)

			local vertical = 0
			local typing = UserInputService:GetFocusedTextBox() ~= nil
			if not typing then
				if UserInputService:IsKeyDown(Enum.KeyCode.Space) or touchUpHeld then
					vertical += 1
				end
				if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or touchDownHeld then
					vertical -= 1
				end
			end

			local targetVel = hum.MoveDirection * GHOST_FLY_SPEED + Vector3.yAxis * (vertical * GHOST_VERTICAL_SPEED)
			currentFlyVector = currentFlyVector:Lerp(targetVel, 1 - math.exp(-dt * GHOST_FLY_SMOOTHING))
			if flightVelocity then
				flightVelocity.VectorVelocity = currentFlyVector
			end
		else
			disableGhostFlight()
		end
	else
		if flightVelocity ~= nil then
			disableGhostFlight()
		end
	end
end)
