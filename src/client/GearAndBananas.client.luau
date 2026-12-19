--!strict
--[[
	GearAndBananas.client.luau
	Animación/FX de Bananas coleccionables, Gafas de Visión Nocturna ([N] / táctil)
	e indicador pasivo del Inhibidor PEM (Bloque 5).

	Características:
	- Rota y hace flotar en RenderStepped todas las instancias etiquetadas "CollectibleBanana".
	- Al recibir BananaCollected: partículas doradas, sonido ligero y texto flotante
	  ("+10 Bananas" o "+25 ¡BANANA DORADA!").
	- Gafas de Visión Nocturna (solo Survivor vivo con HasNightVision == true):
	  filtro táctico verde local (ColorCorrectionEffect) + marco de visor + PointLight
	  local en HumanoidRootPart que permite ver en el apagón EMP SIN tocar Lighting del servidor.
	- Indicador discreto de Inhibidor PEM cuando HasEMPInhibitor == true.

	Rojo: src/client/GearAndBananas.client.luau -> StarterPlayer.StarterPlayerScripts.Client.GearAndBananas
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local SoundService = game:GetService("SoundService")
local Debris = game:GetService("Debris")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local EMPMinimapJammedValue = RoundStateFolder:WaitForChild("EMPMinimapJammed") :: BoolValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local BananaCollected = RemotesFolder:WaitForChild("BananaCollected") :: RemoteEvent

--------------------------------------------------------------------------------
-- Constantes visuales
--------------------------------------------------------------------------------
local BANANA_TAG = "CollectibleBanana"
local PICKUP_SOUND_ID = "rbxassetid://12221967" -- Sonido clásico público de recolección

local COLORS = {
	Bg = Color3.fromRGB(16, 18, 26),
	NVGreen = Color3.fromRGB(72, 235, 130),
	NVGreenDark = Color3.fromRGB(18, 48, 30),
	PEMAccent = Color3.fromRGB(165, 130, 255),
	BananaGold = Color3.fromRGB(255, 215, 68),
	TextMain = Color3.fromRGB(245, 248, 255),
	TextMuted = Color3.fromRGB(168, 178, 200),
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
	stroke.Transparency = transparency or 0.3
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = parent
	return stroke
end

-- Carpeta local de partículas de recolección
local localFxFolder = workspace:FindFirstChild("GearBananaLocalFX") :: Folder?
if not localFxFolder then
	local folder = Instance.new("Folder")
	folder.Name = "GearBananaLocalFX"
	folder.Parent = workspace
	localFxFolder = folder
end

--------------------------------------------------------------------------------
-- ScreenGui principal
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("GearAndBananasHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "GearAndBananasHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 13
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- 1. ANIMACIÓN DE BANANAS DEL MAPA (CollectionService "CollectibleBanana")
--------------------------------------------------------------------------------
type AnimatedBanana = {
	basePos: Vector3,
	phaseOffset: number,
}

local animatedBananas: { [Model]: AnimatedBanana } = {}

local function registerBanana(inst: Instance)
	if not inst:IsA("Model") then
		return
	end
	local baseAttr = inst:GetAttribute("BasePosition")
	local basePos = if typeof(baseAttr) == "Vector3" then baseAttr else inst:GetPivot().Position
	local phaseAttr = inst:GetAttribute("PhaseOffset")
	local phaseOffset = if typeof(phaseAttr) == "number" then phaseAttr else (math.random() * math.pi * 2)
	animatedBananas[inst] = {
		basePos = basePos,
		phaseOffset = phaseOffset,
	}
end

local function unregisterBanana(inst: Instance)
	if inst:IsA("Model") then
		animatedBananas[inst] = nil
	end
end

for _, tagged in CollectionService:GetTagged(BANANA_TAG) do
	registerBanana(tagged)
end
CollectionService:GetInstanceAddedSignal(BANANA_TAG):Connect(registerBanana)
CollectionService:GetInstanceRemovedSignal(BANANA_TAG):Connect(unregisterBanana)

--------------------------------------------------------------------------------
-- 2. FEEDBACK DE RECOLECCIÓN DE BANANAS (Partículas, sonido y texto flotante)
--------------------------------------------------------------------------------
local pickupSound = Instance.new("Sound")
pickupSound.Name = "BananaPickupSound"
pickupSound.SoundId = PICKUP_SOUND_ID
pickupSound.Volume = 0.45
pickupSound.Parent = screenGui

local function spawnBananaPickupParticles(position: Vector3, isGolden: boolean)
	local folder = localFxFolder
	if not folder then
		return
	end
	local anchor = Instance.new("Part")
	anchor.Name = "BananaCollectFX"
	anchor.Size = Vector3.one * 0.4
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
	emitter.Color = if isGolden
		then ColorSequence.new(Color3.fromRGB(255, 250, 185), Color3.fromRGB(255, 195, 35))
		else ColorSequence.new(Color3.fromRGB(255, 240, 120), Color3.fromRGB(255, 210, 50))
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.3, 0.65)
	emitter.Speed = NumberRange.new(8, 18)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Drag = 3
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, if isGolden then 0.55 else 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = anchor
	emitter:Emit(if isGolden then 24 else 12)
	Debris:AddItem(anchor, 0.9)
end

local function spawnFloatingBananaText(value: number, isGolden: boolean)
	local label = Instance.new("TextLabel")
	label.Name = "BananaPopup"
	label.BackgroundTransparency = 1
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Position = UDim2.new(0.5 + (math.random() - 0.5) * 0.08, 0, 0.62, 0)
	label.Size = UDim2.fromOffset(260, 34)
	label.Font = Enum.Font.GothamBlack
	label.TextSize = if isGolden then 21 else 16
	label.TextColor3 = if isGolden then Color3.fromRGB(255, 232, 95) else COLORS.BananaGold
	label.TextStrokeColor3 = Color3.fromRGB(24, 16, 4)
	label.TextStrokeTransparency = 0.25
	label.TextTransparency = 0
	label.Text = if isGolden
		then ("+%d ¡BANANA DORADA!"):format(value)
		else ("+%d Bananas"):format(value)
	label.ZIndex = 20
	label.Parent = screenGui

	local targetPos = UDim2.new(label.Position.X.Scale, 0, 0.52, 0)
	local tween = TweenService:Create(
		label,
		TweenInfo.new(1.05, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Position = targetPos, TextTransparency = 1, TextStrokeTransparency = 1 }
	)
	tween:Play()
	tween.Completed:Connect(function()
		if label.Parent then
			label:Destroy()
		end
	end)
end

BananaCollected.OnClientEvent:Connect(function(value: any, isGolden: any, pos: any)
	local amount = if typeof(value) == "number" then math.floor(value) else 10
	local golden = isGolden == true

	pickupSound.PlaybackSpeed = if golden then 1.35 else 1.05
	pcall(function()
		SoundService:PlayLocalSound(pickupSound)
	end)

	if typeof(pos) == "Vector3" then
		spawnBananaPickupParticles(pos, golden)
	end
	spawnFloatingBananaText(amount, golden)
end)

--------------------------------------------------------------------------------
-- 3. GAFAS DE VISIÓN NOCTURNA (solo Survivor con HasNightVision == true)
--------------------------------------------------------------------------------
-- Marco sutil de visor nocturno (solo visible cuando las gafas están encendidas)
local nvOverlay = Instance.new("Frame")
nvOverlay.Name = "NightVisionOverlay"
nvOverlay.BackgroundColor3 = Color3.fromRGB(40, 145, 70)
nvOverlay.BackgroundTransparency = 0.88
nvOverlay.BorderSizePixel = 0
nvOverlay.Size = UDim2.fromScale(1, 1)
nvOverlay.Visible = false
nvOverlay.ZIndex = 1
nvOverlay.Parent = screenGui

local nvBorderStroke = Instance.new("UIStroke")
nvBorderStroke.Color = COLORS.NVGreen
nvBorderStroke.Thickness = 6
nvBorderStroke.Transparency = 0.6
nvBorderStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
nvBorderStroke.Parent = nvOverlay

local nvStatusTag = Instance.new("TextLabel")
nvStatusTag.Name = "NVStatus"
nvStatusTag.BackgroundColor3 = COLORS.NVGreenDark
nvStatusTag.BackgroundTransparency = 0.25
nvStatusTag.AnchorPoint = Vector2.new(1, 1)
nvStatusTag.Position = UDim2.new(1, -20, 1, -134)
nvStatusTag.Size = UDim2.fromOffset(154, 22)
nvStatusTag.Font = Enum.Font.GothamBlack
nvStatusTag.TextSize = 10
nvStatusTag.TextColor3 = COLORS.NVGreen
nvStatusTag.Text = "🕶️ VISIÓN NOCTURNA ON"
nvStatusTag.ZIndex = 2
nvStatusTag.Parent = nvOverlay
addCorner(nvStatusTag, UDim.new(1, 0))
addStroke(nvStatusTag, COLORS.NVGreen, 1, 0.35)

-- Botón HUD para encender/apagar Gafas (justo encima del Arma Congeladora en esquina inferior derecha)
local nvToggleButton = Instance.new("TextButton")
nvToggleButton.Name = "NightVisionButton"
nvToggleButton.AutoButtonColor = false
nvToggleButton.BackgroundColor3 = COLORS.Bg
nvToggleButton.BackgroundTransparency = 0.14
nvToggleButton.AnchorPoint = Vector2.new(1, 1)
nvToggleButton.Position = UDim2.new(1, -20, 1, -88)
nvToggleButton.Size = UDim2.fromOffset(154, 42)
nvToggleButton.Font = Enum.Font.GothamBlack
nvToggleButton.TextSize = 12
nvToggleButton.TextColor3 = COLORS.TextMain
nvToggleButton.Text = if UserInputService.TouchEnabled then "🕶️ NOCTURNA: OFF" else "🕶️ [N] NOCTURNA: OFF"
nvToggleButton.Visible = false
nvToggleButton.ZIndex = 14
nvToggleButton.Parent = screenGui
addCorner(nvToggleButton, UDim.new(0, 12))
local nvButtonStroke = addStroke(nvToggleButton, COLORS.NVGreen, 1.4, 0.45)

-- Indicador pasivo de Inhibidor PEM debajo del minimapa (se oculta cuando Minimap muestra "PEM PROTEGIDO")
local pemPassivePill = Instance.new("TextLabel")
pemPassivePill.Name = "PEMPassivePill"
pemPassivePill.BackgroundColor3 = COLORS.Bg
pemPassivePill.BackgroundTransparency = 0.16
pemPassivePill.AnchorPoint = Vector2.new(0.5, 0)
pemPassivePill.Position = UDim2.new(0, 14 + 71, 0, 66 + 142 + 6)
pemPassivePill.Size = UDim2.fromOffset(124, 22)
pemPassivePill.Font = Enum.Font.GothamBold
pemPassivePill.TextSize = 10
pemPassivePill.TextColor3 = COLORS.PEMAccent
pemPassivePill.Text = "🛡️ INHIBIDOR PEM"
pemPassivePill.Visible = false
pemPassivePill.ZIndex = 11
pemPassivePill.Parent = screenGui
addCorner(pemPassivePill, UDim.new(1, 0))
addStroke(pemPassivePill, COLORS.PEMAccent, 1.2, 0.35)

-- Efectos locales de Gafas Nocturnas (nunca tocan propiedades base de Lighting del servidor)
local nvEnabled = false
local nvColorCorrection: ColorCorrectionEffect? = nil
local nvPointLight: PointLight? = nil

local function cleanupNightVisionEffects()
	nvEnabled = false
	nvOverlay.Visible = false
	if nvColorCorrection then
		nvColorCorrection:Destroy()
		nvColorCorrection = nil
	end
	if nvPointLight then
		nvPointLight:Destroy()
		nvPointLight = nil
	end
end

local function ensureNightVisionEffects()
	nvOverlay.Visible = true

	if not nvColorCorrection or not nvColorCorrection.Parent then
		local existing = Lighting:FindFirstChild("LocalNightVisionCC")
		if existing and existing:IsA("ColorCorrectionEffect") then
			existing:Destroy()
		end
		local cc = Instance.new("ColorCorrectionEffect")
		cc.Name = "LocalNightVisionCC"
		cc.Brightness = 0.24
		cc.Contrast = 0.18
		cc.Saturation = -0.35
		cc.TintColor = Color3.fromRGB(115, 255, 145)
		cc.Enabled = true
		cc.Parent = Lighting
		nvColorCorrection = cc
	end

	local char = LocalPlayer.Character
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	if root and root:IsA("BasePart") then
		if not nvPointLight or nvPointLight.Parent ~= root then
			if nvPointLight then
				nvPointLight:Destroy()
			end
			local light = Instance.new("PointLight")
			light.Name = "LocalNightVisionLight"
			light.Color = Color3.fromRGB(165, 255, 185)
			light.Brightness = 2.8
			light.Range = 60
			light.Shadows = false
			light.Parent = root
			nvPointLight = light
		end
	end
end

local function canUseNightVision(): boolean
	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return false
	end
	if LocalPlayer:GetAttribute("Role") ~= "Survivor" or LocalPlayer:GetAttribute("IsGhost") == true then
		return false
	end
	if LocalPlayer:GetAttribute("HasNightVision") ~= true then
		return false
	end
	local char = LocalPlayer.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	return hum ~= nil and hum.Health > 0
end

local function refreshNightVisionButton()
	local prefix = if UserInputService.TouchEnabled then "🕶️ NOCTURNA: " else "🕶️ [N] NOCTURNA: "
	if nvEnabled then
		nvToggleButton.Text = prefix .. "ON"
		nvToggleButton.BackgroundColor3 = COLORS.NVGreenDark
		nvToggleButton.TextColor3 = COLORS.NVGreen
		nvButtonStroke.Color = COLORS.NVGreen
		nvButtonStroke.Transparency = 0.1
	else
		nvToggleButton.Text = prefix .. "OFF"
		nvToggleButton.BackgroundColor3 = COLORS.Bg
		nvToggleButton.TextColor3 = COLORS.TextMain
		nvButtonStroke.Color = COLORS.NVGreen
		nvButtonStroke.Transparency = 0.55
	end
end

local function toggleNightVision()
	if not canUseNightVision() then
		cleanupNightVisionEffects()
		return
	end
	nvEnabled = not nvEnabled
	if nvEnabled then
		ensureNightVisionEffects()
	else
		cleanupNightVisionEffects()
	end
	refreshNightVisionButton()
end

nvToggleButton.Activated:Connect(toggleNightVision)

UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.N then
		toggleNightVision()
	end
end)

LocalPlayer.CharacterRemoving:Connect(function()
	if nvPointLight then
		nvPointLight:Destroy()
		nvPointLight = nil
	end
end)

--------------------------------------------------------------------------------
-- Bucle RenderStepped: animación de bananas + sincronización de gafas/PEM
--------------------------------------------------------------------------------
RunService.RenderStepped:Connect(function()
	local now = os.clock()

	-- 1) Rotación y flotación suave de las bananas del mapa
	for model, data in animatedBananas do
		if model.Parent then
			local bob = math.sin(now * 2.8 + data.phaseOffset) * 0.45
			local yaw = now * 1.9 + data.phaseOffset
			model:PivotTo(CFrame.new(data.basePos + Vector3.new(0, bob, 0)) * CFrame.Angles(0, yaw, math.rad(16)))
		else
			animatedBananas[model] = nil
		end
	end

	-- 2) Estado de Gafas de Visión Nocturna
	local nvAvailable = canUseNightVision()
	nvToggleButton.Visible = nvAvailable
	if nvAvailable then
		if nvEnabled then
			ensureNightVisionEffects()
		end
		refreshNightVisionButton()
	else
		if nvEnabled or nvColorCorrection ~= nil or nvPointLight ~= nil then
			cleanupNightVisionEffects()
		end
	end

	-- 3) Indicador pasivo de Inhibidor PEM
	local phase = PhaseValue.Value
	local isAliveSurvivor = (phase == "Hiding" or phase == "Playing")
		and LocalPlayer:GetAttribute("Role") == "Survivor"
		and LocalPlayer:GetAttribute("IsGhost") ~= true
	local hasPEM = LocalPlayer:GetAttribute("HasEMPInhibitor") == true
	-- Cuando EMPMinimapJammed es true, Minimap muestra "🛡️ PEM PROTEGIDO" en esta misma posición
	pemPassivePill.Visible = isAliveSurvivor and hasPEM and not EMPMinimapJammedValue.Value
end)
