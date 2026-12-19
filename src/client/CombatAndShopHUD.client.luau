--!strict
--[[
	CombatAndShopHUD.client.luau
	Interfaz y efectos visuales del Bloque 3:
	- Arma Congeladora (solo Survivor en Playing): tecla F en PC o botón táctil,
	  contador de balas (3/3), cooldown, rayo de hielo Neon + partículas de escarcha
	  y bloque/brillo helado sobre el monstruo congelado.
	- Barra de Vida del Monstruo debajo de la pill superior (parpadea en azul al recibir daño).
	- Tarjeta de Oferta de 10 Robux (Revivir / Evolución a Monstruo Alfa) durante 7 s con
	  barra de tiempo y botón X para cerrar.

	Rojo: src/client/CombatAndShopHUD.client.luau -> StarterPlayer.StarterPlayerScripts.Client.CombatAndShopHUD
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local GlobalVisionActiveValue = RoundStateFolder:WaitForChild("GlobalVisionActive") :: BoolValue
local EMPVisionActiveValue = RoundStateFolder:WaitForChild("EMPVisionActive") :: BoolValue
local BossHealthValue = RoundStateFolder:WaitForChild("BossHealth") :: NumberValue
local BossMaxHealthValue = RoundStateFolder:WaitForChild("BossMaxHealth") :: NumberValue
local BossNameValue = RoundStateFolder:WaitForChild("BossName") :: StringValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local FireFreezeGun = RemotesFolder:WaitForChild("FireFreezeGun") :: RemoteEvent
local FreezeBeamFired = RemotesFolder:WaitForChild("FreezeBeamFired") :: RemoteEvent
local MonsterFrozenEffect = RemotesFolder:WaitForChild("MonsterFrozenEffect") :: RemoteEvent
local ShowOffer = RemotesFolder:WaitForChild("ShowOffer") :: RemoteEvent
local RequestPurchaseOffer = RemotesFolder:WaitForChild("RequestPurchaseOffer") :: RemoteEvent
local OfferResult = RemotesFolder:WaitForChild("OfferResult") :: RemoteEvent

--------------------------------------------------------------------------------
-- Paleta de colores y utilidades
--------------------------------------------------------------------------------
local COLORS = {
	Bg = Color3.fromRGB(16, 18, 26),
	BarBg = Color3.fromRGB(30, 34, 48),
	Stroke = Color3.fromRGB(68, 76, 98),
	TextMain = Color3.fromRGB(245, 248, 255),
	TextMuted = Color3.fromRGB(168, 178, 200),
	IceCyan = Color3.fromRGB(95, 225, 255),
	IceLight = Color3.fromRGB(190, 245, 255),
	BossRed = Color3.fromRGB(235, 58, 72),
	ReviveGreen = Color3.fromRGB(68, 220, 145),
	ApexPurple = Color3.fromRGB(198, 72, 255),
	RobuxGold = Color3.fromRGB(255, 210, 72),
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

-- Carpeta local de efectos visuales del Arma Congeladora
local combatFxFolder = workspace:FindFirstChild("CombatLocalFX") :: Folder?
if not combatFxFolder then
	local folder = Instance.new("Folder")
	folder.Name = "CombatLocalFX"
	folder.Parent = workspace
	combatFxFolder = folder
end

--------------------------------------------------------------------------------
-- ScreenGui principal
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("CombatAndShopHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "CombatAndShopHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 17
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- 1. BARRA DE VIDA DEL MONSTRUO (debajo de la pill superior de ronda)
--------------------------------------------------------------------------------
local bossFrame = Instance.new("Frame")
bossFrame.Name = "BossHealthBar"
bossFrame.BackgroundColor3 = COLORS.Bg
bossFrame.BackgroundTransparency = 0.16
bossFrame.AnchorPoint = Vector2.new(0.5, 0)
bossFrame.Position = UDim2.new(0.5, 0, 0, 60)
bossFrame.Size = UDim2.fromOffset(264, 26)
bossFrame.Visible = false
bossFrame.Parent = screenGui
addCorner(bossFrame, UDim.new(1, 0))
local bossStroke = addStroke(bossFrame, COLORS.BossRed, 1.4, 0.35)

local bossTrack = Instance.new("Frame")
bossTrack.Name = "Track"
bossTrack.BackgroundColor3 = COLORS.BarBg
bossTrack.BorderSizePixel = 0
bossTrack.AnchorPoint = Vector2.new(0.5, 0.5)
bossTrack.Position = UDim2.fromScale(0.5, 0.5)
bossTrack.Size = UDim2.new(1, -10, 1, -8)
bossTrack.ClipsDescendants = true
bossTrack.Parent = bossFrame
addCorner(bossTrack, UDim.new(1, 0))

local bossFill = Instance.new("Frame")
bossFill.Name = "Fill"
bossFill.BackgroundColor3 = COLORS.BossRed
bossFill.BorderSizePixel = 0
bossFill.Size = UDim2.fromScale(1, 1)
bossFill.Parent = bossTrack
addCorner(bossFill, UDim.new(1, 0))

local bossText = Instance.new("TextLabel")
bossText.Name = "Label"
bossText.BackgroundTransparency = 1
bossText.Size = UDim2.fromScale(1, 1)
bossText.Font = Enum.Font.GothamBlack
bossText.TextSize = 11
bossText.TextColor3 = COLORS.TextMain
bossText.TextStrokeTransparency = 0.55
bossText.Text = "MONSTRUO: 100 / 100 HP"
bossText.ZIndex = 3
bossText.Parent = bossFrame

local lastBossHp = BossHealthValue.Value

local function updateBossBar(flashIce: boolean)
	local phase = PhaseValue.Value
	local maxHp = BossMaxHealthValue.Value
	local hp = math.clamp(BossHealthValue.Value, 0, math.max(maxHp, 1))
	local show = (phase == "Playing") and (maxHp > 0)
	bossFrame.Visible = show
	if not show then
		return
	end

	-- Evita solaparse con VisionBanner de RoundHUD cuando la Visión Global/EMP está activa
	local visionVisible = GlobalVisionActiveValue.Value or EMPVisionActiveValue.Value
	local targetY = if visionVisible then 88 else 60
	bossFrame.Position = UDim2.new(0.5, 0, 0, targetY)

	local nameText = if BossNameValue.Value ~= "" then BossNameValue.Value else "MONSTRUO"
	bossText.Text = ("%s: %d / %d HP"):format(nameText, math.floor(hp + 0.5), math.floor(maxHp + 0.5))

	local ratio = math.clamp(hp / maxHp, 0, 1)
	TweenService:Create(
		bossFill,
		TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Size = UDim2.fromScale(ratio, 1) }
	):Play()

	if flashIce then
		bossFill.BackgroundColor3 = COLORS.IceCyan
		bossStroke.Color = COLORS.IceCyan
		TweenService:Create(
			bossFill,
			TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ BackgroundColor3 = COLORS.BossRed }
		):Play()
		TweenService:Create(
			bossStroke,
			TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Color = COLORS.BossRed }
		):Play()
	end
end

BossHealthValue.Changed:Connect(function(newHp: number)
	local tookDamage = newHp < lastBossHp
	lastBossHp = newHp
	updateBossBar(tookDamage)
end)
BossMaxHealthValue.Changed:Connect(function()
	updateBossBar(false)
end)
BossNameValue.Changed:Connect(function()
	updateBossBar(false)
end)
PhaseValue.Changed:Connect(function()
	lastBossHp = BossHealthValue.Value
	updateBossBar(false)
end)
GlobalVisionActiveValue.Changed:Connect(function()
	updateBossBar(false)
end)
EMPVisionActiveValue.Changed:Connect(function()
	updateBossBar(false)
end)

--------------------------------------------------------------------------------
-- 2. BOTÓN DE ARMA CONGELADORA (solo Survivor en Playing, esquina inferior derecha)
--------------------------------------------------------------------------------
local freezeButton = Instance.new("TextButton")
freezeButton.Name = "FreezeGunButton"
freezeButton.AutoButtonColor = false
freezeButton.Text = ""
freezeButton.BackgroundColor3 = COLORS.Bg
freezeButton.BackgroundTransparency = 0.14
freezeButton.AnchorPoint = Vector2.new(1, 1)
-- Debajo del botón derecho de mano de GorillaMovement (-190) y lejos del minimapa/sigilo
freezeButton.Position = UDim2.new(1, -20, 1, -24)
freezeButton.Size = UDim2.fromOffset(154, 56)
freezeButton.ClipsDescendants = true
freezeButton.Visible = false
freezeButton.Parent = screenGui
addCorner(freezeButton, UDim.new(0, 14))
local freezeStroke = addStroke(freezeButton, COLORS.IceCyan, 1.6, 0.25)

local freezeTitle = Instance.new("TextLabel")
freezeTitle.Name = "Title"
freezeTitle.BackgroundTransparency = 1
freezeTitle.Position = UDim2.fromOffset(10, 7)
freezeTitle.Size = UDim2.new(1, -20, 0, 20)
freezeTitle.Font = Enum.Font.GothamBlack
freezeTitle.TextSize = 12
freezeTitle.TextXAlignment = Enum.TextXAlignment.Left
freezeTitle.TextColor3 = COLORS.IceLight
freezeTitle.Text = if UserInputService.TouchEnabled then "❄️ CONGELAR" else "❄️ [F] CONGELAR"
freezeTitle.Parent = freezeButton

local freezeAmmoLabel = Instance.new("TextLabel")
freezeAmmoLabel.Name = "Ammo"
freezeAmmoLabel.BackgroundTransparency = 1
freezeAmmoLabel.Position = UDim2.fromOffset(10, 29)
freezeAmmoLabel.Size = UDim2.new(1, -20, 0, 20)
freezeAmmoLabel.Font = Enum.Font.GothamBold
freezeAmmoLabel.TextSize = 14
freezeAmmoLabel.TextXAlignment = Enum.TextXAlignment.Left
freezeAmmoLabel.TextColor3 = COLORS.IceCyan
freezeAmmoLabel.Text = "3 / 3"
freezeAmmoLabel.Parent = freezeButton

local freezeCooldownOverlay = Instance.new("Frame")
freezeCooldownOverlay.Name = "CooldownOverlay"
freezeCooldownOverlay.BackgroundColor3 = Color3.fromRGB(8, 12, 20)
freezeCooldownOverlay.BackgroundTransparency = 0.28
freezeCooldownOverlay.BorderSizePixel = 0
freezeCooldownOverlay.AnchorPoint = Vector2.new(0, 1)
freezeCooldownOverlay.Position = UDim2.fromScale(0, 1)
freezeCooldownOverlay.Size = UDim2.fromScale(1, 0)
freezeCooldownOverlay.Visible = false
freezeCooldownOverlay.ZIndex = 5
freezeCooldownOverlay.Parent = freezeButton

local freezeCooldownText = Instance.new("TextLabel")
freezeCooldownText.Name = "CooldownText"
freezeCooldownText.BackgroundTransparency = 1
freezeCooldownText.Size = UDim2.fromScale(1, 1)
freezeCooldownText.Font = Enum.Font.GothamBlack
freezeCooldownText.TextSize = 16
freezeCooldownText.TextColor3 = Color3.new(1, 1, 1)
freezeCooldownText.Text = ""
freezeCooldownText.Visible = false
freezeCooldownText.ZIndex = 6
freezeCooldownText.Parent = freezeButton

local localCooldownUntil = 0

local function isLocalAliveSurvivor(): boolean
	if PhaseValue.Value ~= "Playing" then
		return false
	end
	if LocalPlayer:GetAttribute("Role") ~= "Survivor" or LocalPlayer:GetAttribute("IsGhost") == true then
		return false
	end
	if LocalPlayer:GetAttribute("IsFrozen") == true then
		return false
	end
	local char = LocalPlayer.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	return hum ~= nil and hum.Health > 0
end

local function tryFireFreezeGun()
	if not isLocalAliveSurvivor() then
		return
	end
	local ammoAttr = LocalPlayer:GetAttribute("FreezeAmmo")
	local ammo = if typeof(ammoAttr) == "number" then ammoAttr else 0
	if ammo <= 0 then
		return
	end

	local now = os.clock()
	if now < localCooldownUntil then
		return
	end

	local camera = workspace.CurrentCamera
	if not camera then
		return
	end

	localCooldownUntil = now + GameConfig.FREEZE_GUN_COOLDOWN
	FireFreezeGun:FireServer(camera.CFrame.Position, camera.CFrame.LookVector)
end

freezeButton.Activated:Connect(tryFireFreezeGun)

UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.F then
		tryFireFreezeGun()
	end
end)

