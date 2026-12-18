--!strict
--[[
	GorillaMovement.client.luau
	Sistema de movimiento estilo Gorilla Tag (cliente).

	Rojo: src/client -> StarterPlayer.StarterPlayerScripts.Client
	(ver default.project.json), por lo que este LocalScript corre una sola vez
	por sesión y NO se reinicia al reaparecer: todo lo ligado al personaje se
	crea en CharacterAdded y se limpia en CharacterRemoving.
]]

--------------------------------------------------------------------------------
-- CONFIG: todo lo ajustable vive aquí
--------------------------------------------------------------------------------
local CONFIG = {
	-- Fuerza (studs/s) del impulso principal, a lo largo de la dirección calculada.
	PUSH_FORCE = 34,

	-- Peso de la normal de la superficie golpeada dentro de la dirección del impulso.
	-- Más alto = te "despega" más perpendicularmente de la superficie.
	SURFACE_NORMAL_WEIGHT = 1.2,

	-- Peso de la dirección OPUESTA a la que mira la cámara (1 = como pide el diseño,
	-- 0 = ignorar la cámara, negativo = empujar hacia donde miras).
	LOOK_OPPOSITE_WEIGHT = 1,

	-- Empuje vertical extra (studs/s) sumado al impulso. Facilita wall-jump y escalar.
	UPWARD_BOOST = 30,

	-- Alcance máximo (studs) del Spherecast desde la cámara.
	MAX_REACH = 8,

	-- Radio de la esfera del Spherecast. Más grande = más tolerante al apuntar.
	SPHERE_RADIUS = 1.2,

	-- Cooldown (segundos) INDEPENDIENTE por mano. Corto para poder alternar Izq/Der.
	HAND_COOLDOWN = 0.18,

	-- Velocidad máxima total (studs/s) tras un impulso. Evita salir volando del mapa.
	MAX_SPEED = 80,

	-- WalkSpeed base. Muy bajo para que el movimiento dependa de las manos.
	BASE_WALK_SPEED = 4,

	-- Kick de FOV (grados extra) al golpear una superficie válida.
	FOV_KICK = 9,

	-- true = imprime información y dibuja marcadores de depuración del Spherecast.
	DEBUG_MODE = false,

	----------------------------------------------------------------------------
	-- Ajustes secundarios
	----------------------------------------------------------------------------
	-- Fracción de la inercia actual que se conserva (horizontal y vertical hacia arriba).
	INERTIA_KEEP = 0.5,

	-- Gravedad y salto base (más pesado y casi sin salto propio).
	GRAVITY = 110,
	JUMP_POWER = 0,

	-- Spherecast corto hacia abajo si miras al suelo y no golpeas nada al frente.
	DOWN_LOOK_THRESHOLD = -0.35, -- componente Y de LookVector por debajo de la cual cuenta como "mirar abajo"
	GROUND_REACH = 5,            -- distancia desde el HumanoidRootPart

	-- FOV
	BASE_FOV = 70,
	FOV_RECOVERY_SPEED = 12, -- mayor = vuelve más rápido

	-- Manos visuales (offset relativo a la cámara: X lateral, Y vertical, Z hacia delante negativo)
	HAND_SIZE = 0.55,
	HAND_REST_OFFSET = Vector3.new(1.1, -0.9, -2.0),
	HAND_ANIM_TIME = 0.2,
	HAND_WHIFF_REACH = 0.5, -- fracción de MAX_REACH que recorre la mano si no golpea nada
	LEFT_HAND_COLOR = Color3.fromRGB(90, 170, 255),
	RIGHT_HAND_COLOR = Color3.fromRGB(255, 150, 70),

	-- Controles
	RELEASE_MOUSE_KEY = Enum.KeyCode.Tab, -- alterna bloqueo de primera persona / ratón libre
}

--------------------------------------------------------------------------------
-- Servicios y referencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local LocalPlayer = Players.LocalPlayer
local RENDER_STEP_NAME = "GorillaMovementRender"
local TOGGLE_ACTION_NAME = "GorillaToggleMouseLock"

