--!strict
--[[
	GameConfig.luau
	Configuración centralizada del Bloque 1 (rondas, roles, combate, sigilo y recompensas).
	Rojo: src/shared/GameConfig.luau -> ReplicatedStorage.Shared.GameConfig
]]

export type RoleName = "Survivor" | "Minion" | "Monster" | "ApexMonster"
export type GameMode = "Survival" | "Infection"
export type RoundPhase = "Waiting" | "Intermission" | "Hiding" | "Playing" | "PostRound"

export type RoleConfig = {
	DisplayName: string,
	SpeedMultiplier: number,
	Scale: number,
	MaxHealth: number,
	TagReward: number?,
	RespawnDelay: number?,
	Color: Color3,
}

export type FinisherConfig = {
	Id: string,
	Name: string,
	Price: number,
	Description: string,
	AccentColor: Color3,
	AnimationId: string,
}

export type EquipmentConfig = {
	Id: string,
	Name: string,
	Price: number,
	Description: string,
	AccentColor: Color3,
	MaxTotalAmmo: number?,
	MaxPerRound: number?,
}

export type MapLightingConfig = {
	Brightness: number,
	Ambient: Color3,
	OutdoorAmbient: Color3,
	FogStart: number,
	FogEnd: number,
	FogColor: Color3,
}

export type MapConfig = {
	Id: string,
	Name: string,
	ShortName: string,
	Description: string,
	Badge: string?,
	AccentColor: Color3,
	Lighting: MapLightingConfig,
}

local ROLES: { [string]: RoleConfig } = {
	-- Sobreviviente base: depende del sigilo y el movimiento de gorila para escapar
	Survivor = table.freeze({
		DisplayName = "Sobreviviente",
		SpeedMultiplier = 1.0,
		Scale = 1.0,
		MaxHealth = 100,
		Color = Color3.fromRGB(80, 200, 255),
	}),

	-- Infectado Menor (modo Infection): más rápido que un sobreviviente, 1 tiro para derribar
	Minion = table.freeze({
		DisplayName = "Infectado",
		SpeedMultiplier = 1.08,
		Scale = 0.95,
		MaxHealth = 10,
		TagReward = 5,
		RespawnDelay = 6,
		Color = Color3.fromRGB(165, 225, 70),
	}),

	-- Monstruo Principal elegido al inicio de la ronda (10 tiros para derribar)
	Monster = table.freeze({
		DisplayName = "Monstruo",
		SpeedMultiplier = 1.18,
		Scale = 1.15,
		MaxHealth = 100,
		TagReward = 15,
		Color = Color3.fromRGB(255, 75, 75),
	}),

	-- Monstruo Alfa (10 R$ en Infección; 13 tiros para derribar)
	ApexMonster = table.freeze({
		DisplayName = "Monstruo Alfa",
		SpeedMultiplier = 1.25,
		Scale = 1.30,
		MaxHealth = 130,
		TagReward = 25,
		Color = Color3.fromRGB(205, 55, 255),
	}),
}

-- Catálogo ordenado de Finishers para eliminaciones en modo Supervivencia
local FINISHERS_LIST: { FinisherConfig } = {
	table.freeze({
		Id = "Blocks",
		Name = "Desarme de Bloques",
		Price = 0,
		Description = "Estalla al objetivo en bloques coloridos rebotando con chispas.",
		AccentColor = Color3.fromRGB(90, 220, 255),
		AnimationId = "",
	}),
	table.freeze({
		Id = "Plasma",
		Name = "Explosión de Plasma",
		Price = 150,
		Description = "Onda expansiva morada neón con partículas energéticas brillantes.",
		AccentColor = Color3.fromRGB(195, 75, 255),
		AnimationId = "",
	}),
	table.freeze({
		Id = "Lightning",
		Name = "Rayo Eléctrico",
		Price = 300,
		Description = "Un rayo azul-blanco cae desde el cielo con destello y chispas.",
		AccentColor = Color3.fromRGB(120, 215, 255),
		AnimationId = "",
	}),
	table.freeze({
		Id = "BlackHole",
		Name = "Agujero Negro",
		Price = 500,
		Description = "Vórtice oscuro con aro violeta que absorbe energía y colapsa.",
		AccentColor = Color3.fromRGB(145, 65, 235),
		AnimationId = "",
	}),
	table.freeze({
		Id = "BananaRain",
		Name = "Lluvia de Bananas",
		Price = 750,
		Description = "Explosión dorada con bananas giratorias lloviendo por la zona.",
		AccentColor = Color3.fromRGB(255, 215, 65),
		AnimationId = "",
	}),
}

