--!strict
--[[
	PrichosAndSplatHUD.client.luau
	Interfaz y efectos visuales de la Sala de Prichos (Bloque 6):
	- Botón del Bebé Arrojadizo (solo Survivor con HasBabyProjectile == true):
	  tecla [G] en PC o botón táctil en móvil.
	- Indicador discreto de Pozole de Lavadero (HasPozoleArmor + brillo durante HasPozoleBoost).
	- Visual del proyectil del bebé volando y girando + salpicadura café al impactar.
	- Efecto de cámara del Monstruo (PoopScreenSplat): 12 manchas irregulares cafés/verdosas
	  que resbalan lentamente hacia abajo, BlurEffect local, sacudida de cámara y texto cómico
	  "¡CÁMARA LLENA DE CACA!", limpiándose suavemente tras 6 s o al terminar la ronda.

	Rojo: src/client/PrichosAndSplatHUD.client.luau -> StarterPlayer.StarterPlayerScripts.Client.PrichosAndSplatHUD
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local ThrowBaby = RemotesFolder:WaitForChild("ThrowBaby") :: RemoteEvent
local BabyProjectileVisual = RemotesFolder:WaitForChild("BabyProjectileVisual") :: RemoteEvent
local PoopScreenSplat = RemotesFolder:WaitForChild("PoopScreenSplat") :: RemoteEvent

--------------------------------------------------------------------------------
-- Constantes visuales y utilidades
--------------------------------------------------------------------------------
local COLORS = {
	Bg = Color3.fromRGB(16, 18, 26),
	PozoleOrange = Color3.fromRGB(255, 138, 52),
	PozoleGold = Color3.fromRGB(255, 218, 88),
	PrichosPink = Color3.fromRGB(255, 78, 175),
	BabyBlue = Color3.fromRGB(115, 212, 255),
	TextMain = Color3.fromRGB(245, 248, 255),
}

local POOP_PALETTE = {
	Color3.fromRGB(92, 58, 24),
	Color3.fromRGB(74, 48, 20),
	Color3.fromRGB(84, 66, 26),
	Color3.fromRGB(106, 72, 32),
	Color3.fromRGB(66, 54, 22),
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
	stroke.Transparency = transparency or 0.25
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = parent
	return stroke
end

-- Carpeta local de proyectiles/partículas de Prichos
local prichosFxFolder = workspace:FindFirstChild("PrichosLocalFX") :: Folder?
if not prichosFxFolder then
	local folder = Instance.new("Folder")
	folder.Name = "PrichosLocalFX"
	folder.Parent = workspace
	prichosFxFolder = folder
end

--------------------------------------------------------------------------------
-- ScreenGui principal
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("PrichosAndSplatHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "PrichosAndSplatHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 22 -- Por encima de los HUD normales para cubrir la cámara del Monstruo
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- 1. BOTÓN DEL BEBÉ ARROJADIZO ([G] en PC / botón táctil en móvil)
--------------------------------------------------------------------------------
local babyThrowButton = Instance.new("TextButton")
babyThrowButton.Name = "ThrowBabyButton"
babyThrowButton.AutoButtonColor = true
babyThrowButton.BackgroundColor3 = Color3.fromRGB(48, 20, 42)
babyThrowButton.BackgroundTransparency = 0.08
babyThrowButton.AnchorPoint = Vector2.new(0.5, 1)
-- Encima del indicador de sigilo de Survivor (-24..-58), despejado de controles móviles
babyThrowButton.Position = UDim2.new(0.5, 0, 1, -66)
babyThrowButton.Size = UDim2.fromOffset(196, 44)
babyThrowButton.Font = Enum.Font.GothamBlack
babyThrowButton.TextSize = 13
babyThrowButton.TextColor3 = Color3.fromRGB(255, 232, 110)
babyThrowButton.Text = if UserInputService.TouchEnabled then "👶 LANZAR BEBÉ" else "👶 [G] LANZAR BEBÉ"
babyThrowButton.Visible = false
babyThrowButton.ZIndex = 12
babyThrowButton.Parent = screenGui
addCorner(babyThrowButton, UDim.new(1, 0))
local babyBtnStroke = addStroke(babyThrowButton, COLORS.PrichosPink, 1.8, 0.15)

--------------------------------------------------------------------------------
-- 2. INDICADOR DISCRETO DE POZOLE DE LAVADERO (Armadura + Boost de velocidad)
--------------------------------------------------------------------------------
local pozolePill = Instance.new("Frame")
pozolePill.Name = "PozoleIndicator"
pozolePill.BackgroundColor3 = COLORS.Bg
pozolePill.BackgroundTransparency = 0.14
pozolePill.AnchorPoint = Vector2.new(0.5, 1)
pozolePill.Position = UDim2.new(0.5, 0, 1, -66)
pozolePill.AutomaticSize = Enum.AutomaticSize.X
pozolePill.Size = UDim2.fromOffset(0, 30)
pozolePill.Visible = false
pozolePill.ZIndex = 11
pozolePill.Parent = screenGui
addCorner(pozolePill, UDim.new(1, 0))
local pozoleStroke = addStroke(pozolePill, COLORS.PozoleOrange, 1.5, 0.2)

local pozolePad = Instance.new("UIPadding")
pozolePad.PaddingLeft = UDim.new(0, 14)
pozolePad.PaddingRight = UDim.new(0, 14)
pozolePad.Parent = pozolePill

local pozoleLabel = Instance.new("TextLabel")
pozoleLabel.Name = "Label"
pozoleLabel.BackgroundTransparency = 1
pozoleLabel.AutomaticSize = Enum.AutomaticSize.X
pozoleLabel.Size = UDim2.fromOffset(0, 30)
pozoleLabel.Font = Enum.Font.GothamBlack
pozoleLabel.TextSize = 12
pozoleLabel.TextColor3 = COLORS.PozoleOrange
pozoleLabel.Text = "🍲 POZOLE: 1 GOLPE EXTRA"
pozoleLabel.ZIndex = 12
pozoleLabel.Parent = pozolePill

local function tryThrowBaby()
	if PhaseValue.Value ~= "Playing" then
		return
	end
	if LocalPlayer:GetAttribute("Role") ~= "Survivor" or LocalPlayer:GetAttribute("IsGhost") == true then
		return
	end
	if LocalPlayer:GetAttribute("HasBabyProjectile") ~= true or LocalPlayer:GetAttribute("IsFrozen") == true then
		return
	end
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	ThrowBaby:FireServer(camera.CFrame.Position, camera.CFrame.LookVector)
end

babyThrowButton.Activated:Connect(tryThrowBaby)

UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.G then
		tryThrowBaby()
	end
end)

--------------------------------------------------------------------------------
-- 3. VISUAL DEL PROYECTIL DEL BEBÉ VOLANDO Y GIRANDO + SALPICADURA CAFÉ
--------------------------------------------------------------------------------
local function spawnPoopImpactBurst(position: Vector3)
	local folder = prichosFxFolder
	if not folder then
		return
	end

	local anchor = Instance.new("Part")
	anchor.Name = "PoopImpactFX"
	anchor.Size = Vector3.one * 0.6
	anchor.Transparency = 1
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.Position = position
	anchor.Parent = folder

	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	emitter.Color = ColorSequence.new(Color3.fromRGB(108, 72, 30), Color3.fromRGB(68, 52, 22))
	emitter.Lifetime = NumberRange.new(0.4, 0.85)
	emitter.Speed = NumberRange.new(10, 22)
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
	emitter.Parent = anchor
	emitter:Emit(30)
	Debris:AddItem(anchor, 1.2)
end

local function createFlyingBabyModel(startPos: Vector3): Model
	local model = Instance.new("Model")
	model.Name = "FlyingBabyFX"

	local swaddle = Instance.new("Part")
	swaddle.Name = "Swaddle"
	swaddle.Size = Vector3.new(1.1, 1.1, 1.9)
	swaddle.Color = COLORS.BabyBlue
	swaddle.Material = Enum.Material.SmoothPlastic
	swaddle.Anchored = true
	swaddle.CanCollide = false
	swaddle.CanQuery = false
	swaddle.CanTouch = false
	swaddle.CastShadow = false
	swaddle.CFrame = CFrame.new(startPos)
	swaddle.Parent = model

	local head = Instance.new("Part")
	head.Name = "Head"
	head.Shape = Enum.PartType.Ball
	head.Size = Vector3.one * 0.95
	head.Color = Color3.fromRGB(240, 200, 168)
	head.Material = Enum.Material.SmoothPlastic
	head.Anchored = true
	head.CanCollide = false
	head.CanQuery = false
	head.CanTouch = false
	head.CastShadow = false
	head.CFrame = swaddle.CFrame * CFrame.new(0, 0.15, -1.1)
	head.Parent = model

	local cap = Instance.new("Part")
	cap.Name = "Cap"
	cap.Size = Vector3.new(0.85, 0.42, 0.85)
	cap.Color = COLORS.PozoleGold
	cap.Material = Enum.Material.SmoothPlastic
	cap.Anchored = true
	cap.CanCollide = false
	cap.CanQuery = false
	cap.CanTouch = false
	cap.CastShadow = false
	cap.CFrame = head.CFrame * CFrame.new(0, 0.42, 0)
	cap.Parent = model

	model.PrimaryPart = swaddle
	return model
end

BabyProjectileVisual.OnClientEvent:Connect(function(startPos: any, endPos: any, hitMonster: any)
	if typeof(startPos) ~= "Vector3" or typeof(endPos) ~= "Vector3" then
		return
	end
	local folder = prichosFxFolder
	if not folder then
		return
	end

	local baby = createFlyingBabyModel(startPos)
	baby.Parent = folder

	local dist = (endPos - startPos).Magnitude
	local flightDuration = math.clamp(dist / GameConfig.PRICHOS.BABY_THROW_SPEED, 0.08, 0.75)
	local t0 = os.clock()
	local didHit = hitMonster == true

	local conn: RBXScriptConnection? = nil
	conn = RunService.RenderStepped:Connect(function()
		local elapsed = os.clock() - t0
		local alpha = math.clamp(elapsed / flightDuration, 0, 1)
		-- Arco parabólico sutil + giro cómico rápido en el aire
		local pos = startPos:Lerp(endPos, alpha) + Vector3.new(0, math.sin(alpha * math.pi) * 2.2, 0)
		local spin = elapsed * 16
		if baby.Parent then
			baby:PivotTo(CFrame.new(pos) * CFrame.Angles(spin, spin * 0.7, spin * 0.4))
		end

		if alpha >= 1 then
			if conn then
				conn:Disconnect()
				conn = nil
			end
			if baby.Parent then
				baby:Destroy()
			end
			if didHit then
				spawnPoopImpactBurst(endPos)
			end
		end
	end)

	Debris:AddItem(baby, flightDuration + 0.3)
end)

--------------------------------------------------------------------------------
-- 4. EFECTO EN CÁMARA DEL MONSTRUO (PoopScreenSplat: manchas + Blur + sacudida)
--------------------------------------------------------------------------------
local splatContainer = Instance.new("Frame")
splatContainer.Name = "PoopSplatOverlay"
splatContainer.BackgroundTransparency = 1
splatContainer.Size = UDim2.fromScale(1, 1)
splatContainer.Visible = false
splatContainer.ZIndex = 40
splatContainer.Parent = screenGui

local splatBanner = Instance.new("TextLabel")
splatBanner.Name = "SplatTitle"
splatBanner.BackgroundColor3 = Color3.fromRGB(72, 46, 18)
splatBanner.BackgroundTransparency = 0.15
splatBanner.AnchorPoint = Vector2.new(0.5, 0.5)
splatBanner.Position = UDim2.fromScale(0.5, 0.32)
splatBanner.Size = UDim2.fromOffset(360, 52)
splatBanner.Font = Enum.Font.GothamBlack
splatBanner.TextSize = 20
splatBanner.TextColor3 = Color3.fromRGB(255, 232, 130)
splatBanner.TextStrokeTransparency = 0.35
splatBanner.Text = "💩 ¡CÁMARA LLENA DE CACA!"
splatBanner.ZIndex = 48
splatBanner.Parent = splatContainer
addCorner(splatBanner, UDim.new(0, 14))
addStroke(splatBanner, Color3.fromRGB(160, 118, 45), 2, 0.1)

local activeBlur: BlurEffect? = nil
local splatSessionId = 0
local splatShakeEnd = 0
local splatShakePower = 0

local function clearPoopSplat()
	splatSessionId += 1
	splatContainer.Visible = false
	for _, child in splatContainer:GetChildren() do
		if child ~= splatBanner then
			child:Destroy()
		end
	end
	if activeBlur then
		activeBlur:Destroy()
		activeBlur = nil
	end
end

local function createSplatBlob(xScale: number, yScale: number, baseSize: number, color: Color3, duration: number)
	local blob = Instance.new("Frame")
	blob.Name = "SplatBlob"
	blob.BackgroundColor3 = color
	blob.BackgroundTransparency = 0.08
	blob.BorderSizePixel = 0
	blob.AnchorPoint = Vector2.new(0.5, 0.5)
	blob.Position = UDim2.fromScale(xScale, yScale)
	blob.Size = UDim2.fromOffset(baseSize, baseSize * (0.78 + math.random() * 0.35))
	blob.Rotation = math.random(-35, 35)
	blob.ZIndex = 42
	blob.Parent = splatContainer
	addCorner(blob, UDim.new(1, 0))

	local parts: { Frame } = { blob }

	-- Lóbulos irregulares y gota resbalando hacia abajo
	for l = 1, 3 do
		local lobe = Instance.new("Frame")
		lobe.BackgroundColor3 = color
		lobe.BackgroundTransparency = 0.1
		lobe.BorderSizePixel = 0
		lobe.AnchorPoint = Vector2.new(0.5, 0.5)
		local ang = (l / 3) * math.pi * 2 + math.random()
		lobe.Position = UDim2.fromScale(0.5 + math.cos(ang) * 0.38, 0.5 + math.sin(ang) * 0.38)
		lobe.Size = UDim2.fromOffset(baseSize * (0.45 + math.random() * 0.3), baseSize * (0.45 + math.random() * 0.3))
		lobe.ZIndex = 43
		lobe.Parent = blob
		addCorner(lobe, UDim.new(1, 0))
		table.insert(parts, lobe)
	end

	-- Gota que escurre lentamente hacia abajo
	local drip = Instance.new("Frame")
	drip.BackgroundColor3 = color
	drip.BackgroundTransparency = 0.12
	drip.BorderSizePixel = 0
	drip.AnchorPoint = Vector2.new(0.5, 0)
	drip.Position = UDim2.fromScale(0.5 + (math.random() - 0.5) * 0.25, 0.72)
	drip.Size = UDim2.fromOffset(math.max(12, baseSize * 0.18), baseSize * 0.35)
	drip.ZIndex = 42
	drip.Parent = blob
	addCorner(drip, UDim.new(1, 0))
	table.insert(parts, drip)

	-- Deslizamiento lento hacia abajo durante casi toda la duración
	local slideDist = 0.08 + math.random() * 0.14
	TweenService:Create(
		blob,
		TweenInfo.new(duration, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
		{ Position = UDim2.fromScale(xScale, yScale + slideDist) }
	):Play()
	TweenService:Create(
		drip,
		TweenInfo.new(duration * 0.85, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = UDim2.fromOffset(drip.Size.X.Offset, baseSize * (0.95 + math.random() * 0.7)) }
	):Play()

	-- Desvanecimiento suave en los últimos 1.2 s
	local fadeStart = math.max(0.5, duration - 1.2)
	task.delay(fadeStart, function()
		for _, part in parts do
			if part.Parent then
				TweenService:Create(
					part,
					TweenInfo.new(1.15, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
					{ BackgroundTransparency = 1 }
				):Play()
			end
		end
	end)
end

PoopScreenSplat.OnClientEvent:Connect(function(durationArg: any)
	local duration = if typeof(durationArg) == "number" and durationArg > 0
		then durationArg
		else GameConfig.PRICHOS.BABY_POOP_SPLAT_DURATION

	clearPoopSplat()
	local session = splatSessionId

	splatContainer.Visible = true
	splatBanner.BackgroundTransparency = 0.14
	splatBanner.TextTransparency = 0

	-- 12 manchas cafés/verdosas repartidas por toda la pantalla
	for i = 1, 12 do
		local col = POOP_PALETTE[((i - 1) % #POOP_PALETTE) + 1]
		local x = 0.08 + ((i - 1) % 4) * 0.28 + (math.random() - 0.5) * 0.14
		local y = 0.12 + math.floor((i - 1) / 4) * 0.30 + (math.random() - 0.5) * 0.14
		local size = 86 + math.random(0, 68)
		createSplatBlob(math.clamp(x, 0.06, 0.94), math.clamp(y, 0.08, 0.82), size, col, duration)
	end

	-- BlurEffect local fuerte en Lighting
	local blur = Instance.new("BlurEffect")
	blur.Name = "LocalPoopSplatBlur"
	blur.Size = 18
	blur.Enabled = true
	blur.Parent = Lighting
	activeBlur = blur

	-- Sacudida cómica de cámara
	splatShakePower = 0.75
	splatShakeEnd = os.clock() + 0.55

	-- Desvanecimiento suave al final
	local fadeStart = math.max(0.5, duration - 1.2)
	task.delay(fadeStart, function()
		if splatSessionId ~= session then
			return
		end
		TweenService:Create(
			splatBanner,
			TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
			{ BackgroundTransparency = 1, TextTransparency = 1 }
		):Play()
		if activeBlur and activeBlur.Parent then
			TweenService:Create(
				activeBlur,
				TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.In),
				{ Size = 0 }
			):Play()
		end
	end)

	task.delay(duration + 0.1, function()
		if splatSessionId == session then
			clearPoopSplat()
		end
	end)
end)

PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase ~= "Playing" then
		clearPoopSplat()
	end
end)

--------------------------------------------------------------------------------
-- Actualización por frame: botón Bebé, indicador Pozole y sacudida
--------------------------------------------------------------------------------
RunService.RenderStepped:Connect(function()
	local phase = PhaseValue.Value
	local isSurvivor = (phase == "Hiding" or phase == "Playing")
		and LocalPlayer:GetAttribute("Role") == "Survivor"
		and LocalPlayer:GetAttribute("IsGhost") ~= true

	-- Botón del Bebé Arrojadizo
	local hasBaby = isSurvivor and (LocalPlayer:GetAttribute("HasBabyProjectile") == true)
	babyThrowButton.Visible = hasBaby
	if hasBaby then
		local pulse = 0.5 + 0.5 * math.sin(os.clock() * 7)
		babyBtnStroke.Color = COLORS.PrichosPink:Lerp(COLORS.PozoleGold, pulse)
		babyThrowButton.BackgroundTransparency = if phase == "Playing" then 0.08 else 0.45
	end

	-- Indicador de Pozole (Armadura + Boost de velocidad)
	local hasArmor = isSurvivor and (LocalPlayer:GetAttribute("HasPozoleArmor") == true)
	local hasBoost = isSurvivor and (LocalPlayer:GetAttribute("HasPozoleBoost") == true)
	local showPozole = hasArmor or hasBoost
	pozolePill.Visible = showPozole
	if showPozole then
		pozolePill.Position = if hasBaby then UDim2.new(0.5, 0, 1, -118) else UDim2.new(0.5, 0, 1, -66)
		if hasArmor and hasBoost then
			local pulse = 0.5 + 0.5 * math.sin(os.clock() * 9)
			pozoleLabel.Text = "🍲 POZOLE: +VELOCIDAD · 1 GOLPE EXTRA"
			pozoleLabel.TextColor3 = COLORS.PozoleGold
			pozoleStroke.Color = COLORS.PozoleOrange:Lerp(COLORS.PozoleGold, pulse)
		elseif hasArmor then
			pozoleLabel.Text = "🍲 POZOLE: 1 GOLPE EXTRA"
			pozoleLabel.TextColor3 = COLORS.PozoleOrange
			pozoleStroke.Color = COLORS.PozoleOrange
		else
			pozoleLabel.Text = "⚡ POZOLE: BOOST DE VELOCIDAD"
			pozoleLabel.TextColor3 = COLORS.PozoleGold
			pozoleStroke.Color = COLORS.PozoleGold
		end
	end

	-- Sacudida de cámara por impacto del Bebé
	local char = LocalPlayer.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	if hum and splatShakePower > 0 then
		local now = os.clock()
		if now < splatShakeEnd then
			local alpha = math.clamp((splatShakeEnd - now) / 0.55, 0, 1)
			local amp = splatShakePower * alpha
			hum.CameraOffset = Vector3.new((math.random() - 0.5) * 2 * amp, (math.random() - 0.5) * 2 * amp, 0)
		else
			splatShakePower = 0
			hum.CameraOffset = Vector3.zero
		end
	end
end)