--------------------------------------------------------------------------------
-- 3. EFECTOS VISUALES: Rayo de Hielo y Congelamiento del Monstruo
--------------------------------------------------------------------------------
local function spawnFrostBurst(position: Vector3, count: number, ringRadius: number)
	local folder = combatFxFolder
	if not folder then
		return
	end

	local anchor = Instance.new("Part")
	anchor.Name = "FrostImpact"
	anchor.Shape = Enum.PartType.Ball
	anchor.Size = Vector3.one * 0.7
	anchor.Material = Enum.Material.Neon
	anchor.Color = COLORS.IceCyan
	anchor.Transparency = 0.2
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanQuery = false
	anchor.CanTouch = false
	anchor.CastShadow = false
	anchor.Position = position
	anchor.Parent = folder

	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	emitter.Color = ColorSequence.new(COLORS.IceLight, COLORS.IceCyan)
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.25, 0.55)
	emitter.Speed = NumberRange.new(10, 22)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Drag = 4
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = anchor
	emitter:Emit(count)

	TweenService:Create(anchor, TweenInfo.new(0.32, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * ringRadius,
		Transparency = 1,
	}):Play()
	Debris:AddItem(anchor, 0.8)
end

FreezeBeamFired.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) ~= "table" or typeof(payload.EndPos) ~= "Vector3" then
		return
	end
	local folder = combatFxFolder
	if not folder then
		return
	end

	local startPos = if typeof(payload.StartPos) == "Vector3" then payload.StartPos else payload.EndPos
	-- Si somos el tirador en primera persona, desplazamos ligeramente el origen para un ángulo limpio
	if payload.Shooter == LocalPlayer and workspace.CurrentCamera then
		local camCF = workspace.CurrentCamera.CFrame
		startPos = (camCF * CFrame.new(0.65, -0.45, -1.2)).Position
	end

	local endPos = payload.EndPos
	local diff = endPos - startPos
	local length = diff.Magnitude
	if length > 0.2 then
		local beam = Instance.new("Part")
		beam.Name = "FreezeBeam"
		beam.Material = Enum.Material.Neon
		beam.Color = COLORS.IceCyan
		beam.Transparency = 0.05
		beam.Anchored = true
		beam.CanCollide = false
		beam.CanQuery = false
		beam.CanTouch = false
		beam.CastShadow = false
		beam.Size = Vector3.new(0.32, 0.32, length)
		beam.CFrame = CFrame.lookAt((startPos + endPos) * 0.5, endPos)
		beam.Parent = folder

		TweenService:Create(beam, TweenInfo.new(0.32, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(0.04, 0.04, length),
			Transparency = 1,
		}):Play()
		Debris:AddItem(beam, 0.4)
	end

	local hitMonster = payload.HitMonster == true
	spawnFrostBurst(endPos, if hitMonster then 24 else 10, if hitMonster then 4.5 else 2.2)
