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
	----------------------------------------------------------------------------
	-- SUELO (result.Normal.Y > GROUND_NORMAL_Y): jalón de agarre hacia adelante
	----------------------------------------------------------------------------
	-- Umbral de Normal.Y para considerar una superficie como "suelo".
	GROUND_NORMAL_Y = 0.6,

	-- Duración (segundos) del jalón sostenido tras agarrar el suelo.
	PULL_DURATION = 0.18,

	-- Velocidad horizontal (studs/s) al inicio del jalón, sin ritmo.
	PULL_SPEED = 42,

	-- Velocidad horizontal máxima (studs/s) del jalón con el ritmo al máximo
	-- (alternando Izq -> Der dentro de COMBO_WINDOW).
	PULL_COMBO_MAX_SPEED = 58,

	-- Fracción de la velocidad pico que queda al final del jalón (curva ease-out).
	-- Más alto = jalón más largo y constante. Con 0.7: ~6 studs sin combo y ~8.5 con combo máximo.
	PULL_END_FRACTION = 0.7,

	-- Velocidad (1/s) con la que la mano suelta el suelo y vuelve a su posición de reposo.
	-- Más alto = regresa más rápido.
	HAND_ANCHOR_RELEASE_SPEED = 14,

	-- Fracción de PULL_DURATION que tarda la mano en llegar al punto de agarre.
	HAND_GRAB_TIME_FRACTION = 0.25,

	----------------------------------------------------------------------------
	-- PARED / SUPERFICIE INCLINADA (result.Normal.Y <= GROUND_NORMAL_Y)
	----------------------------------------------------------------------------
	-- Impulso vertical (studs/s) para escalar.
	WALL_UPWARD_BOOST = 44,

	-- Rebote hacia afuera (studs/s) a lo largo de result.Normal.
	WALL_BOUNCE_FORCE = 56,

	-- Toque extra (studs/s) en la dirección horizontal de la cámara.
	WALL_LOOK_FORCE = 14,

	----------------------------------------------------------------------------
	-- RITMO (combo al alternar manos en el suelo)
	----------------------------------------------------------------------------
	-- Ventana (segundos) entre zancadas de suelo para que cuente como ritmo.
	COMBO_WINDOW = 0.6,

	-- Alternancias consecutivas necesarias para el bonus máximo.
	COMBO_MAX_STEPS = 6,

	-- Multiplicador de la velocidad del jalón si repites la MISMA mano (rompe el combo).
	SAME_HAND_MULTIPLIER = 0.8,

	-- Alcance máximo (studs) del Spherecast desde la cámara.
	MAX_REACH = 8,

	-- Radio de la esfera del Spherecast. Más grande = más tolerante al apuntar.
	SPHERE_RADIUS = 1.2,

	-- Cooldown (segundos) INDEPENDIENTE por mano. Corto para poder alternar Izq/Der.
	HAND_COOLDOWN = 0.18,

	-- Velocidad máxima (studs/s) tras un impulso o jalón. Evita salir volando del mapa.
	-- Debe ser >= PULL_COMBO_MAX_SPEED.
	MAX_SPEED = 90,

	-- WalkSpeed base: caminar normal en lobby/tienda. Correr con manos llega a 40-58.
	BASE_WALK_SPEED = 12,

	-- Kick de FOV (grados extra) al golpear una superficie válida.
	FOV_KICK = 9,

	-- true = imprime información y dibuja marcadores de depuración del Spherecast.
	DEBUG_MODE = false,

	----------------------------------------------------------------------------
	-- Ajustes secundarios
	----------------------------------------------------------------------------
	-- Fracción de la inercia horizontal que se conserva en paredes.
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
	mode: string, -- "idle" | "strike" (golpe rápido) | "anchor" (clavada en el suelo) | "release" (regresa)
	animStart: number,
	animTarget: Vector3?, -- objetivo del golpe rápido
	anchorPoint: Vector3, -- punto del mundo donde queda clavada la mano
	grabFrom: Vector3, -- posición de la mano al iniciar el agarre
	lastPos: Vector3, -- última posición renderizada (para soltar suavemente)
	part: Part?,
	button: TextButton?,
}

