--!strict
--[[
	MapManager.server.luau
	Gestor autoritativo del Lobby físico y los 3 mapas jugables (Bloque 6).

	Responsabilidades:
	- Construye Workspace.Lobby (en Y = 180) si no existe, con LobbySpawns, letrero y parkour de práctica.
	- Expone ServerStorage.MapHooks (BindableFunctions):
	  LoadMap(mapId), UnloadMap(), GetLobbySpawns(), GetActiveMapSpawns().
	- Si existe ServerStorage.Maps[mapId], lo clona en Workspace.ActiveMap; si no, lo construye
	  proceduralmente optimizado para movimiento de gorila (180x180 cerrado, pilares paralelos,
	  rutas sin callejones sin salida, luces reales para el Pulso EMP, SurvivorSpawns,
	  MonsterSpawn y BananaSpawns).
	- Mapas: Backrooms, BodegaBackrooms (con Sala de Prichos, Pozole de Lavadero y AimeP3) y CryoLab.
	- Aplica Lighting del mapa/lobby y notifica a AbilitiesManager vía ServerStorage.AbilityHooks.RefreshBaseLighting.

	Rojo: src/server/MapManager.server.luau -> ServerScriptService.Server.MapManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Lighting = game:GetService("Lighting")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Utilidades de construcción
--------------------------------------------------------------------------------
local LOBBY_CENTER = Vector3.new(0, 180, 0)
local MAP_HALF = 90 -- Mapa 180 x 180 studs
local MAP_HEIGHT = 38

local function makePart(
	parent: Instance,
	name: string,
	size: Vector3,
	cf: CFrame,
	color: Color3,
	material: Enum.Material,
	transparency: number?,
	canCollide: boolean?
): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cf
	part.Color = color
	part.Material = material
	part.Anchored = true
	part.CanCollide = if canCollide ~= nil then canCollide else true
	part.Transparency = transparency or 0
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Parent = parent
	return part
end

local function makeMarker(parent: Instance, name: string, pos: Vector3): Part
	local marker = Instance.new("Part")
	marker.Name = name
	marker.Size = Vector3.new(2, 1, 2)
	marker.CFrame = CFrame.new(pos)
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.Transparency = 1
	marker.Parent = parent
	return marker
end

local function addCeilingLight(parent: Instance, pos: Vector3, color: Color3, brightness: number, range: number, size: Vector3?)
	local fixture = makePart(
		parent,
		"CeilingLight",
		size or Vector3.new(6, 0.4, 3),
		CFrame.new(pos),
		color,
		Enum.Material.Neon,
		0,
		false
	)
	fixture.CastShadow = false
	local light = Instance.new("PointLight")
	light.Color = color
	light.Brightness = brightness
	light.Range = range
	light.Shadows = false
	light.Parent = fixture
	return fixture
end

local function addSurfaceSign(
	part: BasePart,
	face: Enum.NormalId,
	title: string,
	subtitle: string?,
	bgColor: Color3,
	textColor: Color3
)
	local gui = Instance.new("SurfaceGui")
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 30
	gui.Parent = part

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = bgColor
	bg.Size = UDim2.fromScale(1, 1)
	bg.BorderSizePixel = 0
	bg.Parent = gui

	local titleLbl = Instance.new("TextLabel")
	titleLbl.BackgroundTransparency = 1
	titleLbl.Size = if subtitle then UDim2.fromScale(1, 0.62) else UDim2.fromScale(1, 1)
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextScaled = true
	titleLbl.TextColor3 = textColor
	titleLbl.Text = title
	titleLbl.Parent = bg

	if subtitle then
		local subLbl = Instance.new("TextLabel")
		subLbl.BackgroundTransparency = 1
		subLbl.Position = UDim2.fromScale(0, 0.62)
		subLbl.Size = UDim2.fromScale(1, 0.34)
		subLbl.Font = Enum.Font.GothamBold
		subLbl.TextScaled = true
		subLbl.TextColor3 = Color3.fromRGB(230, 235, 245)
		subLbl.Text = subtitle
		subLbl.Parent = bg
	end
end

local function addBillboardLabel(adornee: BasePart, text: string, color: Color3, yOffset: number)
	local bb = Instance.new("BillboardGui")
	bb.Name = "LabelBillboard"
	bb.Adornee = adornee
	bb.Size = UDim2.fromOffset(210, 40)
	bb.StudsOffset = Vector3.new(0, yOffset, 0)
	bb.MaxDistance = 85
	bb.AlwaysOnTop = false
	bb.Parent = adornee

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundColor3 = Color3.fromRGB(16, 18, 26)
	lbl.BackgroundTransparency = 0.2
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.Font = Enum.Font.GothamBlack
	lbl.TextScaled = true
	lbl.TextColor3 = color
	lbl.Text = text
	lbl.Parent = bb

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = lbl

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 4)
	pad.PaddingBottom = UDim.new(0, 4)
	pad.Parent = lbl
end

--------------------------------------------------------------------------------
-- Iluminación y sincronización con AbilitiesManager
--------------------------------------------------------------------------------
local function applyLightingConfig(cfg: GameConfig.MapLightingConfig)
	Lighting.Brightness = cfg.Brightness
	Lighting.Ambient = cfg.Ambient
	Lighting.OutdoorAmbient = cfg.OutdoorAmbient
	Lighting.FogStart = cfg.FogStart
	Lighting.FogEnd = cfg.FogEnd
	Lighting.FogColor = cfg.FogColor

	-- Notificar a AbilitiesManager para que actualice su iluminación base antes del próximo EMP
	local abilityHooks = ServerStorage:FindFirstChild("AbilityHooks")
	local refreshHook = if abilityHooks then abilityHooks:FindFirstChild("RefreshBaseLighting") else nil
	if refreshHook and refreshHook:IsA("BindableFunction") then
		pcall(function()
			refreshHook:Invoke()
		end)
	end
end

--------------------------------------------------------------------------------
-- 1. CONSTRUCCIÓN DEL LOBBY FÍSICO (Workspace.Lobby en Y = 180)
--------------------------------------------------------------------------------
local function ensureLobby(): Model
	local existing = workspace:FindFirstChild("Lobby")
	if existing and existing:IsA("Model") then
		return existing
	end

	local lobby = Instance.new("Model")
	lobby.Name = "Lobby"

	local c = LOBBY_CENTER
	local half = 38
	local height = 30

	-- Piso estilizado y anillo decorativo
	makePart(lobby, "Floor", Vector3.new(half * 2, 2, half * 2), CFrame.new(c), Color3.fromRGB(28, 32, 44), Enum.Material.SmoothPlastic)
	local padRing = makePart(
		lobby,
		"CenterPad",
		Vector3.new(26, 0.25, 26),
		CFrame.new(c + Vector3.new(0, 1.15, 0)),
		Color3.fromRGB(38, 46, 66),
		Enum.Material.SmoothPlastic
	)
	padRing.CanCollide = true
	makePart(lobby, "NeonAccentN", Vector3.new(28, 0.3, 0.6), CFrame.new(c + Vector3.new(0, 1.2, -13.5)), Color3.fromRGB(80, 215, 255), Enum.Material.Neon, 0, false)
	makePart(lobby, "NeonAccentS", Vector3.new(28, 0.3, 0.6), CFrame.new(c + Vector3.new(0, 1.2, 13.5)), Color3.fromRGB(255, 210, 70), Enum.Material.Neon, 0, false)

	-- Techo a buena altura + luces
	makePart(lobby, "Ceiling", Vector3.new(half * 2, 2, half * 2), CFrame.new(c + Vector3.new(0, height, 0)), Color3.fromRGB(24, 28, 38), Enum.Material.SmoothPlastic)
	for _, offset in {
		Vector3.new(-18, height - 1.3, -18),
		Vector3.new(18, height - 1.3, -18),
		Vector3.new(-18, height - 1.3, 18),
		Vector3.new(18, height - 1.3, 18),
	} do
		addCeilingLight(lobby, c + offset, Color3.fromRGB(220, 235, 255), 1.6, 55, Vector3.new(8, 0.4, 4))
	end

	-- Muros translúcidos perimetrales + columnas de esquina
	local wallY = c.Y + height * 0.5
	makePart(lobby, "WallN", Vector3.new(half * 2, height, 1.5), CFrame.new(c.X, wallY, c.Z - half), Color3.fromRGB(130, 185, 235), Enum.Material.Glass, 0.68)
	makePart(lobby, "WallS", Vector3.new(half * 2, height, 1.5), CFrame.new(c.X, wallY, c.Z + half), Color3.fromRGB(130, 185, 235), Enum.Material.Glass, 0.68)
	makePart(lobby, "WallW", Vector3.new(1.5, height, half * 2), CFrame.new(c.X - half, wallY, c.Z), Color3.fromRGB(130, 185, 235), Enum.Material.Glass, 0.68)
	makePart(lobby, "WallE", Vector3.new(1.5, height, half * 2), CFrame.new(c.X + half, wallY, c.Z), Color3.fromRGB(130, 185, 235), Enum.Material.Glass, 0.68)

	for _, corner in {
		Vector3.new(-half, wallY, -half),
		Vector3.new(half, wallY, -half),
		Vector3.new(-half, wallY, half),
		Vector3.new(half, wallY, half),
	} do
		makePart(lobby, "CornerPillar", Vector3.new(3.5, height, 3.5), CFrame.new(c.X + corner.X, corner.Y, c.Z + corner.Z), Color3.fromRGB(40, 46, 62), Enum.Material.Metal)
	end

	-- Letrero principal del juego en el muro norte
	local signBoard = makePart(
		lobby,
		"GameTitleSign",
		Vector3.new(34, 9, 1.2),
		CFrame.new(c + Vector3.new(0, 16, -half + 1.8)),
		Color3.fromRGB(18, 22, 32),
		Enum.Material.SmoothPlastic
	)
	addSurfaceSign(
		signBoard,
		Enum.NormalId.Back,
		"🦍 GORILLA RUN",
		"SIGILO · CAZA · PARKOUR",
		Color3.fromRGB(18, 22, 34),
		Color3.fromRGB(255, 215, 72)
	)

	-- Pilares de práctica de wall-jump en el Lobby
	makePart(lobby, "PracticePillarA", Vector3.new(4, 18, 4), CFrame.new(c + Vector3.new(-22, 10, -8)), Color3.fromRGB(58, 120, 185), Enum.Material.SmoothPlastic)
	makePart(lobby, "PracticePillarB", Vector3.new(4, 18, 4), CFrame.new(c + Vector3.new(-10, 10, -8)), Color3.fromRGB(58, 120, 185), Enum.Material.SmoothPlastic)
	makePart(lobby, "PracticeLedge", Vector3.new(14, 1.5, 8), CFrame.new(c + Vector3.new(-16, 17, -18)), Color3.fromRGB(70, 195, 140), Enum.Material.SmoothPlastic)

	-- Carpeta LobbySpawns con SpawnLocations reales (para spawn inicial automático)
	local spawnsFolder = Instance.new("Folder")
	spawnsFolder.Name = "LobbySpawns"
	spawnsFolder.Parent = lobby

	local spawnOffsets = {
		Vector3.new(-8, 1.5, 6),
		Vector3.new(0, 1.5, 6),
		Vector3.new(8, 1.5, 6),
		Vector3.new(-8, 1.5, 14),
		Vector3.new(0, 1.5, 14),
		Vector3.new(8, 1.5, 14),
	}
	for i, offset in spawnOffsets do
		local sp = Instance.new("SpawnLocation")
		sp.Name = "LobbySpawn_" .. tostring(i)
		sp.Size = Vector3.new(5, 1, 5)
		sp.CFrame = CFrame.new(c + offset)
		sp.Anchored = true
		sp.CanCollide = true
		sp.Neutral = true
		sp.Enabled = true
		sp.Duration = 0
		sp.AllowTeamChangeOnTouch = false
		sp.Color = Color3.fromRGB(50, 60, 82)
		sp.Material = Enum.Material.SmoothPlastic
		sp.Transparency = 0.25
		sp.Parent = spawnsFolder
	end

	lobby.Parent = workspace
	return lobby
end

--------------------------------------------------------------------------------
-- Base común para los 3 mapas procedurales (180x180 totalmente cerrado)
--------------------------------------------------------------------------------
local function createMapContainer(mapId: string, floorCol: Color3, floorMat: Enum.Material, wallCol: Color3, wallMat: Enum.Material, ceilCol: Color3, ceilMat: Enum.Material): (Model, Folder, Folder, Folder)
	local model = Instance.new("Model")
	model.Name = "ActiveMap"
	model:SetAttribute("MapId", mapId)

	local survivorSpawns = Instance.new("Folder")
	survivorSpawns.Name = "SurvivorSpawns"
	survivorSpawns.Parent = model

	local monsterSpawn = Instance.new("Folder")
	monsterSpawn.Name = "MonsterSpawn"
	monsterSpawn.Parent = model

	local bananaSpawns = Instance.new("Folder")
	bananaSpawns.Name = "BananaSpawns"
	bananaSpawns.Parent = model

	-- Piso y techo sólidos
	makePart(model, "ArenaFloor", Vector3.new(MAP_HALF * 2 + 4, 2, MAP_HALF * 2 + 4), CFrame.new(0, 0, 0), floorCol, floorMat)
	makePart(model, "ArenaCeiling", Vector3.new(MAP_HALF * 2 + 4, 2, MAP_HALF * 2 + 4), CFrame.new(0, MAP_HEIGHT, 0), ceilCol, ceilMat)

	-- 4 muros exteriores cerrados (nadie cae fuera del mapa)
	local wallMidY = MAP_HEIGHT * 0.5
	makePart(model, "OuterWallN", Vector3.new(MAP_HALF * 2 + 4, MAP_HEIGHT, 3), CFrame.new(0, wallMidY, -MAP_HALF), wallCol, wallMat)
	makePart(model, "OuterWallS", Vector3.new(MAP_HALF * 2 + 4, MAP_HEIGHT, 3), CFrame.new(0, wallMidY, MAP_HALF), wallCol, wallMat)
	makePart(model, "OuterWallW", Vector3.new(3, MAP_HEIGHT, MAP_HALF * 2 + 4), CFrame.new(-MAP_HALF, wallMidY, 0), wallCol, wallMat)
	makePart(model, "OuterWallE", Vector3.new(3, MAP_HEIGHT, MAP_HALF * 2 + 4), CFrame.new(MAP_HALF, wallMidY, 0), wallCol, wallMat)

	return model, survivorSpawns, monsterSpawn, bananaSpawns
end

--------------------------------------------------------------------------------
-- MAPA 1: BACKROOMS (Nivel 0)
--------------------------------------------------------------------------------
local function buildBackroomsMap(): Model
	local carpet = Color3.fromRGB(186, 170, 112)
	local wallpaper = Color3.fromRGB(220, 206, 134)
	local trim = Color3.fromRGB(150, 132, 86)
	local ceiling = Color3.fromRGB(208, 204, 182)

	local map, survivorSpawns, monsterSpawn, bananaSpawns = createMapContainer(
		"Backrooms",
		carpet,
		Enum.Material.Fabric,
		wallpaper,
		Enum.Material.Concrete,
		ceiling,
		Enum.Material.Concrete
	)

	-- Laberinto modular con múltiples salidas (0 callejones sin salida) y altura escalable
	local wallDefs = {
		-- Segmentos interiores norte/sur con vanos anchos
		{ Vector3.new(30, 22, 3), Vector3.new(-42, 12, -45) },
		{ Vector3.new(30, 22, 3), Vector3.new(42, 12, -45) },
		{ Vector3.new(30, 22, 3), Vector3.new(-42, 12, 45) },
		{ Vector3.new(30, 22, 3), Vector3.new(42, 12, 45) },
		-- Segmentos este/oeste
		{ Vector3.new(3, 22, 30), Vector3.new(-45, 12, 0) },
		{ Vector3.new(3, 22, 30), Vector3.new(45, 12, 0) },
		-- Particiones intermedias (dejan huecos altos por encima para Gorilla Tag parkour)
		{ Vector3.new(26, 16, 3), Vector3.new(0, 9, -24) },
		{ Vector3.new(26, 16, 3), Vector3.new(0, 9, 24) },
		{ Vector3.new(3, 16, 22), Vector3.new(-22, 9, -62) },
		{ Vector3.new(3, 16, 22), Vector3.new(22, 9, 62) },
		{ Vector3.new(24, 16, 3), Vector3.new(-64, 9, -18) },
		{ Vector3.new(24, 16, 3), Vector3.new(64, 9, 18) },
	}
	for i, def in wallDefs do
		local w = makePart(map, "MazeWall_" .. tostring(i), def[1], CFrame.new(def[2]), wallpaper, Enum.Material.Concrete)
		makePart(
			map,
			"Baseboard_" .. tostring(i),
			Vector3.new(def[1].X + 0.3, 1.2, def[1].Z + 0.3),
			CFrame.new(def[2].X, 1.6, def[2].Z),
			trim,
			Enum.Material.Wood
		)
		local _ = w
	end

	-- Pares de columnas cuadradas paralelas (separación ~13 studs ideal para wall-jumping)
	local pillarCoords = {
		Vector3.new(-24, 19, -24), Vector3.new(-11, 19, -24),
		Vector3.new(24, 19, -24), Vector3.new(11, 19, -24),
		Vector3.new(-24, 19, 24), Vector3.new(-11, 19, 24),
		Vector3.new(24, 19, 24), Vector3.new(11, 19, 24),
		Vector3.new(-64, 19, -58), Vector3.new(-64, 19, -44),
		Vector3.new(64, 19, 58), Vector3.new(64, 19, 44),
		Vector3.new(-64, 19, 44), Vector3.new(64, 19, -44),
	}
	for i, pos in pillarCoords do
		makePart(map, "Column_" .. tostring(i), Vector3.new(5, 36, 5), CFrame.new(pos), wallpaper, Enum.Material.Concrete)
	end

	-- Vigas altas para rebotar y correr sobre el laberinto
	local beams = {
		{ Vector3.new(90, 2.5, 4), Vector3.new(0, 22, -45) },
		{ Vector3.new(90, 2.5, 4), Vector3.new(0, 22, 45) },
		{ Vector3.new(4, 2.5, 90), Vector3.new(-45, 22, 0) },
		{ Vector3.new(4, 2.5, 90), Vector3.new(45, 22, 0) },
		{ Vector3.new(38, 2, 5), Vector3.new(0, 17, 0) },
	}
	for i, b in beams do
		makePart(map, "ParkourBeam_" .. tostring(i), b[1], CFrame.new(b[2]), trim, Enum.Material.Concrete)
	end

	-- Paneles fluorescentes reales en el techo (apagables por EMP)
	for _, gx in { -60, -20, 20, 60 } do
		for _, gz in { -60, -20, 20, 60 } do
			addCeilingLight(map, Vector3.new(gx, MAP_HEIGHT - 1.3, gz), Color3.fromRGB(255, 248, 200), 1.45, 54, Vector3.new(7, 0.35, 3.5))
		end
	end

	-- Spawns
	makeMarker(monsterSpawn, "MonsterSpawn_1", Vector3.new(0, 4, 0))

	local survPoints = {
		Vector3.new(-74, 4, -74), Vector3.new(74, 4, -74),
		Vector3.new(-74, 4, 74), Vector3.new(74, 4, 74),
		Vector3.new(-74, 4, 0), Vector3.new(74, 4, 0),
		Vector3.new(0, 4, -74), Vector3.new(0, 4, 74),
	}
	for i, pt in survPoints do
		makeMarker(survivorSpawns, "SurvivorSpawn_" .. tostring(i), pt)
	end

	local bananaPoints = {
		Vector3.new(-72, 1.5, -32), Vector3.new(-72, 1.5, 32),
		Vector3.new(72, 1.5, -32), Vector3.new(72, 1.5, 32),
		Vector3.new(-32, 1.5, -72), Vector3.new(32, 1.5, -72),
		Vector3.new(-32, 1.5, 72), Vector3.new(32, 1.5, 72),
		Vector3.new(-32, 1.5, 0), Vector3.new(32, 1.5, 0),
		Vector3.new(0, 1.5, -42), Vector3.new(0, 1.5, 42),
		Vector3.new(-58, 1.5, -62), Vector3.new(58, 1.5, -62),
		Vector3.new(-58, 1.5, 62), Vector3.new(58, 1.5, 62),
		Vector3.new(-18, 1.5, -10), Vector3.new(18, 1.5, 10),
		-- Bananas en vigas elevadas (premian el parkour)
		Vector3.new(0, 23.5, -45), Vector3.new(0, 23.5, 45),
		Vector3.new(-45, 23.5, 0), Vector3.new(45, 23.5, 0),
		Vector3.new(0, 18.5, 0),
	}
	for i, pt in bananaPoints do
		makeMarker(bananaSpawns, "BananaSpawn_" .. tostring(i), pt)
	end

	return map
end

--------------------------------------------------------------------------------
-- MAPA 2: BACKROOM BODEGA AURRERÁ (con SALA DE PRICHOS, Pozole y AimeP3)
--------------------------------------------------------------------------------
local function buildPrichosRoom(map: Model)
	local prichos = Instance.new("Model")
	prichos.Name = "SalaDePrichos"
	prichos.Parent = map

	local pink = Color3.fromRGB(255, 68, 175)
	local yellow = Color3.fromRGB(255, 224, 58)
	local wallWhite = Color3.fromRGB(240, 238, 245)

	-- Piso destacado de la Sala de Prichos (esquina NE: X = 36..86, Z = -86..-34)
	makePart(prichos, "PrichosFloor", Vector3.new(50, 0.35, 52), CFrame.new(61, 1.15, -60), Color3.fromRGB(250, 238, 248), Enum.Material.SmoothPlastic)

	-- Muros divisores con dos entradas amplias (al Oeste y al Sur -> cero callejones sin salida)
	makePart(prichos, "PrichosWallW_Top", Vector3.new(2, 22, 16), CFrame.new(36, 12, -78), wallWhite, Enum.Material.SmoothPlastic)
	makePart(prichos, "PrichosWallW_Bot", Vector3.new(2, 22, 12), CFrame.new(36, 12, -40), wallWhite, Enum.Material.SmoothPlastic)
	makePart(prichos, "PrichosWallS_Left", Vector3.new(14, 22, 2), CFrame.new(43, 12, -34), wallWhite, Enum.Material.SmoothPlastic)
	makePart(prichos, "PrichosWallS_Right", Vector3.new(14, 22, 2), CFrame.new(79, 12, -34), wallWhite, Enum.Material.SmoothPlastic)

	-- Arco luminoso neón rosa/amarillo en ambas entradas con letrero "SALA DE PRICHOS"
	local archSignS = makePart(prichos, "PrichosSignS", Vector3.new(24, 5.5, 1.4), CFrame.new(61, 18, -34), pink, Enum.Material.Neon, 0, false)
	addSurfaceSign(archSignS, Enum.NormalId.Back, "★ SALA DE PRICHOS ★", "TODO A $22 · POZOLE & AIMEP3", Color3.fromRGB(235, 45, 145), yellow)
	addSurfaceSign(archSignS, Enum.NormalId.Front, "★ SALA DE PRICHOS ★", "TODO A $22", Color3.fromRGB(235, 45, 145), yellow)

	local archSignW = makePart(prichos, "PrichosSignW", Vector3.new(1.4, 5.5, 22), CFrame.new(36, 18, -58), yellow, Enum.Material.Neon, 0, false)
	addSurfaceSign(archSignW, Enum.NormalId.Left, "★ SALA DE PRICHOS ★", "ENTRA AQUÍ", Color3.fromRGB(235, 45, 145), yellow)

	-- Tiras neón decorativas
	makePart(prichos, "NeonTrim1", Vector3.new(48, 0.7, 0.7), CFrame.new(61, 22.5, -88), pink, Enum.Material.Neon, 0, false)
	makePart(prichos, "NeonTrim2", Vector3.new(0.7, 0.7, 50), CFrame.new(88, 22.5, -60), yellow, Enum.Material.Neon, 0, false)
	addCeilingLight(prichos, Vector3.new(61, MAP_HEIGHT - 1.3, -60), Color3.fromRGB(255, 215, 240), 2.1, 60, Vector3.new(10, 0.4, 5))

	-- Canastillas coloridas de Prichos (decoración escalable)
	for i, bx in { 45, 61, 77 } do
		makePart(prichos, "PrichosBin_" .. tostring(i), Vector3.new(6, 4, 4), CFrame.new(bx, 3, -82), if i % 2 == 0 then pink else yellow, Enum.Material.SmoothPlastic)
	end

	----------------------------------------------------------------------------
	-- A) LAVADERO CON OLLA HUMEANTE DE POZOLE
	----------------------------------------------------------------------------
	local pozoleModel = Instance.new("Model")
	pozoleModel.Name = "PozoleDeLavadero"
	pozoleModel.Parent = prichos

	local lp = Vector3.new(50, 1, -64)
	-- Base y pileta del lavadero de concreto
	makePart(pozoleModel, "BaseL", Vector3.new(1.2, 3.6, 4.4), CFrame.new(lp + Vector3.new(-2.4, 1.8, 0)), Color3.fromRGB(145, 148, 154), Enum.Material.Concrete)
	makePart(pozoleModel, "BaseR", Vector3.new(1.2, 3.6, 4.4), CFrame.new(lp + Vector3.new(2.4, 1.8, 0)), Color3.fromRGB(145, 148, 154), Enum.Material.Concrete)
	makePart(pozoleModel, "LavaderoSlab", Vector3.new(6.8, 0.9, 4.8), CFrame.new(lp + Vector3.new(0, 3.8, 0)), Color3.fromRGB(168, 172, 178), Enum.Material.Concrete)
	-- Tallador inclinado característico del lavadero
	makePart(pozoleModel, "Washboard", Vector3.new(2.6, 0.4, 3.8), CFrame.new(lp + Vector3.new(-1.8, 4.5, 0)) * CFrame.Angles(0, 0, math.rad(-14)), Color3.fromRGB(182, 186, 192), Enum.Material.Concrete)
	-- Llave de agua
	makePart(pozoleModel, "Faucet", Vector3.new(0.4, 1.6, 0.4), CFrame.new(lp + Vector3.new(1.2, 5.1, -1.8)), Color3.fromRGB(195, 200, 208), Enum.Material.Metal)

	-- Olla metálica con caldo rojo de pozole humeante
	local pot = makePart(pozoleModel, "OllaPozole", Vector3.new(3.2, 2.2, 3.2), CFrame.new(lp + Vector3.new(1.2, 5.2, 0.2)), Color3.fromRGB(72, 76, 86), Enum.Material.Metal)
	pot.Shape = Enum.PartType.Cylinder
	pot.CFrame = CFrame.new(lp + Vector3.new(1.2, 5.2, 0.2)) * CFrame.Angles(0, 0, math.rad(90))

	local broth = makePart(pozoleModel, "CaldoPozole", Vector3.new(0.3, 2.8, 2.8), CFrame.new(lp + Vector3.new(1.2, 6.25, 0.2)) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(225, 62, 24), Enum.Material.Neon, 0.1, false)
	broth.Shape = Enum.PartType.Cylinder

	-- Granos de maíz pozolero flotando
	for g = 1, 5 do
		local ang = (g / 5) * math.pi * 2
		makePart(pozoleModel, "Maiz_" .. tostring(g), Vector3.one * 0.35, CFrame.new(lp + Vector3.new(1.2 + math.cos(ang) * 0.7, 6.42, 0.2 + math.sin(ang) * 0.7)), Color3.fromRGB(255, 245, 210), Enum.Material.SmoothPlastic, 0, false)
	end

	-- Vapor caliente subiendo de la olla
	local steam = Instance.new("ParticleEmitter")
	steam.Color = ColorSequence.new(Color3.fromRGB(255, 242, 225), Color3.fromRGB(225, 225, 225))
	steam.Rate = 12
	steam.Lifetime = NumberRange.new(1.2, 2.0)
	steam.Speed = NumberRange.new(2, 4)
	steam.SpreadAngle = Vector2.new(18, 18)
	steam.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.5),
		NumberSequenceKeypoint.new(1, 1.8),
	})
	steam.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.4),
		NumberSequenceKeypoint.new(1, 1),
	})
	steam.Parent = broth

	addBillboardLabel(pot, "🍲 Pozole de Lavadero", Color3.fromRGB(255, 165, 68), 3.4)

	local pozolePrompt = Instance.new("ProximityPrompt")
	pozolePrompt.Name = "PozolePrompt"
	pozolePrompt.ActionText = "Comer Pozole de Lavadero"
	pozolePrompt.ObjectText = "Sala de Prichos"
	pozolePrompt.HoldDuration = 0.5
	pozolePrompt.MaxActivationDistance = 10
	pozolePrompt.RequiresLineOfSight = false
	pozolePrompt:SetAttribute("PrichosInteraction", "Pozole")
	pozolePrompt.Parent = pot

	----------------------------------------------------------------------------
	-- B) NPC ESTILIZADO DE AIMEP3 SOSTENIENDO AL BEBÉ
	----------------------------------------------------------------------------
	local npc = Instance.new("Model")
	npc.Name = "AimeP3_NPC"
	npc.Parent = prichos

	local np = Vector3.new(72, 1, -64)
	local skin = Color3.fromRGB(238, 198, 165)
	local shirt = Color3.fromRGB(240, 72, 155)
	local pants = Color3.fromRGB(45, 70, 125)
	local hair = Color3.fromRGB(36, 26, 24)

	-- Pedestal sutil de Prichos
	makePart(npc, "Pedestal", Vector3.new(5.5, 0.6, 5.5), CFrame.new(np + Vector3.new(0, 0.3, 0)), yellow, Enum.Material.SmoothPlastic)
	-- Piernas
	makePart(npc, "LeftLeg", Vector3.new(1.1, 2.4, 1.1), CFrame.new(np + Vector3.new(-0.65, 1.8, 0)), pants, Enum.Material.SmoothPlastic)
	makePart(npc, "RightLeg", Vector3.new(1.1, 2.4, 1.1), CFrame.new(np + Vector3.new(0.65, 1.8, 0)), pants, Enum.Material.SmoothPlastic)
	-- Torso (centro de interacción)
	local torso = makePart(npc, "Torso", Vector3.new(2.7, 2.7, 1.5), CFrame.new(np + Vector3.new(0, 4.35, 0)), shirt, Enum.Material.SmoothPlastic)
	-- Brazos extendidos sosteniendo al bebé hacia el frente (+Z)
	makePart(npc, "LeftArm", Vector3.new(0.9, 0.9, 2.1), CFrame.new(np + Vector3.new(-1.55, 4.5, 0.9)), skin, Enum.Material.SmoothPlastic)
	makePart(npc, "RightArm", Vector3.new(0.9, 0.9, 2.1), CFrame.new(np + Vector3.new(1.55, 4.5, 0.9)), skin, Enum.Material.SmoothPlastic)
	-- Cabeza + cabello estilizado + lentes/ojos
	local head = makePart(npc, "Head", Vector3.new(1.9, 1.9, 1.9), CFrame.new(np + Vector3.new(0, 6.7, 0)), skin, Enum.Material.SmoothPlastic)
	makePart(npc, "HairTop", Vector3.new(2.15, 0.85, 2.15), CFrame.new(np + Vector3.new(0, 7.55, -0.1)), hair, Enum.Material.SmoothPlastic)
	makePart(npc, "HairBack", Vector3.new(2.2, 2.2, 0.7), CFrame.new(np + Vector3.new(0, 6.5, -0.9)), hair, Enum.Material.SmoothPlastic)
	makePart(npc, "EyeL", Vector3.new(0.26, 0.26, 0.12), CFrame.new(np + Vector3.new(-0.42, 6.85, 0.96)), Color3.fromRGB(20, 20, 24), Enum.Material.SmoothPlastic, 0, false)
	makePart(npc, "EyeR", Vector3.new(0.26, 0.26, 0.12), CFrame.new(np + Vector3.new(0.42, 6.85, 0.96)), Color3.fromRGB(20, 20, 24), Enum.Material.SmoothPlastic, 0, false)
	makePart(npc, "Smile", Vector3.new(0.65, 0.16, 0.12), CFrame.new(np + Vector3.new(0, 6.3, 0.96)), Color3.fromRGB(210, 60, 95), Enum.Material.SmoothPlastic, 0, false)

	-- Figura estilizada del bebé envuelto en cobijita azul/amarilla en sus brazos
	local babyBody = makePart(npc, "BabyFigure", Vector3.new(1.6, 0.85, 0.85), CFrame.new(np + Vector3.new(0, 4.55, 1.75)), Color3.fromRGB(120, 210, 255), Enum.Material.SmoothPlastic, 0, false)
	local babyHead = makePart(npc, "BabyHead", Vector3.one * 0.78, CFrame.new(np + Vector3.new(-0.85, 4.75, 1.75)), skin, Enum.Material.SmoothPlastic, 0, false)
	babyHead.Shape = Enum.PartType.Ball
	makePart(npc, "BabyCap", Vector3.new(0.7, 0.35, 0.7), CFrame.new(np + Vector3.new(-0.92, 5.1, 1.75)), yellow, Enum.Material.SmoothPlastic, 0, false)
	local _ = babyBody

	addBillboardLabel(head, "AimeP3 - Prichos", pink, 2.8)

	local babyPrompt = Instance.new("ProximityPrompt")
	babyPrompt.Name = "BabyPrompt"
	babyPrompt.ActionText = "Pedir Bebé a AimeP3"
	babyPrompt.ObjectText = "AimeP3 - Prichos"
	babyPrompt.HoldDuration = 0.5
	babyPrompt.MaxActivationDistance = 10
	babyPrompt.RequiresLineOfSight = false
	babyPrompt:SetAttribute("PrichosInteraction", "Baby")
	babyPrompt.Parent = torso
