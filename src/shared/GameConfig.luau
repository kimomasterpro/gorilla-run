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

local ROLES: { [string]: RoleConfig } = {
	-- Sobreviviente base: depende del sigilo y el movimiento de gorila para escapar
	Survivor = table.freeze({
		DisplayName = "Sobreviviente",
		SpeedMultiplier = 1.0,
		Scale = 1.0,
		MaxHealth = 100,
		Color = Color3.fromRGB(80, 200, 255),
	}),

	-- Infectado Menor (modo Infection): más rápido que un sobreviviente, pero frágil
	Minion = table.freeze({
		DisplayName = "Infectado",
		SpeedMultiplier = 1.08,
		Scale = 0.95,
		MaxHealth = 25,
		TagReward = 5,
		RespawnDelay = 6,
		Color = Color3.fromRGB(165, 225, 70),
	}),

	-- Monstruo Principal elegido al inicio de la ronda
	Monster = table.freeze({
		DisplayName = "Monstruo",
		SpeedMultiplier = 1.18,
		Scale = 1.15,
		MaxHealth = 100,
		TagReward = 15,
		Color = Color3.fromRGB(255, 75, 75),
	}),

	-- Monstruo Alfa (preparado para pase/dev product de 10 R$)
	ApexMonster = table.freeze({
		DisplayName = "Monstruo Alfa",
		SpeedMultiplier = 1.25,
		Scale = 1.30,
		MaxHealth = 125,
		TagReward = 25,
		Color = Color3.fromRGB(205, 55, 255),
	}),
}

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
	INTERMISSION_TIME = 10,   -- Espera en lobby entre rondas
	HIDE_TIME = 10,           -- Tiempo para esconderse (Monstruo congelado)
	INITIAL_VISION_TIME = 5,  -- Visión absoluta inicial al empezar la caza
	ROUND_TIME = 120,         -- Duración máxima de la fase Playing
	POST_ROUND_TIME = 6,      -- Resumen y entrega de recompensas al terminar
	INFECTION_FREEZE_TIME = 2.0, -- Congelamiento breve al convertirse en Minion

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
	-- Arma Congeladora (Sobrevivientes en Playing)
	----------------------------------------------------------------------------
	FREEZE_GUN_AMMO = 3,                     -- Tiros disponibles por ronda por sobreviviente
	FREEZE_GUN_COOLDOWN = 1.5,               -- Enfriamiento (s) entre disparos
	FREEZE_GUN_RANGE = 85,                   -- Alcance máximo (studs) del rayo congelador
	FREEZE_GUN_DAMAGE = 25,                  -- Daño por tiro (4 = Monstruo, 5 = Alfa, 1 = Minion)
	FREEZE_GUN_STUN_DURATION = 3,            -- Segundos de congelamiento al Monstruo / Alfa
	FREEZE_GUN_HIT_RADIUS = 3.5,             -- Radio tolerante del Spherecast en servidor
	FREEZE_GUN_MINION_KILL_REWARD = 10,      -- Bananas al tirador por derribar un Infectado Menor
	FREEZE_GUN_INFECTION_BOSS_REWARD = 30,   -- Bananas al tirador por derribar al Boss en Infección
	MONSTER_DEFEAT_BONUS = 40,               -- Bananas extra a sobrevivientes al derrotar al Monstruo en Survival
	INFECTION_BOSS_RESPAWN_DELAY = 10,       -- Segundos de respawn del Boss derrotado en modo Infección

	----------------------------------------------------------------------------
	-- Monetización (Developer Products de 10 Robux)
	----------------------------------------------------------------------------
	REVIVE_PRODUCT_ID = 0,          -- Placeholder para el Developer Product ID real de Revivir (10 R$)
	APEX_UPGRADE_PRODUCT_ID = 0,    -- Placeholder para el Developer Product ID real de Monstruo Alfa (10 R$)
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

return table.freeze(GameConfig)
