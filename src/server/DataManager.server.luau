--!strict
--[[
	DataManager.server.luau
	Persistencia autoritativa con DataStoreService y fallback elegante en memoria (Bloque 4).

	Responsabilidades:
	- DataStore "GorillaRun_PlayerData_v1" envuelto en pcall seguro.
	- Estructura por jugador: { Bananas, Cazas, OwnedFinishers, EquippedFinisher }.
	- Sincroniza leaderstats (Bananas, Cazas) y atributos en Player (EquippedFinisher, OwnedFinishersJSON).
	- Guardado al salir, auto-guardado cada 90 s y protección con BindToClose.
	- Expone ServerStorage.DataHooks (BindableFunctions): AddBananas, SpendBananas,
	  AddCatch, GetProfile, UnlockFinisher, EquipFinisher.

	Rojo: src/server/DataManager.server.luau -> ServerScriptService.Server.DataManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Tipos y configuración del DataStore
--------------------------------------------------------------------------------
export type PlayerProfile = {
	Bananas: number,
	Cazas: number,
	OwnedFinishers: { [string]: boolean },
	EquippedFinisher: string,
}

local DATASTORE_NAME = "GorillaRun_PlayerData_v1"
local KEY_PREFIX = "Player_"
local AUTOSAVE_INTERVAL = 90

local dataStore: GlobalDataStore? = nil
local dataStoreAvailable = false
local warnedFallback = false

do
	local ok, storeOrErr = pcall(function()
		return DataStoreService:GetDataStore(DATASTORE_NAME)
	end)
	if ok and storeOrErr then
		dataStore = storeOrErr :: GlobalDataStore
		dataStoreAvailable = true
	else
		warn(
			"[DataManager] No se pudo inicializar DataStoreService (usando fallback en memoria): "
				.. tostring(storeOrErr)
		)
		warnedFallback = true
	end
end

--------------------------------------------------------------------------------
-- Estado en memoria
--------------------------------------------------------------------------------
local profiles: { [Player]: PlayerProfile } = {}
local loadedFromStore: { [Player]: boolean } = {}
local dirtyProfiles: { [Player]: boolean } = {}

local function createDefaultProfile(): PlayerProfile
	return {
		Bananas = 0,
		Cazas = 0,
		OwnedFinishers = {
			[GameConfig.DEFAULT_FINISHER_ID] = true,
		},
		EquippedFinisher = GameConfig.DEFAULT_FINISHER_ID,
	}
end

local function sanitizeProfile(raw: any): PlayerProfile
	local profile = createDefaultProfile()
	if typeof(raw) ~= "table" then
		return profile
	end

	if typeof(raw.Bananas) == "number" and raw.Bananas == raw.Bananas then
		profile.Bananas = math.max(0, math.floor(raw.Bananas))
	end

	if typeof(raw.Cazas) == "number" and raw.Cazas == raw.Cazas then
		profile.Cazas = math.max(0, math.floor(raw.Cazas))
	end

	if typeof(raw.OwnedFinishers) == "table" then
		for finisherId, owned in raw.OwnedFinishers do
			if typeof(finisherId) == "string" and owned == true and GameConfig.GetFinisherConfig(finisherId) ~= nil then
				profile.OwnedFinishers[finisherId] = true
			end
		end
	end
	profile.OwnedFinishers[GameConfig.DEFAULT_FINISHER_ID] = true

	if typeof(raw.EquippedFinisher) == "string"
		and profile.OwnedFinishers[raw.EquippedFinisher] == true
		and GameConfig.GetFinisherConfig(raw.EquippedFinisher) ~= nil
	then
		profile.EquippedFinisher = raw.EquippedFinisher
	else
		profile.EquippedFinisher = GameConfig.DEFAULT_FINISHER_ID
	end

	return profile
end

--------------------------------------------------------------------------------
-- Sincronización con leaderstats y atributos del Player
--------------------------------------------------------------------------------
local function ensureLeaderstats(player: Player): (IntValue, IntValue)
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats or not leaderstats:IsA("Folder") then
		local folder = Instance.new("Folder")
		folder.Name = "leaderstats"
		folder.Parent = player
		leaderstats = folder
	end

	local bananas = leaderstats:FindFirstChild("Bananas")
	if not bananas or not bananas:IsA("IntValue") then
		local val = Instance.new("IntValue")
		val.Name = "Bananas"
		val.Value = 0
		val.Parent = leaderstats
		bananas = val
	end

	local cazas = leaderstats:FindFirstChild("Cazas")
	if not cazas or not cazas:IsA("IntValue") then
		local val = Instance.new("IntValue")
		val.Name = "Cazas"
		val.Value = 0
		val.Parent = leaderstats
		cazas = val
	end

	return bananas :: IntValue, cazas :: IntValue
end

local function replicateProfile(player: Player, profile: PlayerProfile)
	if not player.Parent then
		return
	end
	local bananas, cazas = ensureLeaderstats(player)
	bananas.Value = profile.Bananas
	cazas.Value = profile.Cazas

	player:SetAttribute("EquippedFinisher", profile.EquippedFinisher)
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(profile.OwnedFinishers)
	end)
	if ok and typeof(encoded) == "string" then
		player:SetAttribute("OwnedFinishersJSON", encoded)
	end
end

local function getOrCreateProfile(player: Player): PlayerProfile
	local existing = profiles[player]
	if existing then
		return existing
	end
	local fresh = createDefaultProfile()
	profiles[player] = fresh
	replicateProfile(player, fresh)
	return fresh
end

--------------------------------------------------------------------------------
-- Carga y guardado en DataStoreService (con fallback seguro)
--------------------------------------------------------------------------------
local function getKey(player: Player): string
	return KEY_PREFIX .. tostring(player.UserId)
end

local function loadPlayerProfile(player: Player)
	local profile = getOrCreateProfile(player)
	if not dataStoreAvailable or not dataStore then
		loadedFromStore[player] = true
		return
	end

	local key = getKey(player)
	local ok, result = pcall(function()
		return (dataStore :: GlobalDataStore):GetAsync(key)
	end)

	if not player.Parent then
		return
	end

	if ok then
		local loaded = sanitizeProfile(result)
		-- Preservar ganancias que pudieran ocurrir durante la carga inicial
		loaded.Bananas += profile.Bananas
		loaded.Cazas += profile.Cazas
		for fid, owned in profile.OwnedFinishers do
			if owned then
				loaded.OwnedFinishers[fid] = true
			end
		end
		profiles[player] = loaded
		loadedFromStore[player] = true
		replicateProfile(player, loaded)
	else
		-- Fallback en memoria (muy común en Studio sin "Enable Studio Access to API Services")
		dataStoreAvailable = false
		loadedFromStore[player] = true
		if not warnedFallback then
			warnedFallback = true
			warn(
				"[DataManager] API Services de DataStore no disponibles en este entorno; "
					.. "usando persistencia en memoria sin interrumpir la partida. Detalle: "
					.. tostring(result)
			)
		end
	end
end

local function savePlayerProfile(player: Player, force: boolean?)
	local profile = profiles[player]
	if not profile then
		return
	end
	if not loadedFromStore[player] then
		return -- Nunca sobrescribir datos guardados si la carga inicial aún no completó
	end
	if not force and not dirtyProfiles[player] then
		return
	end
	if not dataStoreAvailable or not dataStore then
		dirtyProfiles[player] = false
		return
	end

	local snapshot: PlayerProfile = {
		Bananas = profile.Bananas,
		Cazas = profile.Cazas,
		OwnedFinishers = table.clone(profile.OwnedFinishers),
		EquippedFinisher = profile.EquippedFinisher,
	}

	local key = getKey(player)
	local ok, err = pcall(function()
		(dataStore :: GlobalDataStore):SetAsync(key, snapshot)
	end)
	if ok then
		dirtyProfiles[player] = false
	elseif not warnedFallback then
		warnedFallback = true
		warn("[DataManager] No se pudo guardar en DataStore (fallback en memoria activo): " .. tostring(err))
	end
end

--------------------------------------------------------------------------------
-- API de ServerStorage.DataHooks
--------------------------------------------------------------------------------
local function addBananas(player: Player, amount: number): number
	if not player.Parent or typeof(amount) ~= "number" or amount <= 0 then
		local p = profiles[player]
		return if p then p.Bananas else 0
	end
	local profile = getOrCreateProfile(player)
	profile.Bananas += math.floor(amount + 0.5)
	dirtyProfiles[player] = true
	replicateProfile(player, profile)
	return profile.Bananas
end

local function spendBananas(player: Player, amount: number): (boolean, number)
	if not player.Parent or typeof(amount) ~= "number" or amount < 0 then
		return false, 0
	end
	local cost = math.floor(amount + 0.5)
	local profile = getOrCreateProfile(player)
	if profile.Bananas < cost then
		return false, profile.Bananas
	end
	profile.Bananas -= cost
	dirtyProfiles[player] = true
	replicateProfile(player, profile)
	return true, profile.Bananas
end

local function addCatch(player: Player, delta: number?): number
	if not player.Parent then
		return 0
	end
	local inc = if typeof(delta) == "number" then math.floor(delta + 0.5) else 1
	if inc == 0 then
		local p = profiles[player]
		return if p then p.Cazas else 0
	end
	local profile = getOrCreateProfile(player)
	profile.Cazas = math.max(0, profile.Cazas + inc)
	dirtyProfiles[player] = true
	replicateProfile(player, profile)
	return profile.Cazas
end

local function getProfileCopy(player: Player): PlayerProfile
	local profile = getOrCreateProfile(player)
	return {
		Bananas = profile.Bananas,
		Cazas = profile.Cazas,
		OwnedFinishers = table.clone(profile.OwnedFinishers),
		EquippedFinisher = profile.EquippedFinisher,
	}
end

local function unlockFinisher(player: Player, finisherId: string): boolean
	if not player.Parent or typeof(finisherId) ~= "string" then
		return false
	end
	if GameConfig.GetFinisherConfig(finisherId) == nil then
		return false
	end
	local profile = getOrCreateProfile(player)
	profile.OwnedFinishers[finisherId] = true
	dirtyProfiles[player] = true
	replicateProfile(player, profile)
	return true
end

local function equipFinisher(player: Player, finisherId: string): boolean
	if not player.Parent or typeof(finisherId) ~= "string" then
		return false
	end
	if GameConfig.GetFinisherConfig(finisherId) == nil then
		return false
	end
	local profile = getOrCreateProfile(player)
	if profile.OwnedFinishers[finisherId] ~= true then
		return false
	end
	profile.EquippedFinisher = finisherId
	dirtyProfiles[player] = true
	replicateProfile(player, profile)
	return true
end

do
	local existingFolder = ServerStorage:FindFirstChild("DataHooks")
	local hooksFolder: Folder
	if existingFolder and existingFolder:IsA("Folder") then
		hooksFolder = existingFolder
	else
		local folder = Instance.new("Folder")
		folder.Name = "DataHooks"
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

	registerHook("AddBananas", addBananas)
	registerHook("SpendBananas", spendBananas)
	registerHook("AddCatch", addCatch)
	registerHook("GetProfile", getProfileCopy)
	registerHook("UnlockFinisher", unlockFinisher)
	registerHook("EquipFinisher", equipFinisher)
end

--------------------------------------------------------------------------------
-- Eventos de ciclo de vida, auto-guardado y BindToClose
--------------------------------------------------------------------------------
Players.PlayerAdded:Connect(function(player: Player)
	task.spawn(loadPlayerProfile, player)
end)

for _, existingPlayer in Players:GetPlayers() do
	task.spawn(loadPlayerProfile, existingPlayer)
end

Players.PlayerRemoving:Connect(function(player: Player)
	savePlayerProfile(player, true)
	profiles[player] = nil
	loadedFromStore[player] = nil
	dirtyProfiles[player] = nil
end)

-- Auto-guardado cada 90 segundos
task.spawn(function()
	while true do
		task.wait(AUTOSAVE_INTERVAL)
		for _, player in Players:GetPlayers() do
			if dirtyProfiles[player] then
				task.spawn(savePlayerProfile, player, false)
			end
		end
	end
end)

-- Protección al cierre del servidor
game:BindToClose(function()
	if not dataStoreAvailable then
		return
	end
	local pending = 0
	for _, player in Players:GetPlayers() do
		if profiles[player] and loadedFromStore[player] then
			pending += 1
			task.spawn(function()
				savePlayerProfile(player, true)
				pending -= 1
			end)
		end
	end
	local deadline = os.clock() + (if RunService:IsStudio() then 2 else 8)
	while pending > 0 and os.clock() < deadline do
		task.wait(0.1)
	end
end)