end)

-- Efecto de bloque helado + Highlight alrededor del monstruo congelado
local activeIceShells: { [Player]: { block: Part, highlight: Highlight?, token: number } } = {}

local function clearIceShell(target: Player)
	local data = activeIceShells[target]
	if not data then
		return
	end
	if data.block and data.block.Parent then
		data.block:Destroy()
	end
	if data.highlight and data.highlight.Parent then
		data.highlight:Destroy()
	end
	activeIceShells[target] = nil
end

local function spawnIceShatter(position: Vector3)
	local folder = combatFxFolder
	if not folder then
		return
	end
	spawnFrostBurst(position, 32, 6)

	for i = 1, 12 do
		local shard = Instance.new("Part")
		shard.Name = "IceShard"
		shard.Size = Vector3.new(0.4 + math.random() * 0.5, 0.5 + math.random() * 0.6, 0.3 + math.random() * 0.4)
		shard.Material = Enum.Material.Ice
		shard.Color = if i % 2 == 0 then COLORS.IceCyan else COLORS.IceLight
		shard.Transparency = 0.25
		shard.Anchored = true
		shard.CanCollide = false
		shard.CanQuery = false
		shard.CanTouch = false
		shard.CFrame = CFrame.new(position) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		shard.Parent = folder

		local angle = (i / 12) * math.pi * 2 + (math.random() - 0.5) * 0.3
		local dist = 3.5 + math.random() * 4.5
		local targetPos = position + Vector3.new(math.cos(angle) * dist, 1 + math.random() * 4, math.sin(angle) * dist)
		TweenService:Create(shard, TweenInfo.new(0.65, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = CFrame.new(targetPos) * CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6),
			Size = Vector3.one * 0.05,
			Transparency = 1,
		}):Play()
		Debris:AddItem(shard, 0.8)
	end
