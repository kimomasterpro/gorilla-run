--!strict
--[[
	FinisherEffects.client.luau
	Renderiza en cliente los 5 efectos estilizados de Finisher (100% seguros para Roblox, sin sangre)
	y una sacudida sutil de cámara si estás a menos de 45 studs (Bloque 4).

	Finishers soportados:
	- Blocks: explosión de cubos de colores rebotando + chispazo.
	- Plasma: esfera/onda expansiva morada neón + partículas brillantes.
	- Lightning: rayo vertical azul-blanco neón desde el cielo + destello y chispas.
	- BlackHole: esfera negra con aro morado que atrae partículas y colapsa en flash.
	- BananaRain: explosión dorada con piezas amarillas giratorias lloviendo.

	Rojo: src/client/FinisherEffects.client.luau -> StarterPlayer.StarterPlayerScripts.Client.FinisherEffects
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local LocalPlayer = Players.LocalPlayer

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local PlayFinisherEffect = RemotesFolder:WaitForChild("PlayFinisherEffect") :: RemoteEvent

--------------------------------------------------------------------------------
-- Carpeta local de efectos
--------------------------------------------------------------------------------
local fxFolder = workspace:FindFirstChild("FinisherLocalFX") :: Folder?
if not fxFolder then
	local folder = Instance.new("Folder")
	folder.Name = "FinisherLocalFX"
	folder.Parent = workspace
	fxFolder = folder
end

--------------------------------------------------------------------------------
-- Sacudida sutil de cámara (usa Humanoid.CameraOffset para no chocar con GorillaMovement)
--------------------------------------------------------------------------------
local SHAKE_RADIUS = 45
local shakeIntensity = 0
local shakeEndTime = 0

local function triggerCameraShake(origin: Vector3, baseStrength: number, duration: number)
	local char = LocalPlayer.Character
	local root = if char then char:FindFirstChild("HumanoidRootPart") else nil
	if not root or not root:IsA("BasePart") then
		return
	end
	local dist = (root.Position - origin).Magnitude
	if dist > SHAKE_RADIUS then
		return
	end
	local falloff = math.clamp(1 - (dist / SHAKE_RADIUS), 0.15, 1)
	shakeIntensity = math.max(shakeIntensity, baseStrength * falloff)
	shakeEndTime = math.max(shakeEndTime, os.clock() + duration)
end

RunService.RenderStepped:Connect(function()
	local char = LocalPlayer.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	if not hum then
		return
	end

	local now = os.clock()
	if now < shakeEndTime and shakeIntensity > 0.01 then
		local remainingAlpha = math.clamp((shakeEndTime - now) / 0.35, 0, 1)
		local amp = shakeIntensity * remainingAlpha
		hum.CameraOffset = Vector3.new(
			(math.random() - 0.5) * 2 * amp,
			(math.random() - 0.5) * 2 * amp,
			0
		)
	else
		if shakeIntensity > 0 then
			shakeIntensity = 0
			hum.CameraOffset = Vector3.zero
		end
	end
end)

--------------------------------------------------------------------------------
-- Utilidades de creación de piezas FX
--------------------------------------------------------------------------------
local function makeAnchoredFxPart(name: string, size: Vector3, color: Color3, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	return part
end

local function emitSparks(parent: Instance, colorA: Color3, colorB: Color3, count: number, speedMin: number, speedMax: number)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	emitter.Color = ColorSequence.new(colorA, colorB)
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.35, 0.75)
	emitter.Speed = NumberRange.new(speedMin, speedMax)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Drag = 3
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.55),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = parent
	emitter:Emit(count)
end

--------------------------------------------------------------------------------
-- 1) BLOCKS — "Desarme de Bloques"
--------------------------------------------------------------------------------
local BLOCK_PALETTE = {
	Color3.fromRGB(90, 220, 255),
	Color3.fromRGB(255, 110, 110),
	Color3.fromRGB(255, 215, 75),
	Color3.fromRGB(125, 240, 120),
	Color3.fromRGB(200, 125, 255),
}