local FINISHERS_BY_ID: { [string]: FinisherConfig } = {}
for _, finisher in FINISHERS_LIST do
	FINISHERS_BY_ID[finisher.Id] = finisher
end

-- Catálogo ordenado de Equipamiento Táctico de Ronda (consumibles por partida)
local EQUIPMENT_LIST: { EquipmentConfig } = {
	table.freeze({
		Id = "ExtraAmmo",
		Name = "Bala de Hielo Extra",
		Price = 25,
		MaxTotalAmmo = 4,
		Description = "Añade +1 disparo al Arma Congeladora (máx. 4).",
		AccentColor = Color3.fromRGB(95, 225, 255),
	}),
	table.freeze({
		Id = "NightVision",
		Name = "Gafas de Visión Nocturna",
		Price = 40,
		MaxPerRound = 1,
		Description = "Actívalas con [N] o botón táctil para ver claro durante el apagón EMP.",
		AccentColor = Color3.fromRGB(72, 235, 130),
	}),
	table.freeze({
		Id = "EMPInhibitor",
		Name = "Inhibidor de Señal PEM",
		Price = 50,
		MaxPerRound = 1,
		Description = "Pasivo: protege tu minimapa de la estática y te oculta de la visión EMP del Monstruo.",
		AccentColor = Color3.fromRGB(165, 130, 255),
	}),
}

local EQUIPMENT_BY_ID: { [string]: EquipmentConfig } = {}
for _, eq in EQUIPMENT_LIST do
	EQUIPMENT_BY_ID[eq.Id] = eq
end

-- Iluminación base del Lobby físico
local LOBBY_LIGHTING: MapLightingConfig = table.freeze({
	Brightness = 2.0,
	Ambient = Color3.fromRGB(95, 105, 125),
	OutdoorAmbient = Color3.fromRGB(115, 125, 145),
	FogStart = 120,
	FogEnd = 420,
	FogColor = Color3.fromRGB(28, 34, 48),
})

-- Catálogo ordenado de Mapas jugables a votación en Intermisión (Bloque 6)
local MAPS_LIST: { MapConfig } = {
	table.freeze({
		Id = "Backrooms",
		Name = "Backrooms (Nivel 0)",
		ShortName = "Backrooms",
		Description = "Laberinto amarillo infinito con columnas y vigas altas para rebotar.",
		AccentColor = Color3.fromRGB(235, 210, 95),
		Lighting = table.freeze({
			Brightness = 1.45,
			Ambient = Color3.fromRGB(115, 108, 74),
			OutdoorAmbient = Color3.fromRGB(110, 102, 68),
			FogStart = 28,
			FogEnd = 165,
			FogColor = Color3.fromRGB(130, 122, 82),
		}),
	}),
	table.freeze({
		Id = "BodegaBackrooms",
		Name = "Backroom Bodega Aurrerá",
		ShortName = "Bodega Aurrerá",
		Description = "Anaqueles escalables, pasillos fríos y la legendaria Sala de Prichos.",
		Badge = "★ Sala de Prichos",
		AccentColor = Color3.fromRGB(45, 210, 105),
		Lighting = table.freeze({
			Brightness = 1.75,
			Ambient = Color3.fromRGB(118, 130, 136),
			OutdoorAmbient = Color3.fromRGB(122, 136, 142),
			FogStart = 40,
			FogEnd = 195,
			FogColor = Color3.fromRGB(142, 156, 164),
		}),
	}),
	table.freeze({
		Id = "CryoLab",
		Name = "Laboratorio Criogénico",
		ShortName = "Lab. Criogénico",
		Description = "Instalación industrial de 2 niveles con pasarelas y cilindros criogénicos.",
		AccentColor = Color3.fromRGB(75, 200, 255),
		Lighting = table.freeze({
			Brightness = 1.2,
			Ambient = Color3.fromRGB(48, 72, 104),
			OutdoorAmbient = Color3.fromRGB(42, 66, 98),
			FogStart = 25,
			FogEnd = 155,
			FogColor = Color3.fromRGB(24, 42, 68),
		}),
	}),
}