end

local function buildBodegaBackroomsMap(): Model
	local tileFloor = Color3.fromRGB(214, 218, 224)
	local wallWhite = Color3.fromRGB(234, 238, 242)
	local aurreraGreen = Color3.fromRGB(26, 152, 66)
	local aurreraRed = Color3.fromRGB(218, 42, 46)
	local ceilWhite = Color3.fromRGB(224, 228, 234)

	local map, survivorSpawns, monsterSpawn, bananaSpawns = createMapContainer(
		"BodegaBackrooms",
		tileFloor,
		Enum.Material.SmoothPlastic,
		wallWhite,
		Enum.Material.SmoothPlastic,
		ceilWhite,
		Enum.Material.Concrete
	)

	-- Franjas emblemáticas verde y roja de Bodega Aurrerá en los muros exteriores
	for _, z in { -MAP_HALF + 1.8, MAP_HALF - 1.8 } do
		makePart(map, "GreenStripeZ", Vector3.new(MAP_HALF * 2, 4, 0.5), CFrame.new(0, 26, z), aurreraGreen, Enum.Material.SmoothPlastic, 0, false)
		makePart(map, "RedStripeZ", Vector3.new(MAP_HALF * 2, 2, 0.5), CFrame.new(0, 22.8, z), aurreraRed, Enum.Material.SmoothPlastic, 0, false)
	end
	for _, x in { -MAP_HALF + 1.8, MAP_HALF - 1.8 } do
		makePart(map, "GreenStripeX", Vector3.new(0.5, 4, MAP_HALF * 2), CFrame.new(x, 26, 0), aurreraGreen, Enum.Material.SmoothPlastic, 0, false)
		makePart(map, "RedStripeX", Vector3.new(0.5, 2, MAP_HALF * 2), CFrame.new(x, 22.8, 0), aurreraRed, Enum.Material.SmoothPlastic, 0, false)
	end

	-- Anaqueles altos escalables (verdes, blancos y rojos) con pasillo transversal central abierto
	local productColors = {
		Color3.fromRGB(235, 65, 55),
		Color3.fromRGB(55, 165, 240),
		Color3.fromRGB(250, 200, 50),
		Color3.fromRGB(70, 195, 95),
		Color3.fromRGB(245, 125, 50),
	}

	local aisleConfigs = {
		{ x = -60, zRanges = { { -62, -16 }, { 16, 62 } }, label = "PASILLO 1 · ABARROTES" },
		{ x = -30, zRanges = { { -62, -16 }, { 16, 62 } }, label = "PASILLO 2 · LÁCTEOS" },
		{ x = 0, zRanges = { { -62, -16 }, { 16, 62 } }, label = "PASILLO 3 · LIMPIEZA" },
		{ x = 30, zRanges = { { 16, 62 } }, label = "PASILLO 4 · OFERTAS" },
		{ x = 60, zRanges = { { 16, 62 } }, label = "PASILLO 5 · HOGAR" },
	}

	for aIdx, aisle in aisleConfigs do
		-- Cartel colgante de pasillo
		local sign = makePart(
			map,
			"AisleSign_" .. tostring(aIdx),
			Vector3.new(12, 3.2, 0.8),
			CFrame.new(aisle.x, 24, 0),
			if aIdx % 2 == 0 then aurreraRed else aurreraGreen,
			Enum.Material.SmoothPlastic,
			0,
			false
		)
		addSurfaceSign(sign, Enum.NormalId.Front, aisle.label, nil, sign.Color, Color3.new(1, 1, 1))
		addSurfaceSign(sign, Enum.NormalId.Back, aisle.label, nil, sign.Color, Color3.new(1, 1, 1))

		for rIdx, range in aisle.zRanges do
			local zMin, zMax = range[1], range[2]
			local zLen = zMax - zMin
			local zMid = (zMin + zMax) * 0.5

			-- Estructura metálica del anaquel (16 studs de alto, 5.5 de ancho -> escalable y caminable arriba)
			makePart(map, ("RackCore_%d_%d"):format(aIdx, rIdx), Vector3.new(5.5, 16, zLen), CFrame.new(aisle.x, 9, zMid), wallWhite, Enum.Material.Metal)
			-- Repisas escalonadas verdes y rojas para agarrar con manos de gorila
			for level = 1, 3 do
				local y = 4.5 * level
				makePart(
					map,
					("Shelf_%d_%d_%d"):format(aIdx, rIdx, level),
					Vector3.new(6.8, 0.7, zLen + 0.6),
					CFrame.new(aisle.x, y, zMid),
					if level == 3 then aurreraGreen elseif level == 2 then aurreraRed else Color3.fromRGB(200, 206, 214),
					Enum.Material.Metal
				)
			end
			-- Cajas de productos arriba del anaquel
			for cIdx = 1, 4 do
				local cz = zMin + (cIdx - 0.5) * (zLen / 4)
				makePart(
					map,
					("ProductBox_%d_%d_%d"):format(aIdx, rIdx, cIdx),
					Vector3.new(3.6, 2.2, 4.2),
					CFrame.new(aisle.x, 18.1, cz),
					productColors[((aIdx + cIdx) % #productColors) + 1],
					Enum.Material.SmoothPlastic
				)
			end
		end
	end

	-- Pilares paralelos verdes en el pasillo central (Z = 0) para wall-jumping veloz
	for _, px in { -76, -45, -15, 15 } do
		makePart(map, "WarehousePillar", Vector3.new(4, 36, 4), CFrame.new(px, 19, 0), aurreraGreen, Enum.Material.Metal)
	end

	-- Sala de Prichos (esquina noreste con Pozole de Lavadero y AimeP3)
	buildPrichosRoom(map)

	-- Tubos fluorescentes fríos de supermercado en el techo (apagables por EMP)
	for _, gx in { -65, -25, 15, 55 } do
		for _, gz in { -65, -20, 25, 65 } do
			addCeilingLight(map, Vector3.new(gx, MAP_HEIGHT - 1.3, gz), Color3.fromRGB(235, 248, 255), 1.65, 58, Vector3.new(9, 0.35, 2.2))
		end
	end

	-- Spawns
	makeMarker(monsterSpawn, "MonsterSpawn_1", Vector3.new(-74, 4, 74))

	local survPoints = {
		Vector3.new(-74, 4, -74), Vector3.new(-45, 4, -74),
		Vector3.new(-15, 4, -74), Vector3.new(15, 4, -74),
		Vector3.new(75, 4, 74), Vector3.new(45, 4, 74),
		Vector3.new(15, 4, 74), Vector3.new(-15, 4, 0),
	}
	for i, pt in survPoints do
		makeMarker(survivorSpawns, "SurvivorSpawn_" .. tostring(i), pt)
	end

	local bananaPoints = {
		Vector3.new(-75, 1.5, -40), Vector3.new(-75, 1.5, 40),
		Vector3.new(-45, 1.5, -40), Vector3.new(-45, 1.5, 40),
		Vector3.new(-15, 1.5, -40), Vector3.new(-15, 1.5, 40),
		Vector3.new(15, 1.5, -40), Vector3.new(15, 1.5, 40),
		Vector3.new(45, 1.5, 40), Vector3.new(75, 1.5, 40),
		Vector3.new(75, 1.5, 0), Vector3.new(-45, 1.5, 0),
		Vector3.new(0, 1.5, -76), Vector3.new(0, 1.5, 76),
		Vector3.new(45, 1.5, -12), Vector3.new(74, 1.5, -18),
		-- Bananas sobre los anaqueles altos
		Vector3.new(-60, 18.5, -40), Vector3.new(-30, 18.5, 40),
		Vector3.new(0, 18.5, -40), Vector3.new(30, 18.5, 40),
		Vector3.new(60, 18.5, 40),
	}
	for i, pt in bananaPoints do
		makeMarker(bananaSpawns, "BananaSpawn_" .. tostring(i), pt)
	end

	return map
end

--------------------------------------------------------------------------------
-- MAPA 3: LABORATORIO CRIOGÉNICO (2 niveles, pasarelas y cilindros neón)
--------------------------------------------------------------------------------
local function buildCryoLabMap(): Model
	local floorMetal = Color3.fromRGB(36, 44, 58)
	local wallMetal = Color3.fromRGB(46, 56, 74)
	local catwalkCol = Color3.fromRGB(68, 82, 104)
	local cryoCyan = Color3.fromRGB(70, 220, 255)

	local map, survivorSpawns, monsterSpawn, bananaSpawns = createMapContainer(
		"CryoLab",
		floorMetal,
		Enum.Material.DiamondPlate,
		wallMetal,
		Enum.Material.Metal,
		Color3.fromRGB(28, 35, 48),
		Enum.Material.Metal
	)

	-- Segundo piso: pasarela metálica perimetral en Y = 20 + dos puentes centrales
	local level2Y = 20
	makePart(map, "CatwalkN", Vector3.new(160, 1.6, 16), CFrame.new(0, level2Y, -72), catwalkCol, Enum.Material.DiamondPlate)
	makePart(map, "CatwalkS", Vector3.new(160, 1.6, 16), CFrame.new(0, level2Y, 72), catwalkCol, Enum.Material.DiamondPlate)
	makePart(map, "CatwalkW", Vector3.new(16, 1.6, 128), CFrame.new(-72, level2Y, 0), catwalkCol, Enum.Material.DiamondPlate)
	makePart(map, "CatwalkE", Vector3.new(16, 1.6, 128), CFrame.new(72, level2Y, 0), catwalkCol, Enum.Material.DiamondPlate)

	-- Puentes centrales cruzados en Nivel 2 con plataforma central
	makePart(map, "BridgeX", Vector3.new(128, 1.5, 11), CFrame.new(0, level2Y, 0), catwalkCol, Enum.Material.DiamondPlate)
	makePart(map, "BridgeZ", Vector3.new(11, 1.5, 128), CFrame.new(0, level2Y, 0), catwalkCol, Enum.Material.DiamondPlate)
	makePart(map, "CentralDeck", Vector3.new(26, 1.6, 26), CFrame.new(0, level2Y, 0), Color3.fromRGB(54, 68, 90), Enum.Material.Metal)

	-- Tiras neón celestes en los bordes de Nivel 2
	makePart(map, "NeonEdgeN", Vector3.new(130, 0.5, 0.5), CFrame.new(0, level2Y + 0.7, -64), cryoCyan, Enum.Material.Neon, 0, false)
	makePart(map, "NeonEdgeS", Vector3.new(130, 0.5, 0.5), CFrame.new(0, level2Y + 0.7, 64), cryoCyan, Enum.Material.Neon, 0, false)

	-- 4 rampas inclinadas para subir del Nivel 1 al Nivel 2
	local rampDefs = {
		{ pos = Vector3.new(-42, 10.5, -56), rot = CFrame.Angles(0, 0, math.rad(28)), size = Vector3.new(42, 1.5, 10) },
		{ pos = Vector3.new(42, 10.5, 56), rot = CFrame.Angles(0, 0, math.rad(-28)), size = Vector3.new(42, 1.5, 10) },
		{ pos = Vector3.new(-56, 10.5, 42), rot = CFrame.Angles(math.rad(-28), 0, 0), size = Vector3.new(10, 1.5, 42) },
		{ pos = Vector3.new(56, 10.5, -42), rot = CFrame.Angles(math.rad(28), 0, 0), size = Vector3.new(10, 1.5, 42) },
	}
	for i, r in rampDefs do
		makePart(map, "CryoRamp_" .. tostring(i), r.size, CFrame.new(r.pos) * r.rot, Color3.fromRGB(58, 72, 96), Enum.Material.DiamondPlate)
	end

	-- Pilares paralelos de wall-jumping (separados 12 studs) para escalar al Nivel 2 con manos
	local chimneyPairs = {
		{ Vector3.new(-32, 18, -26), Vector3.new(-20, 18, -26) },
		{ Vector3.new(32, 18, -26), Vector3.new(20, 18, -26) },
		{ Vector3.new(-32, 18, 26), Vector3.new(-20, 18, 26) },
		{ Vector3.new(32, 18, 26), Vector3.new(20, 18, 26) },
	}
	for i, pair in chimneyPairs do
		makePart(map, ("CryoPillar_%dA"):format(i), Vector3.new(4.2, 35, 4.2), CFrame.new(pair[1]), wallMetal, Enum.Material.Metal)
		makePart(map, ("CryoPillar_%dB"):format(i), Vector3.new(4.2, 35, 4.2), CFrame.new(pair[2]), wallMetal, Enum.Material.Metal)
	end

	-- 8 cilindros criogénicos neón celeste (4 en nivel inferior y 4 en nivel superior)
	local cryoSpots = {
		Vector3.new(-36, 9, -36), Vector3.new(36, 9, -36),
		Vector3.new(-36, 9, 36), Vector3.new(36, 9, 36),
		Vector3.new(-72, 28, -72), Vector3.new(72, 28, -72),
		Vector3.new(-72, 28, 72), Vector3.new(72, 28, 72),
	}
	for i, spot in cryoSpots do
		local glassTube = makePart(map, "CryoTube_" .. tostring(i), Vector3.new(14, 7.5, 7.5), CFrame.new(spot) * CFrame.Angles(0, 0, math.rad(90)), Color3.fromRGB(145, 235, 255), Enum.Material.Glass, 0.55)
		glassTube.Shape = Enum.PartType.Cylinder

		local core = makePart(map, "CryoCore_" .. tostring(i), Vector3.new(12.5, 3.6, 3.6), CFrame.new(spot) * CFrame.Angles(0, 0, math.rad(90)), cryoCyan, Enum.Material.Neon, 0.1, false)
		core.Shape = Enum.PartType.Cylinder

		local cryoLight = Instance.new("PointLight")
		cryoLight.Color = cryoCyan
		cryoLight.Brightness = 1.8
		cryoLight.Range = 42
		cryoLight.Shadows = false
		cryoLight.Parent = core
	end

	-- Muros parciales de cobertura en Nivel 1
	for i, pos in { Vector3.new(-52, 6, 0), Vector3.new(52, 6, 0), Vector3.new(0, 6, -52), Vector3.new(0, 6, 52) } do
		makePart(map, "LabCover_" .. tostring(i), Vector3.new(16, 10, 4), CFrame.new(pos), wallMetal, Enum.Material.Metal)
	end

	-- Luces industriales de techo
	for _, gx in { -55, 0, 55 } do
		for _, gz in { -55, 0, 55 } do
			addCeilingLight(map, Vector3.new(gx, MAP_HEIGHT - 1.3, gz), Color3.fromRGB(165, 220, 255), 1.4, 58, Vector3.new(8, 0.35, 3))
		end
	end

	-- Spawns (Nivel 1 y Nivel 2)
	makeMarker(monsterSpawn, "MonsterSpawn_1", Vector3.new(0, 4, 0))

	local survPoints = {
		Vector3.new(-74, 4, -74), Vector3.new(74, 4, -74),
		Vector3.new(-74, 4, 74), Vector3.new(74, 4, 74),
		Vector3.new(-72, 24, -40), Vector3.new(72, 24, 40),
		Vector3.new(-40, 24, 72), Vector3.new(40, 24, -72),
	}
	for i, pt in survPoints do
		makeMarker(survivorSpawns, "SurvivorSpawn_" .. tostring(i), pt)
	end

	local bananaPoints = {
		-- Nivel 1
		Vector3.new(-62, 1.5, -24), Vector3.new(62, 1.5, 24),
		Vector3.new(-24, 1.5, 62), Vector3.new(24, 1.5, -62),
		Vector3.new(-74, 1.5, 0), Vector3.new(74, 1.5, 0),
		Vector3.new(0, 1.5, -74), Vector3.new(0, 1.5, 74),
		Vector3.new(-26, 1.5, -14), Vector3.new(26, 1.5, 14),
		Vector3.new(-26, 1.5, 14), Vector3.new(26, 1.5, -14),
		-- Nivel 2 (pasarelas y puente central)
		Vector3.new(0, 21.5, 0),
		Vector3.new(-72, 21.5, -20), Vector3.new(-72, 21.5, 20),
		Vector3.new(72, 21.5, -20), Vector3.new(72, 21.5, 20),
		Vector3.new(-20, 21.5, -72), Vector3.new(20, 21.5, -72),
		Vector3.new(-20, 21.5, 72), Vector3.new(20, 21.5, 72),
		Vector3.new(-34, 21.5, 0), Vector3.new(34, 21.5, 0),
	}
	for i, pt in bananaPoints do
		makeMarker(bananaSpawns, "BananaSpawn_" .. tostring(i), pt)
	end

	return map
end

--------------------------------------------------------------------------------
-- Carga y descarga de Mapas + consulta de spawns
--------------------------------------------------------------------------------
local function collectPositions(folder: Instance?): { Vector3 }
	local positions: { Vector3 } = {}
	if not folder then
		return positions
	end
	for _, child in folder:GetDescendants() do
		if child:IsA("BasePart") then
			table.insert(positions, child.Position)
		end
	end
	return positions
end

local function unloadMapInternal(): boolean
	local existing = workspace:FindFirstChild("ActiveMap")
	if existing then
		existing:Destroy()
	end
	applyLightingConfig(GameConfig.LOBBY_LIGHTING)
	return true
end

local function loadMapInternal(mapId: string): Model?
	local resolvedId = if GameConfig.GetMapConfig(mapId) ~= nil then mapId else GameConfig.DEFAULT_MAP_ID
	local mapCfg = GameConfig.GetMapConfig(resolvedId)

	-- Limpiar cualquier mapa activo previo
	local prev = workspace:FindFirstChild("ActiveMap")
	if prev then
		prev:Destroy()
	end

	-- 1) Si el creador puso un mapa manual en ServerStorage.Maps[resolvedId], clonarlo
	local customMaps = ServerStorage:FindFirstChild("Maps")
	local customTemplate = if customMaps then customMaps:FindFirstChild(resolvedId) else nil
	local activeMap: Model

	if customTemplate and customTemplate:IsA("Model") then
		local cloned = customTemplate:Clone()
		cloned.Name = "ActiveMap"
		cloned:SetAttribute("MapId", resolvedId)
		cloned.Parent = workspace
		activeMap = cloned
	else
		-- 2) Generación procedural limpia para Gorilla Tag
		if resolvedId == "BodegaBackrooms" then
			activeMap = buildBodegaBackroomsMap()
		elseif resolvedId == "CryoLab" then
			activeMap = buildCryoLabMap()
		else
			activeMap = buildBackroomsMap()
		end
		activeMap.Parent = workspace
	end

	if mapCfg then
		applyLightingConfig(mapCfg.Lighting)
	end

	return activeMap