end

MonsterFrozenEffect.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	local folder = combatFxFolder
	if not folder then
		return
	end

	local target = payload.Target :: Player?
	local position = payload.Position :: Vector3?
	local duration = if typeof(payload.Duration) == "number" then payload.Duration else GameConfig.FREEZE_GUN_STUN_DURATION
	local shattered = payload.Shattered == true

	if target then
		clearIceShell(target)
	end

	if shattered then
		if position then
			spawnIceShatter(position)
		end
		return
	end

	if not target or not target.Character then
		return
	end
	local char = target.Character
	local root = char:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end

	local _, bboxSize = char:GetBoundingBox()
	local shellSize = Vector3.new(
		math.max(bboxSize.X + 1.2, 4.5),
		math.max(bboxSize.Y + 0.8, 6.0),
		math.max(bboxSize.Z + 1.2, 4.5)
	)

	local iceBlock = Instance.new("Part")
	iceBlock.Name = "IceShell_" .. target.Name
	iceBlock.Material = Enum.Material.Ice
	iceBlock.Color = COLORS.IceCyan
	iceBlock.Transparency = 0.52
	iceBlock.Reflectance = 0.2
	iceBlock.Anchored = true
	iceBlock.CanCollide = false
	iceBlock.CanQuery = false
	iceBlock.CanTouch = false
	iceBlock.CastShadow = false
	iceBlock.Size = shellSize * 0.4
	iceBlock.CFrame = root.CFrame
	iceBlock.Parent = folder

	local emitter = Instance.new("ParticleEmitter")
	emitter.Color = ColorSequence.new(COLORS.IceLight, COLORS.IceCyan)
	emitter.LightEmission = 0.8
	emitter.Rate = 16
	emitter.Lifetime = NumberRange.new(0.5, 1.0)
	emitter.Speed = NumberRange.new(1, 3)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.2),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = iceBlock

	local highlight = Instance.new("Highlight")
	highlight.Name = "FrozenHighlight_" .. target.Name
	highlight.Adornee = char
	highlight.DepthMode = Enum.HighlightDepthMode.Occluded
	highlight.FillColor = COLORS.IceCyan
	highlight.OutlineColor = COLORS.IceLight
	highlight.FillTransparency = 0.55
	highlight.OutlineTransparency = 0.1
	highlight.Parent = folder

	TweenService:Create(iceBlock, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = shellSize,
	}):Play()

	local token = os.clock()
	activeIceShells[target] = {
		block = iceBlock,
		highlight = highlight,
		token = token,
	}

	task.delay(duration, function()
		local current = activeIceShells[target]
		if not current or current.token ~= token then
			return
		end
		emitter.Enabled = false
		local fade = TweenService:Create(iceBlock, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Transparency = 1,
			Size = shellSize * 1.15,
		})
		fade:Play()
		task.delay(0.28, function()
			if activeIceShells[target] and activeIceShells[target].token == token then
				clearIceShell(target)
			end
		end)
	end)