local function playBlocksFinisher(pos: Vector3)
	local folder = fxFolder
	if not folder then
		return
	end

	-- Destello central + chispas
	local flash = makeAnchoredFxPart("BlocksFlash", Vector3.one * 1.4, Color3.fromRGB(165, 235, 255), Enum.Material.Neon)
	flash.Shape = Enum.PartType.Ball
	flash.Position = pos
	flash.Transparency = 0.15
	flash.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = Color3.fromRGB(150, 230, 255)
	light.Brightness = 4
	light.Range = 18
	light.Parent = flash

	emitSparks(flash, Color3.fromRGB(120, 230, 255), Color3.new(1, 1, 1), 24, 12, 26)
	TweenService:Create(flash, TweenInfo.new(0.38, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 5.8,
		Transparency = 1,
	}):Play()
	TweenService:Create(light, TweenInfo.new(0.38, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Brightness = 0,
	}):Play()
	Debris:AddItem(flash, 1.2)

	-- Cubos de colores rebotando físicamente
	for i = 1, 16 do
		local cube = Instance.new("Part")
		cube.Name = "FinisherBlock"
		cube.Size = Vector3.one * (0.55 + math.random() * 0.5)
		cube.Color = BLOCK_PALETTE[((i - 1) % #BLOCK_PALETTE) + 1]
		cube.Material = if i % 3 == 0 then Enum.Material.Neon else Enum.Material.SmoothPlastic
		cube.Anchored = false
		cube.CanCollide = true
		cube.CanQuery = false
		cube.CanTouch = false
		cube.CastShadow = false
		cube.CustomPhysicalProperties = PhysicalProperties.new(0.7, 0.25, 0.72)
		cube.CFrame = CFrame.new(pos + Vector3.new((math.random() - 0.5) * 1.4, (math.random() - 0.5) * 1.4, (math.random() - 0.5) * 1.4))
			* CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		cube.Parent = folder

		local angle = (i / 16) * math.pi * 2 + (math.random() - 0.5) * 0.4
		local speed = 14 + math.random() * 14
		cube.AssemblyLinearVelocity = Vector3.new(math.cos(angle) * speed, 16 + math.random() * 16, math.sin(angle) * speed)
		cube.AssemblyAngularVelocity = Vector3.new(math.random(-12, 12), math.random(-12, 12), math.random(-12, 12))

		task.delay(1.1, function()
			if cube.Parent then
				TweenService:Create(cube, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					Transparency = 1,
					Size = Vector3.one * 0.05,
				}):Play()
			end
		end)
		Debris:AddItem(cube, 1.6)
	end
end

--------------------------------------------------------------------------------
-- 2) PLASMA — "Explosión de Plasma"
--------------------------------------------------------------------------------
local function playPlasmaFinisher(pos: Vector3)
	local folder = fxFolder
	if not folder then
		return
	end

	local purple = Color3.fromRGB(195, 70, 255)
	local magenta = Color3.fromRGB(255, 115, 240)

	local core = makeAnchoredFxPart("PlasmaCore", Vector3.one * 1.5, purple, Enum.Material.Neon)
	core.Shape = Enum.PartType.Ball
	core.Transparency = 0.08
	core.Position = pos
	core.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = purple
	light.Brightness = 6
	light.Range = 28
	light.Parent = core

	emitSparks(core, magenta, purple, 38, 16, 32)

	-- Onda expansiva horizontal
	local ring = makeAnchoredFxPart("PlasmaWave", Vector3.new(0.35, 1.6, 1.6), magenta, Enum.Material.Neon)
	ring.Shape = Enum.PartType.Cylinder
	ring.Transparency = 0.15
	ring.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = folder

	TweenService:Create(core, TweenInfo.new(0.65, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 13,
		Transparency = 1,
	}):Play()
	TweenService:Create(light, TweenInfo.new(0.65, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Brightness = 0,
	}):Play()
	TweenService:Create(ring, TweenInfo.new(0.7, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.15, 22, 22),
		Transparency = 1,
	}):Play()

	Debris:AddItem(core, 1.4)
	Debris:AddItem(ring, 0.85)
end