--------------------------------------------------------------------------------
-- Tipos y estado
--------------------------------------------------------------------------------
type Hand = {
	label: string,
	side: number, -- -1 izquierda, 1 derecha
	color: Color3,
	readyAt: number,
	animStart: number,
	animTarget: Vector3?,
	part: Part?,
	button: TextButton?,
}

local hands: { [string]: Hand } = {
	Left = {
		label = "Mano Izq",
		side = -1,
		color = CONFIG.LEFT_HAND_COLOR,
		readyAt = 0,
		animStart = -math.huge,
		animTarget = nil,
		part = nil,
		button = nil,
	},
	Right = {
		label = "Mano Der",
		side = 1,
		color = CONFIG.RIGHT_HAND_COLOR,
		readyAt = 0,
		animStart = -math.huge,
		animTarget = nil,
		part = nil,
		button = nil,
	},
}

local characterConnections: { RBXScriptConnection } = {}
local currentCharacter: Model? = nil
local currentHumanoid: Humanoid? = nil
local currentRoot: BasePart? = nil
local castParams = RaycastParams.new()
castParams.FilterType = Enum.RaycastFilterType.Exclude
castParams.IgnoreWater = true

local setupToken = 0 -- invalida setups antiguos si el personaje cambia mientras esperamos
local mouseLocked = true
local fovOffset = 0

-- Carpeta local (no se replica) para manos y efectos
local fxFolder = Instance.new("Folder")
fxFolder.Name = "GorillaLocalFX"
fxFolder.Parent = workspace

--------------------------------------------------------------------------------
-- Utilidades
--------------------------------------------------------------------------------
local function debugPrint(...: any)
	if CONFIG.DEBUG_MODE then
		print("[GorillaMovement]", ...)
	end
end

local function makeFxPart(size: Vector3, color: Color3, material: Enum.Material): Part
	local part = Instance.new("Part")
	part.Shape = Enum.PartType.Ball
	part.Size = size
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Massless = true
	return part
end

local function getCamera(): Camera?
	return workspace.CurrentCamera
end

--------------------------------------------------------------------------------
-- Feedback visual: destello/partículas en el punto de impacto
--------------------------------------------------------------------------------
local function spawnHitMarker(position: Vector3, normal: Vector3, color: Color3)
	local marker = makeFxPart(Vector3.one * 0.5, color, Enum.Material.Neon)
	marker.Transparency = 0.15
	marker.Position = position + normal * 0.05

	local attachment = Instance.new("Attachment")
	attachment.CFrame = CFrame.lookAt(Vector3.zero, normal)
	attachment.Parent = marker

	local emitter = Instance.new("ParticleEmitter")
	emitter.Enabled = false
	emitter.Rate = 0
	emitter.Lifetime = NumberRange.new(0.2, 0.4)
	emitter.Speed = NumberRange.new(8, 16)
	emitter.SpreadAngle = Vector2.new(60, 60)
	emitter.EmissionDirection = Enum.NormalId.Front
	emitter.LightEmission = 1
	emitter.Color = ColorSequence.new(color)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Parent = attachment

	marker.Parent = fxFolder
	emitter:Emit(10)

	TweenService:Create(marker, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.one * 2.2,
		Transparency = 1,
	}):Play()
	Debris:AddItem(marker, 1)
end

local function debugDrawCast(endPosition: Vector3, hit: boolean)
	if not CONFIG.DEBUG_MODE then
		return
	end
	local dot = makeFxPart(
		Vector3.one * (CONFIG.SPHERE_RADIUS * 2),
		hit and Color3.fromRGB(60, 255, 90) or Color3.fromRGB(255, 60, 60),
		Enum.Material.ForceField
	)
	dot.Transparency = 0.5
	dot.Position = endPosition
	dot.Parent = fxFolder
	Debris:AddItem(dot, 0.4)
end

--------------------------------------------------------------------------------
-- Manos visuales (procedurales, solo cliente)
--------------------------------------------------------------------------------
local function createHandPart(hand: Hand)
	if hand.part then
		hand.part:Destroy()
	end
	local part = makeFxPart(Vector3.one * CONFIG.HAND_SIZE, hand.color, Enum.Material.SmoothPlastic)
	part.Name = hand.label
	part.Parent = fxFolder
	hand.part = part
	hand.animStart = -math.huge
	hand.animTarget = nil
	hand.readyAt = 0