end)

Players.PlayerRemoving:Connect(clearIceShell)

--------------------------------------------------------------------------------
-- 4. TARJETA DE OFERTA 10 ROBUX (Centro-abajo durante 7 s + barra + botón X)
--------------------------------------------------------------------------------
local offerCard = Instance.new("Frame")
offerCard.Name = "OfferCard"
offerCard.BackgroundColor3 = COLORS.Bg
offerCard.BackgroundTransparency = 0.08
offerCard.AnchorPoint = Vector2.new(0.5, 1)
-- Encima del panel de Fantasma/Sigilo para nunca tapar botones inferiores
offerCard.Position = UDim2.new(0.5, 0, 1, -118)
offerCard.Size = UDim2.fromOffset(336, 112)
offerCard.ClipsDescendants = true
offerCard.Visible = false
offerCard.ZIndex = 20
offerCard.Parent = screenGui
addCorner(offerCard, UDim.new(0, 14))
local offerStroke = addStroke(offerCard, COLORS.RobuxGold, 1.8, 0.15)

local offerCloseBtn = Instance.new("TextButton")
offerCloseBtn.Name = "CloseButton"
offerCloseBtn.BackgroundColor3 = Color3.fromRGB(38, 42, 58)
offerCloseBtn.BackgroundTransparency = 0.2
offerCloseBtn.AnchorPoint = Vector2.new(1, 0)
offerCloseBtn.Position = UDim2.new(1, -8, 0, 8)
offerCloseBtn.Size = UDim2.fromOffset(26, 26)
offerCloseBtn.Font = Enum.Font.GothamBlack
offerCloseBtn.TextSize = 13
offerCloseBtn.TextColor3 = COLORS.TextMuted
offerCloseBtn.Text = "X"
offerCloseBtn.ZIndex = 24
offerCloseBtn.Parent = offerCard
addCorner(offerCloseBtn, UDim.new(1, 0))