local hands: { [string]: Hand } = {
	Left = {
		label = "Mano Izq",
		side = -1,
		color = CONFIG.LEFT_HAND_COLOR,
		readyAt = 0,
		mode = "idle",
		animStart = -math.huge,
		animTarget = nil,
		anchorPoint = Vector3.zero,
		grabFrom = Vector3.zero,
		lastPos = Vector3.zero,
		part = nil,
		button = nil,
	},
	Right = {
		label = "Mano Der",
		side = 1,
		color = CONFIG.RIGHT_HAND_COLOR,
		readyAt = 0,
		mode = "idle",
		animStart = -math.huge,
		animTarget = nil,
		anchorPoint = Vector3.zero,
		grabFrom = Vector3.zero,
		lastPos = Vector3.zero,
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

-- Estado del ritmo de carrera (suelo)
local combo = {
	lastHand = nil :: Hand?,
	lastTime = -math.huge,
	count = 0,
}

-- Estado del jalón de agarre en el suelo (se avanza en Heartbeat)
local pull = {
	active = false,
	startTime = 0,
	direction = Vector3.zero,
	peakSpeed = 0,
}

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

local function isCharacterFrozen(): boolean
	return currentCharacter ~= nil and currentCharacter:GetAttribute("IsFrozen") == true
end

local function getSpeedMultiplier(): number
	if currentCharacter then
		local value = currentCharacter:GetAttribute("SpeedMultiplier")
		if typeof(value) == "number" and value > 0 then
			return value
		end
	end
	return 1
end

local function syncMovementAttributes()
	local humanoid = currentHumanoid
	if not humanoid then
		return
	end
	if isCharacterFrozen() then
		pull.active = false
		humanoid.WalkSpeed = 0
	else
		humanoid.WalkSpeed = CONFIG.BASE_WALK_SPEED * getSpeedMultiplier()
	end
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
	hand.mode = "idle"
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
		hand.mode = "idle"
	end
end

-- Golpe rápido y vuelta (paredes y fallos)
local function startHandAnimation(hand: Hand, target: Vector3)
	hand.mode = "strike"
	hand.animStart = os.clock()
	hand.animTarget = target
end

-- Agarre del suelo: la mano llega al punto y se queda clavada en el mundo
-- durante PULL_DURATION; luego se suelta y vuelve al reposo.
local function startHandAnchor(hand: Hand, point: Vector3)
	hand.mode = "anchor"
	hand.animStart = os.clock()
	hand.animTarget = nil
	hand.anchorPoint = point
	hand.grabFrom = hand.lastPos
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
-- Dirección horizontal de la cámara (nunca NaN, aunque mires recto al suelo/cielo)
local function flatLook(look: Vector3, root: BasePart): Vector3
	local flat = Vector3.new(look.X, 0, look.Z)
	if flat.Magnitude < 0.05 then
		flat = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
	end
	if flat.Magnitude < 1e-3 then
		return Vector3.zAxis * -1
	end
	return flat.Unit
end

-- Actualiza el ritmo de carrera y devuelve (alpha 0..1, multiplicador de mano repetida)
local function updateCombo(hand: Hand, now: number): (number, number)
	local handMultiplier = 1
	local inWindow = (now - combo.lastTime) <= CONFIG.COMBO_WINDOW

	if combo.lastHand ~= nil and inWindow then
		if combo.lastHand ~= hand then
			combo.count = math.min(combo.count + 1, CONFIG.COMBO_MAX_STEPS)
		else
			-- Misma mano: impulso menor y se pierde el ritmo
			handMultiplier = CONFIG.SAME_HAND_MULTIPLIER
			combo.count = 0
		end
	else
		combo.count = 0 -- ventana vencida o primera zancada
	end

	combo.lastHand = hand
	combo.lastTime = now
	return combo.count / CONFIG.COMBO_MAX_STEPS, handMultiplier
end

-- Avanza el jalón de agarre: velocidad horizontal con ease-out, Y raso, sin fricción del Humanoid
local function stepPull()
	if not pull.active then
		return
	end
	local humanoid, root = currentHumanoid, currentRoot
	if not humanoid or not root or humanoid.Health <= 0 then
		pull.active = false
		return
	end
	if isCharacterFrozen() then
		pull.active = false
		humanoid.WalkSpeed = 0
		return
	end

	local elapsed = os.clock() - pull.startTime
	if elapsed >= CONFIG.PULL_DURATION then
		-- Fin del jalón: dejamos de fijar la velocidad y la inercia se apaga sola
		pull.active = false
		return
	end

	local alpha = elapsed / CONFIG.PULL_DURATION
	local ease = 1 - (1 - alpha) * (1 - alpha) -- ease-out cuadrático
	local speed = pull.peakSpeed * (1 - (1 - CONFIG.PULL_END_FRACTION) * ease)

	-- Y: la actual en el aire; 0 si hay suelo. Forzar Freefall evita que el control de
	-- suelo / la fricción del Humanoid se coma la velocidad horizontal.
	local velocityY = root.AssemblyLinearVelocity.Y
	if humanoid.FloorMaterial ~= Enum.Material.Air then
		humanoid:ChangeState(Enum.HumanoidStateType.Freefall)
		velocityY = 0
	end

	root.AssemblyLinearVelocity = pull.direction * speed + Vector3.yAxis * velocityY
end

local function startPull(direction: Vector3, peakSpeed: number)
	pull.active = true
	pull.startTime = os.clock()
	pull.direction = direction
	pull.peakSpeed = peakSpeed
	stepPull() -- respuesta inmediata en el mismo frame del clic
end

local function applyImpulse(humanoid: Humanoid, root: BasePart, result: RaycastResult, look: Vector3, hand: Hand, now: number)
	if isCharacterFrozen() then
		pull.active = false
		humanoid.WalkSpeed = 0
		return
	end

	local speedMultiplier = getSpeedMultiplier()
	local maxSpeed = CONFIG.MAX_SPEED * math.max(speedMultiplier, 1)
	local current = root.AssemblyLinearVelocity
	local currentHorizontal = Vector3.new(current.X, 0, current.Z)
	local forward = flatLook(look, root)
	local normal = result.Normal
	local newVelocity: Vector3

	if normal.Y > CONFIG.GROUND_NORMAL_Y then
		-- SUELO: jalón sostenido hacia adelante, sin brinco. La velocidad la
		-- aplica stepPull() (aquí y luego cada Heartbeat durante PULL_DURATION).
		local alpha, handMultiplier = updateCombo(hand, now)
		local pullSpeed = CONFIG.PULL_SPEED * speedMultiplier
		local pullComboMaxSpeed = CONFIG.PULL_COMBO_MAX_SPEED * speedMultiplier
		local baseSpeed = pullSpeed + (pullComboMaxSpeed - pullSpeed) * alpha
		-- Si ya ibas más rápido hacia adelante (p. ej. saliendo de una pared), no te frena
		local alongForward = currentHorizontal:Dot(forward)
		local peak = math.min(math.max(baseSpeed * handMultiplier, alongForward), maxSpeed)

		startPull(forward, peak)

		debugPrint(("SUELO jalón combo=%d alpha=%.2f mult=%.2f pico=%.1f"):format(combo.count, alpha, handMultiplier, peak))
		return
	else
		-- PARED / INCLINADA: cancela cualquier jalón y sube + rebota + toque de cámara
		pull.active = false
		-- (Y de la normal limitada a >= 0 para que un techo no te empuje hacia abajo)
		local bounce = Vector3.new(normal.X, math.max(normal.Y, 0), normal.Z) * (CONFIG.WALL_BOUNCE_FORCE * speedMultiplier)
		local horizontal = currentHorizontal * CONFIG.INERTIA_KEEP
			+ Vector3.new(bounce.X, 0, bounce.Z)
			+ forward * CONFIG.WALL_LOOK_FORCE
		local vertical = CONFIG.WALL_UPWARD_BOOST * speedMultiplier + bounce.Y + math.max(current.Y, 0) * CONFIG.INERTIA_KEEP * 0.5
		newVelocity = horizontal + Vector3.yAxis * vertical

		debugPrint("PARED/INCLINADA normal", normal)
	end

	if newVelocity.Magnitude > maxSpeed then
		newVelocity = newVelocity.Unit * maxSpeed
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
	if not humanoid or not root or not camera or humanoid.Health <= 0 or isCharacterFrozen() then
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

	local handPoint = result.Position + result.Normal * (CONFIG.HAND_SIZE * 0.5)
	if result.Normal.Y > CONFIG.GROUND_NORMAL_Y then
		startHandAnchor(hand, handPoint) -- queda clavada en el suelo durante el jalón
	else
		startHandAnimation(hand, handPoint)
	end
	applyImpulse(humanoid, root, result, look, hand, now)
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

			if hand.mode == "anchor" and (now - hand.animStart) >= CONFIG.PULL_DURATION then
				hand.mode = "release" -- terminó el jalón: soltar el suelo
			end

			if hand.mode == "anchor" then
				-- Llega rápido al punto y se queda clavada en coordenadas del MUNDO:
				-- el cuerpo avanza y la mano se va quedando atrás respecto a la cámara.
				local grabTime = math.max(CONFIG.PULL_DURATION * CONFIG.HAND_GRAB_TIME_FRACTION, 1e-3)
				local grab = math.clamp((now - hand.animStart) / grabTime, 0, 1)
				grab = 1 - (1 - grab) * (1 - grab)
				position = hand.grabFrom:Lerp(hand.anchorPoint, grab)
			elseif hand.mode == "release" then
				-- Vuelve suavemente (exponencial) a su posición de reposo frente a la cámara
				position = hand.lastPos:Lerp(restPosition, 1 - math.exp(-dt * CONFIG.HAND_ANCHOR_RELEASE_SPEED))
				if (position - restPosition).Magnitude < 0.03 then
					hand.mode = "idle"
					position = restPosition
				end
			elseif hand.mode == "strike" then
				local target = hand.animTarget
				local alpha = (now - hand.animStart) / CONFIG.HAND_ANIM_TIME
				if target == nil or alpha >= 1 then
					hand.mode = "idle"
					hand.animTarget = nil
				else
					position = restPosition:Lerp(target, pushCurve(alpha))
				end
			end

			hand.lastPos = position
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
	pull.active = false
	currentCharacter = nil
	currentHumanoid = nil
	currentRoot = nil
	fovOffset = 0
	combo.lastHand = nil
	combo.lastTime = -math.huge
	combo.count = 0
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
	humanoid.UseJumpPower = true
	humanoid.JumpPower = CONFIG.JUMP_POWER
	syncMovementAttributes()

	table.insert(characterConnections, character:GetAttributeChangedSignal("IsFrozen"):Connect(syncMovementAttributes))
	table.insert(characterConnections, character:GetAttributeChangedSignal("SpeedMultiplier"):Connect(syncMovementAttributes))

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

	-- El jalón de agarre se mantiene cada frame mientras dura PULL_DURATION
	table.insert(characterConnections, RunService.Heartbeat:Connect(stepPull))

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