local MAPS_BY_ID: { [string]: MapConfig } = {}
for _, mapCfg in MAPS_LIST do
	MAPS_BY_ID[mapCfg.Id] = mapCfg
end

local GAME_MODES: { GameMode } = { "Survival", "Infection" }

local GameConfig = {
	----------------------------------------------------------------------------
	-- Pruebas y jugadores mínimos
	----------------------------------------------------------------------------
	-- Permite probar el ciclo completo de rondas estando solo en Roblox Studio.
	-- Si solo hay 1 jugador, entra como Monstruo Principal tras la intermisión
	-- para probar HUD, congelamiento inicial y visión global.
	SOLO_TEST_MODE = true,

	-- Mínimo de jugadores para iniciar rondas en producción (cuando SOLO_TEST_MODE = false)
	MIN_PLAYERS = 2,

	----------------------------------------------------------------------------
	-- Modos de juego (alternan automáticamente en cada ronda)
	----------------------------------------------------------------------------
	DEFAULT_MODE = "Survival" :: GameMode,
	GAME_MODES = table.freeze(GAME_MODES),

	----------------------------------------------------------------------------
	-- Tiempos del ciclo de ronda (en segundos)
	----------------------------------------------------------------------------
	INTERMISSION_TIME = 25,             -- Espera en lobby para votación y tienda
	INTERMISSION_TIME_SOLO = 10,        -- Intermisión rápida cuando SOLO_TEST_MODE está activo en solitario
	INTERMISSION_FAST_FORWARD_TIME = 5, -- Reduce el reloj a 5 s si todos votaron y nadie está en la tienda
	HIDE_TIME = 10,                     -- Tiempo para esconderse (Monstruo congelado)
	INITIAL_VISION_TIME = 5,            -- Visión absoluta inicial al empezar la caza
	ROUND_TIME = 120,                   -- Duración máxima de la fase Playing
	POST_ROUND_TIME = 6,                -- Resumen y entrega de recompensas al terminar
	INFECTION_FREEZE_TIME = 2.0,        -- Congelamiento breve al convertirse en Minion

	----------------------------------------------------------------------------
	-- Roles y estadísticas por bando
	----------------------------------------------------------------------------
	ROLES = table.freeze(ROLES),

	----------------------------------------------------------------------------
	-- Combate, captura y sigilo (radio de escucha)
	----------------------------------------------------------------------------
	CATCH_DISTANCE = 6.5,        -- Distancia máxima (studs) para capturar en servidor
	CATCH_COOLDOWN = 0.8,        -- Enfriamiento (s) por atacante entre capturas
	HEARING_RADIUS = 80,         -- Radio (studs) en el que el monstruo detecta ruido
	NOISE_SPEED_THRESHOLD = 16,  -- Velocidad (studs/s) bajo la cual el sobreviviente va en sigilo
	NOISE_LINGER_TIME = 1.5,     -- Tiempo (s) que persiste la silueta de ruido

	----------------------------------------------------------------------------
	-- Recompensas en Bananas
	----------------------------------------------------------------------------
	WIN_SURVIVOR_REWARD = 50,
	WIN_MONSTER_REWARD = 30,

	----------------------------------------------------------------------------
	-- Pulso EMP (habilidad principal de Monster y ApexMonster)
	----------------------------------------------------------------------------
	EMP_MAX_ENERGY = 100,           -- Energía máxima requerida para disparar el Pulso EMP
	EMP_PASSIVE_RATE = 2.5,         -- Recarga pasiva por segundo durante Playing (~40 s en llenar)
	EMP_CATCH_BONUS = 25,           -- Energía extra otorgada al cazar a un sobreviviente
	EMP_BLACKOUT_DURATION = 10,     -- Segundos de apagón global (luces y niebla en servidor)
	EMP_MINIMAP_JAM_DURATION = 5,   -- Segundos de interferencia/estática en el minimapa
	EMP_VISION_DURATION = 4,        -- Segundos de visión absoluta roja para el Monstruo
	-- Si SOLO_TEST_MODE está activo, el Monstruo empieza con 100 de energía para probar el EMP al instante
	EMP_START_FULL_IN_SOLO = true,

	----------------------------------------------------------------------------
	-- Fantasmas de Apoyo (habilidades de soporte en modo Survival)
	----------------------------------------------------------------------------
	GHOST_PING_COOLDOWN = 15,       -- Enfriamiento (s) para marcar al Monstruo en el minimapa
	GHOST_PING_RANGE = 50,          -- Distancia máxima (studs) desde el fantasma al Monstruo
	GHOST_PING_DURATION = 3.5,      -- Duración (s) del marcador rojo pulsante en el minimapa

	GHOST_LIGHT_COOLDOWN = 20,      -- Enfriamiento (s) para invocar la orbe de luz
	GHOST_LIGHT_DURATION = 8,       -- Duración (s) de la orbe luminosa anti-apagón
	GHOST_LIGHT_RANGE = 45,         -- Alcance (studs) del PointLight de la orbe de apoyo

	----------------------------------------------------------------------------
	-- Minimapa (Sobrevivientes y Fantasmas)
	----------------------------------------------------------------------------
	MINIMAP_RANGE = 110,            -- Radio (studs) visible alrededor del jugador local

	----------------------------------------------------------------------------
	-- Arma Congeladora (Sobrevivientes en Playing - Rebalanceado Bloque 4)
	----------------------------------------------------------------------------
	FREEZE_GUN_AMMO = 1,                     -- Todos arrancan con 1 bala por ronda
	REVIVE_AMMO = 1,                         -- Balas otorgadas al revivir
	FREEZE_GUN_COOLDOWN = 1.5,               -- Enfriamiento (s) entre disparos
	FREEZE_GUN_RANGE = 85,                   -- Alcance máximo (studs) del rayo congelador
	FREEZE_GUN_DAMAGE = 10,                  -- Daño por tiro (10 = Monstruo, 13 = Alfa, 1 = Minion)
	FREEZE_GUN_STUN_DURATION = 2,            -- Segundos de congelamiento al Monstruo / Alfa
	FREEZE_GUN_HIT_RADIUS = 3.5,             -- Radio tolerante del Spherecast en servidor
	FREEZE_GUN_MINION_KILL_REWARD = 10,      -- Bananas al tirador por derribar un Infectado Menor
	FREEZE_GUN_INFECTION_BOSS_REWARD = 30,   -- Bananas al tirador por derribar al Boss en Infección
	MONSTER_DEFEAT_BONUS = 40,               -- Bananas extra a sobrevivientes al derrotar al Monstruo en Survival
	INFECTION_BOSS_RESPAWN_DELAY = 10,       -- Segundos de respawn del Boss derrotado en modo Infección

	----------------------------------------------------------------------------
	-- Tienda de Finishers y Equipamiento Táctico de Ronda
	----------------------------------------------------------------------------
	DEFAULT_FINISHER_ID = "Blocks",
	FINISHERS = table.freeze(FINISHERS_LIST),
	EQUIPMENT = table.freeze(EQUIPMENT_LIST),

	----------------------------------------------------------------------------
	-- Mapas jugables y Lobby físico (Bloque 6)
	----------------------------------------------------------------------------
	DEFAULT_MAP_ID = "Backrooms",
	LOBBY_LIGHTING = LOBBY_LIGHTING,
	MAPS = table.freeze(MAPS_LIST),

	----------------------------------------------------------------------------
	-- Mecánicas especiales de la Sala de Prichos (BodegaBackrooms)
	----------------------------------------------------------------------------
	PRICHOS = table.freeze({
		POZOLE_SPEED_MULTIPLIER = 1.28,       -- Impulso de velocidad al comer Pozole de Lavadero
		POZOLE_SPEED_DURATION = 10,           -- Duración (s) del boost de velocidad
		POZOLE_ARMOR_SHIELD_ON_BREAK = 2.5,   -- Segundos de escudo tras absorber 1 golpe con armadura de pozole
		BABY_THROW_RANGE = 75,                -- Alcance máximo (studs) al lanzar al bebé
		BABY_THROW_SPEED = 110,               -- Velocidad visual (studs/s) del proyectil
		BABY_HIT_RADIUS = 4.5,                -- Radio tolerante del Spherecast en servidor
		BABY_STUN_DURATION = 2.5,             -- Segundos de congelamiento al Monstruo impactado
		BABY_POOP_SPLAT_DURATION = 6,         -- Segundos de manchas cafés y desenfoque en la cámara del Monstruo
	}),

	----------------------------------------------------------------------------
	-- Bananas coleccionables en el mapa (Bloque 5)
	----------------------------------------------------------------------------
	MAP_BANANA_MAX_COUNT = 16,         -- Máximo simultáneo en el mapa
	MAP_BANANA_VALUE = 10,             -- Bananas por recolección normal
	MAP_GOLDEN_BANANA_CHANCE = 0.15,   -- 15% de probabilidad de Banana Dorada
	MAP_GOLDEN_BANANA_VALUE = 25,      -- Bananas otorgadas por Banana Dorada
	MAP_BANANA_RESPAWN_TIME = 30,      -- Segundos para reaparecer tras ser recogida
	MAP_BANANA_PICKUP_RADIUS = 5.5,    -- Radio autoritativo de recolección (studs)
	MAP_BANANA_AUTO_SPAWN_RADIUS = 110,-- Radio de fallback automático si no existe Workspace.BananaSpawns

	----------------------------------------------------------------------------
	-- Monetización (Developer Products de 10 R$ y 29 R$)
	----------------------------------------------------------------------------
	REVIVE_PRODUCT_ID = 0,          -- Placeholder para Developer Product ID real de Revivir (10 R$)
	APEX_UPGRADE_PRODUCT_ID = 0,    -- Placeholder para Developer Product ID real de Monstruo Alfa (10 R$)
	NEXT_MONSTER_PRODUCT_ID = 0,    -- Placeholder para Developer Product ID real de Ser Monstruo (29 R$)
	OFFER_DISPLAY_TIME = 7,         -- Segundos que la tarjeta de oferta permanece visible
	REVIVE_SHIELD_DURATION = 3,     -- Segundos de inmunidad (escudo) tras revivir
	REVIVE_MIN_TIME_LEFT = 10,      -- No ofrecer Revivir si queda menos de este tiempo
	APEX_MIN_TIME_LEFT = 15,        -- No ofrecer Evolución Alfa si queda menos de este tiempo
	-- SOLO activo en Roblox Studio (RunService:IsStudio()): permite probar compras gratis;
	-- en juego publicado siempre exige MarketplaceService.
	DEV_TEST_FREE_PURCHASES = true,
}