local offerDescLabel = Instance.new("TextLabel")
offerDescLabel.Name = "Description"
offerDescLabel.BackgroundTransparency = 1
offerDescLabel.Position = UDim2.fromOffset(14, 10)
offerDescLabel.Size = UDim2.new(1, -50, 0, 42)
offerDescLabel.Font = Enum.Font.GothamBold
offerDescLabel.TextSize = 13
offerDescLabel.TextWrapped = true
offerDescLabel.TextXAlignment = Enum.TextXAlignment.Left
offerDescLabel.TextYAlignment = Enum.TextYAlignment.Center
offerDescLabel.TextColor3 = COLORS.TextMain
offerDescLabel.Text = ""
offerDescLabel.ZIndex = 22
offerDescLabel.Parent = offerCard

local offerBuyBtn = Instance.new("TextButton")
offerBuyBtn.Name = "BuyButton"
offerBuyBtn.AutoButtonColor = true
offerBuyBtn.Modal = true -- Permite hacer clic en la oferta aunque la cámara esté en primera persona
offerBuyBtn.BackgroundColor3 = COLORS.ReviveGreen
offerBuyBtn.Position = UDim2.new(0, 14, 0, 58)
offerBuyBtn.Size = UDim2.new(1, -28, 0, 36)
offerBuyBtn.Font = Enum.Font.GothamBlack
offerBuyBtn.TextSize = 14
offerBuyBtn.TextColor3 = Color3.fromRGB(14, 18, 24)
offerBuyBtn.Text = "COMPRAR · 10 R$"
offerBuyBtn.ZIndex = 23
offerBuyBtn.Parent = offerCard
addCorner(offerBuyBtn, UDim.new(0, 10))