--------------------------------------------------------------------------------
-- 3) LIGHTNING — "Rayo Eléctrico"
--------------------------------------------------------------------------------
local function playLightningFinisher(pos: Vector3)
	local folder = fxFolder
	if not folder then
		return
	end

	local skyTop = pos + Vector3.new(0, 90, 0)
	local boltColor = Color3.fromRGB(140, 225, 255)
	local whiteHot = Color3.fromRGB(235, 250, 255)

	-- Rayo segmentado cayendo desde el cielo
	local segments = 7
	local prev = skyTop
	for i = 1, segments do
		local t = i / segments
		local nextPt = skyTop:Lerp(pos, t)
		if i < segments then
			nextPt += Vector3.new((math.random() - 0.5) * 4.5, 0, (math.random() - 0.5) * 4.5)
		end

		local diff = nextPt - prev
		local len = diff.Magnitude
		local seg = makeAnchoredFxPart("LightningSeg", Vector3.new(1.15, 1.15, len), boltColor, Enum.Material.Neon)
		seg.Transparency = 0.05
		seg.CFrame = CFrame.lookAt((prev + nextPt) * 0.5, nextPt)
		seg.Parent = folder

		local inner = makeAnchoredFxPart("LightningCore", Vector3.new(0.45, 0.45, len), whiteHot, Enum.Material.Neon)
		inner.CFrame = seg.CFrame
		inner.Parent = folder

		TweenService:Create(seg, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(0.08, 0.08, len),
			Transparency = 1,
		}):Play()
		TweenService:Create(inner, TweenInfo.new(0.32, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.new(0.04, 0.04, len),
			Transparency = 1,
		}):Play()
		Debris:AddItem(seg, 0.55)
		Debris:AddItem(inner, 0.45)

		prev = nextPt
	end

	-- Destello e impacto eléctrico en el suelo
	local impact = makeAnchoredFxPart("LightningImpact", Vector3.one * 2.2, whiteHot, Enum.Material.Neon)
	impact.Shape = Enum.PartType.Ball
	impact.Position = pos
	impact.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = boltColor
	light.Brightness = 8
	light.Range = 36
	light.Parent = impact

	emitSparks(impact, whiteHot, boltColor, 34, 16, 36)

	local ring = makeAnchoredFxPart("LightningRing", Vector3.new(0.25, 2, 2), boltColor, Enum.Material.Neon)
	ring.Shape = Enum.PartType.Cylinder
	ring.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = folder

	TweenService:Create(impact, TweenInfo.new(0.48, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 9.5,
		Transparency = 1,
	}):Play()
	TweenService:Create(light, TweenInfo.new(0.48, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Brightness = 0,
	}):Play()
	TweenService:Create(ring, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.1, 18, 18),
		Transparency = 1,
	}):Play()

	Debris:AddItem(impact, 1.3)
	Debris:AddItem(ring, 0.65)
end

--------------------------------------------------------------------------------
-- 4) BLACK HOLE — "Agujero Negro"
--------------------------------------------------------------------------------
local function playBlackHoleFinisher(pos: Vector3)
	local folder = fxFolder
	if not folder then
		return
	end

	local voidPos = pos + Vector3.new(0, 1.2, 0)
	local violet = Color3.fromRGB(160, 65, 255)

	local core = makeAnchoredFxPart("BlackHoleCore", Vector3.one * 0.6, Color3.fromRGB(6, 5, 10), Enum.Material.SmoothPlastic)
	core.Shape = Enum.PartType.Ball
	core.Position = voidPos
	core.Parent = folder

	local halo = makeAnchoredFxPart("BlackHoleHalo", Vector3.new(0.28, 1.4, 1.4), violet, Enum.Material.Neon)
	halo.Shape = Enum.PartType.Cylinder
	halo.Transparency = 0.15
	halo.CFrame = CFrame.new(voidPos) * CFrame.Angles(math.rad(22), math.rad(15), math.rad(90))
	halo.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = violet
	light.Brightness = 4
	light.Range = 22
	light.Parent = core

	TweenService:Create(core, TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Size = Vector3.one * 4.8,
	}):Play()
	TweenService:Create(halo, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.22, 9.5, 9.5),
	}):Play()

	-- Partículas atraídas hacia el centro
	for i = 1, 14 do
		local angle = (i / 14) * math.pi * 2 + math.random() * 0.4
		local radius = 9 + math.random() * 5
		local startPt = voidPos + Vector3.new(math.cos(angle) * radius, (math.random() - 0.5) * 6, math.sin(angle) * radius)
		local mote = makeAnchoredFxPart("VoidMote", Vector3.one * 0.45, if i % 2 == 0 then violet else Color3.new(1, 1, 1), Enum.Material.Neon)
		mote.Shape = Enum.PartType.Ball
		mote.Position = startPt
		mote.Parent = folder

		TweenService:Create(mote, TweenInfo.new(0.58 + math.random() * 0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Position = voidPos,
			Size = Vector3.one * 0.05,
			Transparency = 0.5,
		}):Play()
		Debris:AddItem(mote, 0.8)
	end

	-- Colapso y destello final
	task.delay(0.7, function()
		if not core.Parent then
			return
		end
		TweenService:Create(core, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Size = Vector3.one * 0.1,
			Transparency = 1,
		}):Play()
		TweenService:Create(halo, TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			Size = Vector3.new(0.1, 0.2, 0.2),
			Transparency = 1,
		}):Play()

		local flash = makeAnchoredFxPart("VoidCollapseFlash", Vector3.one * 1.2, Color3.fromRGB(215, 160, 255), Enum.Material.Neon)
		flash.Shape = Enum.PartType.Ball
		flash.Position = voidPos
		flash.Parent = folder
		emitSparks(flash, Color3.new(1, 1, 1), violet, 26, 14, 28)

		TweenService:Create(flash, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Size = Vector3.one * 10,
			Transparency = 1,
		}):Play()
		TweenService:Create(light, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Brightness = 0,
		}):Play()
		Debris:AddItem(flash, 1.1)
	end)

	Debris:AddItem(core, 1.3)
	Debris:AddItem(halo, 1.1)