end

local function getLobbySpawnsInternal(): { Vector3 }
	local lobby = ensureLobby()
	local spawns = collectPositions(lobby:FindFirstChild("LobbySpawns"))
	if #spawns == 0 then
		table.insert(spawns, LOBBY_CENTER + Vector3.new(0, 4, 0))
	end
	return spawns
end

local function getActiveMapSpawnsInternal(): { Survivors: { Vector3 }, Monsters: { Vector3 }, Bananas: { Vector3 } }
	local activeMap = workspace:FindFirstChild("ActiveMap")
	if not activeMap then
		return { Survivors = {}, Monsters = {}, Bananas = {} }
	end
	return {
		Survivors = collectPositions(activeMap:FindFirstChild("SurvivorSpawns")),
		Monsters = collectPositions(activeMap:FindFirstChild("MonsterSpawn")),
		Bananas = collectPositions(activeMap:FindFirstChild("BananaSpawns")),
	}
end

--------------------------------------------------------------------------------
-- Inicialización del Lobby y exposición de ServerStorage.MapHooks
--------------------------------------------------------------------------------
ensureLobby()
applyLightingConfig(GameConfig.LOBBY_LIGHTING)

do
	local existingFolder = ServerStorage:FindFirstChild("MapHooks")
	local hooksFolder: Folder
	if existingFolder and existingFolder:IsA("Folder") then
		hooksFolder = existingFolder
	else
		local folder = Instance.new("Folder")
		folder.Name = "MapHooks"
		folder.Parent = ServerStorage
		hooksFolder = folder
	end

	local function registerHook(name: string, callback: (...any) -> ...any)
		local existing = hooksFolder:FindFirstChild(name)
		if existing then
			existing:Destroy()
		end
		local fn = Instance.new("BindableFunction")
		fn.Name = name
		fn.OnInvoke = callback
		fn.Parent = hooksFolder
	end

	registerHook("LoadMap", loadMapInternal)
	registerHook("UnloadMap", unloadMapInternal)
	registerHook("GetLobbySpawns", getLobbySpawnsInternal)
	registerHook("GetActiveMapSpawns", getActiveMapSpawnsInternal)
end