local offerTimerTrack = Instance.new("Frame")
offerTimerTrack.Name = "TimerTrack"
offerTimerTrack.BackgroundColor3 = COLORS.BarBg
offerTimerTrack.BorderSizePixel = 0
offerTimerTrack.AnchorPoint = Vector2.new(0, 1)
offerTimerTrack.Position = UDim2.fromScale(0, 1)
offerTimerTrack.Size = UDim2.new(1, 0, 0, 5)
offerTimerTrack.ZIndex = 22
offerTimerTrack.Parent = offerCard

local offerTimerFill = Instance.new("Frame")
offerTimerFill.Name = "TimerFill"
offerTimerFill.BackgroundColor3 = COLORS.RobuxGold
offerTimerFill.BorderSizePixel = 0
offerTimerFill.Size = UDim2.fromScale(1, 1)
offerTimerFill.ZIndex = 23
offerTimerFill.Parent = offerTimerTrack

local currentOfferType: string? = nil
local offerExpireAt = 0
local offerDuration = GameConfig.OFFER_DISPLAY_TIME
local offerPending = false
local offerSession = 0

local function hideOfferCard()
	offerSession += 1
	currentOfferType = nil
	offerPending = false
	offerCard.Visible = false
end

local function openOfferCard(offerType: string, duration: number, shieldDuration: number?)
	offerSession += 1
	currentOfferType = offerType
	offerDuration = math.max(1, duration)
	offerExpireAt = os.clock() + offerDuration
	offerPending = false

	if offerType == "Revive" then
		local shieldSec = shieldDuration or GameConfig.REVIVE_SHIELD_DURATION
		offerDescLabel.Text = ("¡Te atraparon! Revive con %d s de escudo — 10 R$"):format(shieldSec)
		offerBuyBtn.Text = "✨ REVIVIR — 10 R$"
		offerBuyBtn.BackgroundColor3 = COLORS.ReviveGreen
		offerBuyBtn.TextColor3 = Color3.fromRGB(12, 20, 18)
		offerStroke.Color = COLORS.ReviveGreen
		offerTimerFill.BackgroundColor3 = COLORS.ReviveGreen
	else
		offerDescLabel.Text = "¡Evoluciona a Monstruo Alfa! +Veloz, +Grande y +25 Bananas/caza — 10 R$"
		offerBuyBtn.Text = "👑 EVOLUCIONAR A ALFA — 10 R$"
		offerBuyBtn.BackgroundColor3 = COLORS.ApexPurple
		offerBuyBtn.TextColor3 = Color3.new(1, 1, 1)
		offerStroke.Color = COLORS.ApexPurple
		offerTimerFill.BackgroundColor3 = COLORS.RobuxGold
	end

	offerTimerFill.Size = UDim2.fromScale(1, 1)
	offerCard.Visible = true
end

offerCloseBtn.Activated:Connect(hideOfferCard)

offerBuyBtn.Activated:Connect(function()
	if not currentOfferType or offerPending then
		return
	end
	offerPending = true
	offerBuyBtn.Text = "Procesando..."
	RequestPurchaseOffer:FireServer(currentOfferType)
end)