-- Devuelve true si el rol pertenece al bando de los monstruos
function GameConfig.IsMonsterRole(role: string?): boolean
	return role == "Monster" or role == "ApexMonster" or role == "Minion"
end

-- Devuelve true si el rol puede acumular y activar el Pulso EMP (Monstruo Principal o Alfa)
function GameConfig.CanUseEMP(role: string?): boolean
	return role == "Monster" or role == "ApexMonster"
end

-- Alterna automáticamente entre los modos soportados ("Survival" <-> "Infection")
function GameConfig.GetNextMode(currentMode: string): GameMode
	if currentMode == "Survival" then
		return "Infection"
	end
	return "Survival"
end

-- Obtiene la configuración de un rol de forma segura
function GameConfig.GetRoleConfig(role: string?): RoleConfig?
	if typeof(role) ~= "string" then
		return nil
	end
	return ROLES[role]
end

-- Obtiene la configuración de un Finisher por su Id
function GameConfig.GetFinisherConfig(finisherId: string?): FinisherConfig?
	if typeof(finisherId) ~= "string" then
		return nil
	end
	return FINISHERS_BY_ID[finisherId]
end

-- Obtiene la configuración de un Equipamiento Táctico por su Id
function GameConfig.GetEquipmentConfig(itemId: string?): EquipmentConfig?
	if typeof(itemId) ~= "string" then
		return nil
	end
	return EQUIPMENT_BY_ID[itemId]
end

-- Obtiene la configuración de un Mapa por su Id
function GameConfig.GetMapConfig(mapId: string?): MapConfig?
	if typeof(mapId) ~= "string" then
		return nil
	end
	return MAPS_BY_ID[mapId]
end

return table.freeze(GameConfig)