end

local function destroyHandParts()
	for _, hand in hands do
		if hand.part then
			hand.part:Destroy()
			hand.part = nil
		end
		hand.animTarget = nil
	end
end

local function startHandAnimation(hand: Hand, target: Vector3)
	hand.animStart = os.clock()
	hand.animTarget = target
end

-- 0 -> 1 rápido (empujón) y vuelve a 0 más lento
local function pushCurve(alpha: number): number
	local peak = 0.35
	if alpha < peak then
		local a = alpha / peak
		return 1 - (1 - a) * (1 - a) -- ease out
	end
	local b = (alpha - peak) / (1 - peak)
	return 1 - b * b * (3 - 2 * b) -- smoothstep de vuelta
end

--------------------------------------------------------------------------------
-- Detección de superficie
--------------------------------------------------------------------------------
local function findSurface(camera: Camera, root: BasePart): (RaycastResult?, Vector3)
	local origin = camera.CFrame.Position
	local look = camera.CFrame.LookVector

	local result = workspace:Spherecast(origin, CONFIG.SPHERE_RADIUS, look * CONFIG.MAX_REACH, castParams)
	if result then
		debugDrawCast(result.Position, true)
		return result, look
	end

	-- Sin golpe al frente pero mirando hacia abajo: Spherecast corto hacia el suelo
	if look.Y < CONFIG.DOWN_LOOK_THRESHOLD then
		local down = workspace:Spherecast(
			root.Position,
			CONFIG.SPHERE_RADIUS,
			Vector3.new(0, -CONFIG.GROUND_REACH, 0),
			castParams
		)
		if down then
			debugDrawCast(down.Position, true)
			return down, look
		end
	end

	debugDrawCast(origin + look * CONFIG.MAX_REACH, false)
	return nil, look
end

--------------------------------------------------------------------------------
-- Impulso
--------------------------------------------------------------------------------
local function applyImpulse(humanoid: Humanoid, root: BasePart, result: RaycastResult, look: Vector3)
	-- Normal de la superficie + dirección opuesta a la cámara
	local direction = result.Normal * CONFIG.SURFACE_NORMAL_WEIGHT - look * CONFIG.LOOK_OPPOSITE_WEIGHT
	if direction.Magnitude < 1e-3 then
		direction = result.Normal
	end

	-- Empuje principal + empuje vertical extra
	local impulse = direction.Unit * CONFIG.PUSH_FORCE + Vector3.yAxis * CONFIG.UPWARD_BOOST

	-- Inercia parcial: horizontal completa * factor, vertical solo si ya subías
	local current = root.AssemblyLinearVelocity
	local keptHorizontal = Vector3.new(current.X, 0, current.Z) * CONFIG.INERTIA_KEEP
	local keptVertical = Vector3.yAxis * (math.max(current.Y, 0) * CONFIG.INERTIA_KEEP)

	local newVelocity = impulse + keptHorizontal + keptVertical
	if newVelocity.Magnitude > CONFIG.MAX_SPEED then
		newVelocity = newVelocity.Unit * CONFIG.MAX_SPEED
	end

	-- Truco clave: salir del estado de suelo ANTES de fijar la velocidad para que
	-- la fricción/control del Humanoid no absorba el impulso.
	if humanoid.FloorMaterial ~= Enum.Material.Air then
		humanoid:ChangeState(Enum.HumanoidStateType.Freefall)
	end
	root.AssemblyLinearVelocity = newVelocity

	debugPrint(("impulso %s | velocidad %.1f"):format(tostring(newVelocity), newVelocity.Magnitude))
end