ShowOffer.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	local offerType = payload.OfferType
	if offerType ~= "Revive" and offerType ~= "ApexUpgrade" then
		return
	end
	local duration = if typeof(payload.Duration) == "number" then payload.Duration else GameConfig.OFFER_DISPLAY_TIME
	local shieldDuration = if typeof(payload.ShieldDuration) == "number" then payload.ShieldDuration else nil
	openOfferCard(offerType, duration, shieldDuration)
end)

OfferResult.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) ~= "table" then
		return
	end
	if payload.Success == true then
		hideOfferCard()
	else
		offerPending = false
		if currentOfferType == "Revive" then
			offerBuyBtn.Text = "✨ REVIVIR — 10 R$"
		elseif currentOfferType == "ApexUpgrade" then
			offerBuyBtn.Text = "👑 EVOLUCIONAR A ALFA — 10 R$"
		end
	end
end)

PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase ~= "Playing" then
		hideOfferCard()
		for target in activeIceShells do
			clearIceShell(target)
		end
	end
end)

--------------------------------------------------------------------------------
-- Actualización por frame: botón congelador, barra de oferta y posición de hielo
--------------------------------------------------------------------------------
RunService.RenderStepped:Connect(function()
	-- A) Botón de Arma Congeladora (solo Survivor en Playing)
	local showGun = isLocalAliveSurvivor()
	freezeButton.Visible = showGun
	if showGun then
		local ammoAttr = LocalPlayer:GetAttribute("FreezeAmmo")
		local ammo = if typeof(ammoAttr) == "number" then math.max(0, math.floor(ammoAttr)) else 0
		local extraCfg = GameConfig.GetEquipmentConfig("ExtraAmmo")
		local maxAmmo = if extraCfg and extraCfg.MaxTotalAmmo then extraCfg.MaxTotalAmmo else 4
		freezeAmmoLabel.Text = ("%d / %d"):format(ammo, maxAmmo)

		local serverReadyAttr = LocalPlayer:GetAttribute("FreezeGunReadyAt")
		local serverRem = if typeof(serverReadyAttr) == "number"
			then math.max(0, serverReadyAttr - workspace:GetServerTimeNow())
			else 0
		local localRem = math.max(0, localCooldownUntil - os.clock())
		local rem = math.max(serverRem, localRem)

		if ammo <= 0 then
			freezeAmmoLabel.TextColor3 = COLORS.TextMuted
			freezeStroke.Color = COLORS.Stroke
			freezeCooldownOverlay.Visible = false
			freezeCooldownText.Visible = false
		elseif rem > 0.05 then
			local ratio = math.clamp(rem / GameConfig.FREEZE_GUN_COOLDOWN, 0, 1)
			freezeCooldownOverlay.Visible = true
			freezeCooldownOverlay.Size = UDim2.fromScale(1, ratio)
			freezeCooldownText.Visible = true
			freezeCooldownText.Text = ("%.1fs"):format(rem)
			freezeAmmoLabel.TextColor3 = COLORS.TextMuted
			freezeStroke.Color = COLORS.Stroke
		else
			freezeCooldownOverlay.Visible = false
			freezeCooldownText.Visible = false
			freezeAmmoLabel.TextColor3 = COLORS.IceCyan
			freezeStroke.Color = COLORS.IceCyan
		end
	end

	-- B) Barra de tiempo de la tarjeta de oferta 10 R$
	if offerCard.Visible and currentOfferType then
		local rem = offerExpireAt - os.clock()
		if rem <= 0 then
			hideOfferCard()
		else
			offerTimerFill.Size = UDim2.fromScale(math.clamp(rem / offerDuration, 0, 1), 1)
		end
	end

	-- C) Mantener bloques de hielo alineados al objetivo congelado
	for target, data in activeIceShells do
		local char = target.Character
		local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
		if root and root:IsA("BasePart") and data.block.Parent then
			data.block.CFrame = root.CFrame
		else
			clearIceShell(target)
		end
	end
end)

updateBossBar(false)