end

--------------------------------------------------------------------------------
-- 5) BANANA RAIN — "Lluvia de Bananas"
--------------------------------------------------------------------------------
local function playBananaRainFinisher(pos: Vector3)
	local folder = fxFolder
	if not folder then
		return
	end

	local gold = Color3.fromRGB(255, 215, 55)
	local brightYellow = Color3.fromRGB(255, 240, 120)

	local flash = makeAnchoredFxPart("BananaBurst", Vector3.one * 1.6, gold, Enum.Material.Neon)
	flash.Shape = Enum.PartType.Ball
	flash.Position = pos
	flash.Transparency = 0.12
	flash.Parent = folder

	local light = Instance.new("PointLight")
	light.Color = gold
	light.Brightness = 5
	light.Range = 24
	light.Parent = flash

	emitSparks(flash, brightYellow, gold, 32, 14, 28)
	TweenService:Create(flash, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 8,
		Transparency = 1,
	}):Play()
	TweenService:Create(light, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Brightness = 0,
	}):Play()
	Debris:AddItem(flash, 1.3)

	-- Piezas amarillas estilizadas en forma de banana girando y lloviendo
	for i = 1, 18 do
		local banana = Instance.new("Part")
		banana.Name = "FinisherBanana"
		banana.Size = Vector3.new(0.45, 0.45, 1.45)
		banana.Color = if i % 2 == 0 then gold else Color3.fromRGB(255, 228, 70)
		banana.Material = Enum.Material.SmoothPlastic
		banana.Anchored = false
		banana.CanCollide = true
		banana.CanQuery = false
		banana.CanTouch = false
		banana.CastShadow = false
		banana.CustomPhysicalProperties = PhysicalProperties.new(0.6, 0.3, 0.65)
		banana.CFrame = CFrame.new(pos + Vector3.new((math.random() - 0.5) * 2.5, 1 + math.random() * 2, (math.random() - 0.5) * 2.5))
			* CFrame.Angles(math.random() * 6, math.random() * 6, math.random() * 6)
		banana.Parent = folder

		-- Puntas oscuras decorativas de la banana (soldadas al cuerpo)
		local tip = Instance.new("Part")
		tip.Name = "Tip"
		tip.Size = Vector3.new(0.28, 0.28, 0.28)
		tip.Color = Color3.fromRGB(92, 62, 28)
		tip.Material = Enum.Material.SmoothPlastic
		tip.CanCollide = false
		tip.CanQuery = false
		tip.CanTouch = false
		tip.Massless = true
		tip.CFrame = banana.CFrame * CFrame.new(0, 0.08, 0.78)
		tip.Parent = banana

		local weld = Instance.new("WeldConstraint")
		weld.Part0 = banana
		weld.Part1 = tip
		weld.Parent = tip

		local angle = (i / 18) * math.pi * 2 + (math.random() - 0.5) * 0.4
		local speed = 10 + math.random() * 14
		banana.AssemblyLinearVelocity = Vector3.new(math.cos(angle) * speed, 24 + math.random() * 18, math.sin(angle) * speed)
		banana.AssemblyAngularVelocity = Vector3.new(math.random(-15, 15), math.random(-15, 15), math.random(-15, 15))

		task.delay(1.6, function()
			if banana.Parent then
				TweenService:Create(banana, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
					Transparency = 1,
				}):Play()
				if tip.Parent then
					TweenService:Create(tip, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
						Transparency = 1,
					}):Play()
				end
			end
		end)
		Debris:AddItem(banana, 2.2)
	end
end

--------------------------------------------------------------------------------
-- Receptor de PlayFinisherEffect
--------------------------------------------------------------------------------
PlayFinisherEffect.OnClientEvent:Connect(function(finisherId: any, victimPosition: any, _attackerCharacter: any)
	if typeof(victimPosition) ~= "Vector3" then
		return
	end
	local id = if typeof(finisherId) == "string" then finisherId else "Blocks"

	if id == "Plasma" then
		playPlasmaFinisher(victimPosition)
		triggerCameraShake(victimPosition, 0.55, 0.35)
	elseif id == "Lightning" then
		playLightningFinisher(victimPosition)
		triggerCameraShake(victimPosition, 0.7, 0.38)
	elseif id == "BlackHole" then
		playBlackHoleFinisher(victimPosition)
		triggerCameraShake(victimPosition, 0.65, 0.45)
	elseif id == "BananaRain" then
		playBananaRainFinisher(victimPosition)
		triggerCameraShake(victimPosition, 0.45, 0.32)
	else
		playBlocksFinisher(victimPosition)
		triggerCameraShake(victimPosition, 0.4, 0.28)
	end
end)