local function useHand(hand: Hand)
	local humanoid, root = currentHumanoid, currentRoot
	local camera = getCamera()
	if not humanoid or not root or not camera or humanoid.Health <= 0 then
		return
	end

	local now = os.clock()
	if now < hand.readyAt then
		return
	end
	hand.readyAt = now + CONFIG.HAND_COOLDOWN

	local result, look = findSurface(camera, root)

	if not result then
		-- Falló: la mano igual hace el gesto, a media distancia
		startHandAnimation(hand, camera.CFrame.Position + look * (CONFIG.MAX_REACH * CONFIG.HAND_WHIFF_REACH))
		debugPrint(hand.label, "sin superficie")
		return
	end

	startHandAnimation(hand, result.Position + result.Normal * (CONFIG.HAND_SIZE * 0.5))
	applyImpulse(humanoid, root, result, look)
	spawnHitMarker(result.Position, result.Normal, hand.color)
	fovOffset = math.max(fovOffset, CONFIG.FOV_KICK)
end

--------------------------------------------------------------------------------
-- Render: manos, FOV y estado de botones
--------------------------------------------------------------------------------
local function onRenderStep(dt: number)
	local camera = getCamera()
	if not camera then
		return
	end

	-- FOV kick con recuperación exponencial
	fovOffset += (0 - fovOffset) * (1 - math.exp(-dt * CONFIG.FOV_RECOVERY_SPEED))
	if math.abs(fovOffset) < 0.01 then
		fovOffset = 0
	end
	camera.FieldOfView = CONFIG.BASE_FOV + fovOffset

	local now = os.clock()
	local camCFrame = camera.CFrame
	local rotation = camCFrame.Rotation

	for _, hand in hands do
		local part = hand.part
		if part then
			local restPosition = (camCFrame * CFrame.new(
				CONFIG.HAND_REST_OFFSET.X * hand.side,
				CONFIG.HAND_REST_OFFSET.Y,
				CONFIG.HAND_REST_OFFSET.Z
			)).Position

			local position = restPosition
			local target = hand.animTarget
			if target then
				local alpha = (now - hand.animStart) / CONFIG.HAND_ANIM_TIME
				if alpha >= 1 then
					hand.animTarget = nil
				else
					position = restPosition:Lerp(target, pushCurve(alpha))
				end
			end

			part.CFrame = CFrame.new(position) * rotation
			part.Transparency = mouseLocked and 0 or 1
		end

		local button = hand.button
		if button then
			button.BackgroundTransparency = (now >= hand.readyAt) and 0.45 or 0.75
		end
	end
end

--------------------------------------------------------------------------------
-- Ciclo de vida del personaje
--------------------------------------------------------------------------------
local function cleanupCharacter()
	for _, connection in characterConnections do
		connection:Disconnect()
	end
	table.clear(characterConnections)

	pcall(function()
		RunService:UnbindFromRenderStep(RENDER_STEP_NAME)
	end)

	destroyHandParts()
	currentCharacter = nil
	currentHumanoid = nil
	currentRoot = nil
	fovOffset = 0
end

local function setupCharacter(character: Model)
	cleanupCharacter()
	setupToken += 1
	local token = setupToken

	local humanoid = character:WaitForChild("Humanoid", 10)
	local root = character:WaitForChild("HumanoidRootPart", 10)
	if token ~= setupToken or not humanoid or not root then
		return -- personaje obsoleto o incompleto
	end
	if not humanoid:IsA("Humanoid") or not root:IsA("BasePart") then
		return
	end

	currentCharacter = character
	currentHumanoid = humanoid
	currentRoot = root

	castParams.FilterDescendantsInstances = { character, fxFolder }

	-- Física base: lento al caminar, casi sin salto, más gravedad
	workspace.Gravity = CONFIG.GRAVITY
	humanoid.WalkSpeed = CONFIG.BASE_WALK_SPEED
	humanoid.UseJumpPower = true
	humanoid.JumpPower = CONFIG.JUMP_POWER

	createHandPart(hands.Left)
	createHandPart(hands.Right)

	table.insert(characterConnections, humanoid.Died:Connect(function()
		destroyHandParts()
	end))
	table.insert(characterConnections, character.AncestryChanged:Connect(function(_, parent)
		if parent == nil and currentCharacter == character then
			cleanupCharacter()
		end
	end))

	-- Después del script de cámara para que las manos usen el CFrame final
	RunService:BindToRenderStep(RENDER_STEP_NAME, Enum.RenderPriority.Camera.Value + 1, onRenderStep)

	debugPrint("personaje listo", character.Name)
end

--------------------------------------------------------------------------------
-- Cámara / bloqueo de ratón
--------------------------------------------------------------------------------
local function setMouseLocked(locked: boolean)
	mouseLocked = locked
	if locked then
		LocalPlayer.CameraMinZoomDistance = 0.5
		LocalPlayer.CameraMaxZoomDistance = 128
		LocalPlayer.CameraMode = Enum.CameraMode.LockFirstPerson
	else
		-- Tercera persona con zoom alejado => el ratón queda libre (menús, chat, etc.)
		LocalPlayer.CameraMode = Enum.CameraMode.Classic
		LocalPlayer.CameraMinZoomDistance = 8
		LocalPlayer.CameraMaxZoomDistance = 20
	end
end

local function onToggleMouseLock(_actionName: string, state: Enum.UserInputState, _input: InputObject): Enum.ContextActionResult
	if state == Enum.UserInputState.Begin then
		setMouseLocked(not mouseLocked)
	end
	return Enum.ContextActionResult.Sink -- evita que Tab abra la lista de jugadores
end

--------------------------------------------------------------------------------
-- Controles: PC (ratón) y móvil (botones)
--------------------------------------------------------------------------------
local function createMobileGui()
	local playerGui = LocalPlayer:WaitForChild("PlayerGui")

	local gui = Instance.new("ScreenGui")
	gui.Name = "GorillaHandsGui"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 10
	gui.Parent = playerGui

	local function makeButton(hand: Hand, anchorX: number, positionX: UDim)
		local button = Instance.new("TextButton")
		button.Name = hand.label
		button.Text = hand.label
		button.TextScaled = true
		button.Font = Enum.Font.GothamBold
		button.TextColor3 = Color3.new(1, 1, 1)
		button.AutoButtonColor = false
		button.BackgroundColor3 = hand.color
		button.BackgroundTransparency = 0.45
		button.AnchorPoint = Vector2.new(anchorX, 1)
		-- Elevados para no tapar el joystick ni el botón de salto por defecto
		button.Position = UDim2.new(positionX.Scale, positionX.Offset, 1, -190)
		button.Size = UDim2.fromOffset(130, 130)
		button.Parent = gui

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = button

		local padding = Instance.new("UIPadding")
		padding.PaddingLeft = UDim.new(0, 18)
		padding.PaddingRight = UDim.new(0, 18)
		padding.PaddingTop = UDim.new(0, 38)
		padding.PaddingBottom = UDim.new(0, 38)
		padding.Parent = button

		button.InputBegan:Connect(function(input: InputObject)
			if input.UserInputType == Enum.UserInputType.Touch
				or input.UserInputType == Enum.UserInputType.MouseButton1
			then
				useHand(hand)
			end
		end)

		hand.button = button
	end

	makeButton(hands.Left, 0, UDim.new(0, 24))
	makeButton(hands.Right, 1, UDim.new(1, -24))
end

local function setupInput()
	ContextActionService:BindActionAtPriority(
		TOGGLE_ACTION_NAME,
		onToggleMouseLock,
		false,
		Enum.ContextActionPriority.High.Value,
		CONFIG.RELEASE_MOUSE_KEY
	)

	UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
		if gameProcessed or not mouseLocked then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			useHand(hands.Left)
		elseif input.UserInputType == Enum.UserInputType.MouseButton2 then
			useHand(hands.Right)
		end
	end)

	if UserInputService.TouchEnabled then
		createMobileGui()
	end
end

--------------------------------------------------------------------------------
-- Inicio
--------------------------------------------------------------------------------
do
	local camera = getCamera()
	while not camera do
		task.wait()
		camera = getCamera()
	end

	setMouseLocked(true)
	setupInput()

	LocalPlayer.CharacterAdded:Connect(setupCharacter)
	LocalPlayer.CharacterRemoving:Connect(cleanupCharacter)

	local existing = LocalPlayer.Character
	if existing then
		task.spawn(setupCharacter, existing)
	end
end
