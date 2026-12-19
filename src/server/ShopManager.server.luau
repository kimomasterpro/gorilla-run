--!strict
--[[
	ShopManager.server.luau
	Autoridad en servidor para la tienda de Finishers (Bloque 4) y
	Equipamiento Táctico de Ronda (Bloque 5).

	Responsabilidades:
	- Crea ReplicatedStorage.Remotes.ShopAction (RemoteFunction).
	- Acciones: "Buy", "Equip" (Finishers) y "BuyEquipment" (consumibles por ronda).
	- En Intermission guarda pedidos pre-ronda (PendingExtraAmmo, PendingNightVision,
	  PendingEMPInhibitor) y expone ServerStorage.ShopHooks para que RoundManager los
	  aplique a Sobrevivientes o los reembolse si el jugador resulta elegido Monstruo.
	- En Hiding / Playing permite a Sobrevivientes vivos comprar y equipar al instante.

	Rojo: src/server/ShopManager.server.luau -> ServerScriptService.Server.ShopManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Remotes, RoundState y DataHooks
--------------------------------------------------------------------------------
local function getOrCreateFolder(parent: Instance, name: string): Folder
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = name
	folder.Parent = parent
	return folder
end

local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")

local existingShopAction = remotesFolder:FindFirstChild("ShopAction")
local ShopAction: RemoteFunction
if existingShopAction and existingShopAction:IsA("RemoteFunction") then
	ShopAction = existingShopAction
else
	local rf = Instance.new("RemoteFunction")
	rf.Name = "ShopAction"
	rf.Parent = remotesFolder
	ShopAction = rf
end

local ShowNotification = remotesFolder:WaitForChild("ShowNotification") :: RemoteEvent

local roundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue

local dataHooksFolder = ServerStorage:WaitForChild("DataHooks")
local GetProfileHook = dataHooksFolder:WaitForChild("GetProfile") :: BindableFunction
local AddBananasHook = dataHooksFolder:WaitForChild("AddBananas") :: BindableFunction
local SpendBananasHook = dataHooksFolder:WaitForChild("SpendBananas") :: BindableFunction
local UnlockFinisherHook = dataHooksFolder:WaitForChild("UnlockFinisher") :: BindableFunction
local EquipFinisherHook = dataHooksFolder:WaitForChild("EquipFinisher") :: BindableFunction

--------------------------------------------------------------------------------
-- Estado interno: anti-spam y compras pre-ronda por jugador
--------------------------------------------------------------------------------
type PendingOrder = {
	ExtraAmmo: number,
	NightVision: boolean,
	EMPInhibitor: boolean,
	TotalSpent: number,
}

local lastActionTime: { [Player]: number } = {}
local pendingEquipment: { [Player]: PendingOrder } = {}
local ACTION_COOLDOWN = 0.25

local function createEmptyOrder(): PendingOrder
	return {
		ExtraAmmo = 0,
		NightVision = false,
		EMPInhibitor = false,
		TotalSpent = 0,
	}
end

local function syncPendingAttributes(player: Player, order: PendingOrder?)
	if not player.Parent then
		return
	end
	player:SetAttribute("PendingExtraAmmo", if order then order.ExtraAmmo else 0)
	player:SetAttribute("PendingNightVision", if order then order.NightVision else false)
	player:SetAttribute("PendingEMPInhibitor", if order then order.EMPInhibitor else false)
end

local function setAttributeOnPlayerAndCharacter(player: Player, name: string, value: any)
	player:SetAttribute(name, value)
	local char = player.Character
	if char then
		char:SetAttribute(name, value)
	end
end

local function notify(player: Player, text: string, kind: string?, duration: number?)
	if player.Parent then
		ShowNotification:FireClient(player, {
			Text = text,
			Kind = kind or "info",
			Duration = duration or 3,
		})
	end
end

--------------------------------------------------------------------------------
-- Hooks expuestos en ServerStorage.ShopHooks para RoundManager
--------------------------------------------------------------------------------
local function consumePendingEquipment(player: Player): PendingOrder
	local order = pendingEquipment[player]
	pendingEquipment[player] = nil
	syncPendingAttributes(player, nil)
	if order then
		return order
	end
	return createEmptyOrder()
end

local function clearAllPendingEquipment(refund: boolean?)
	for player, order in pendingEquipment do
		if refund and order.TotalSpent > 0 and player.Parent then
			pcall(function()
				AddBananasHook:Invoke(player, order.TotalSpent)
			end)
			notify(player, ("Se reembolsaron %d Bananas de equipamiento pre-ronda."):format(order.TotalSpent), "info", 3)
		end
		syncPendingAttributes(player, nil)
	end
	table.clear(pendingEquipment)
end

do
	local shopHooksFolder = getOrCreateFolder(ServerStorage, "ShopHooks")
	local function registerHook(name: string, callback: (...any) -> ...any)
		local existing = shopHooksFolder:FindFirstChild(name)
		if existing then
			existing:Destroy()
		end
		local fn = Instance.new("BindableFunction")
		fn.Name = name
		fn.OnInvoke = callback
		fn.Parent = shopHooksFolder
	end

	registerHook("ConsumePendingEquipment", consumePendingEquipment)
	registerHook("ClearAllPendingEquipment", clearAllPendingEquipment)
end

Players.PlayerAdded:Connect(function(player: Player)
	syncPendingAttributes(player, nil)
end)

for _, existingPlayer in Players:GetPlayers() do
	syncPendingAttributes(existingPlayer, nil)
end

Players.PlayerRemoving:Connect(function(player: Player)
	lastActionTime[player] = nil
	pendingEquipment[player] = nil
end)

--------------------------------------------------------------------------------
-- Compra de Equipamiento Táctico de Ronda (Action = "BuyEquipment")
--------------------------------------------------------------------------------
local function handleBuyEquipment(player: Player, itemId: string)
	local eqCfg = GameConfig.GetEquipmentConfig(itemId)
	if not eqCfg then
		return {
			Success = false,
			Action = "BuyEquipment",
			ItemId = itemId,
			Message = "Equipamiento no encontrado.",
		}
	end

	local phase = PhaseValue.Value

	----------------------------------------------------------------------------
	-- 1) Compra en Intermisión (pre-ronda, reembolsable si sale Monstruo)
	----------------------------------------------------------------------------
	if phase == "Intermission" then
		local order = pendingEquipment[player]
		if not order then
			order = createEmptyOrder()
			pendingEquipment[player] = order
		end

		if itemId == "ExtraAmmo" then
			local maxTotal = eqCfg.MaxTotalAmmo or 4
			if GameConfig.FREEZE_GUN_AMMO + order.ExtraAmmo >= maxTotal then
				local msg = ("Ya alcanzaste el tope de %d balas para esta ronda."):format(maxTotal)
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end
		elseif itemId == "NightVision" then
			if order.NightVision then
				local msg = "Ya compraste las Gafas de Visión Nocturna para esta ronda."
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end
		elseif itemId == "EMPInhibitor" then
			if order.EMPInhibitor then
				local msg = "Ya compraste el Inhibidor de Señal PEM para esta ronda."
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end
		end

		local spent: boolean, remainingBananas: number = SpendBananasHook:Invoke(player, eqCfg.Price)
		if not spent then
			local missing = math.max(1, eqCfg.Price - (remainingBananas or 0))
			local msg = ("Te faltan %d Bananas para comprar %s."):format(missing, eqCfg.Name)
			notify(player, msg, "info", 2.5)
			return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
		end

		if itemId == "ExtraAmmo" then
			order.ExtraAmmo += 1
		elseif itemId == "NightVision" then
			order.NightVision = true
		elseif itemId == "EMPInhibitor" then
			order.EMPInhibitor = true
		end
		order.TotalSpent += eqCfg.Price
		syncPendingAttributes(player, order)

		notify(player, ("🎒 Comprado para la ronda: %s"):format(eqCfg.Name), "success", 2.5)
		return {
			Success = true,
			Action = "BuyEquipment",
			ItemId = itemId,
			Bananas = remainingBananas,
			Message = ("Reservado: %s"):format(eqCfg.Name),
		}
	end

	----------------------------------------------------------------------------
	-- 2) Compra en Hiding o Playing (aplicación inmediata solo a Survivor vivo)
	----------------------------------------------------------------------------
	if phase == "Hiding" or phase == "Playing" then
		local char = player.Character
		local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
		if player:GetAttribute("Role") ~= "Survivor"
			or player:GetAttribute("IsGhost") == true
			or not hum
			or hum.Health <= 0
		then
			local msg = "Solo los Sobrevivientes vivos pueden comprar equipamiento durante la ronda."
			notify(player, msg, "info", 2.5)
			return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
		end

		if itemId == "ExtraAmmo" then
			local maxTotal = eqCfg.MaxTotalAmmo or 4
			local ammoAttr = player:GetAttribute("FreezeAmmo")
			local currentAmmo = if typeof(ammoAttr) == "number" then ammoAttr else 0
			if currentAmmo >= maxTotal then
				local msg = ("Ya tienes el máximo de %d balas."):format(maxTotal)
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			local spent: boolean, remainingBananas: number = SpendBananasHook:Invoke(player, eqCfg.Price)
			if not spent then
				local missing = math.max(1, eqCfg.Price - (remainingBananas or 0))
				local msg = ("Te faltan %d Bananas para comprar %s."):format(missing, eqCfg.Name)
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			local newAmmo = math.min(maxTotal, currentAmmo + 1)
			setAttributeOnPlayerAndCharacter(player, "FreezeAmmo", newAmmo)
			notify(player, ("❄️ +1 Bala de Hielo (%d/%d)"):format(newAmmo, maxTotal), "success", 2.5)
			return {
				Success = true,
				Action = "BuyEquipment",
				ItemId = itemId,
				Bananas = remainingBananas,
				Message = "Bala añadida",
			}
		elseif itemId == "NightVision" then
			if player:GetAttribute("HasNightVision") == true then
				local msg = "Ya tienes las Gafas de Visión Nocturna equipadas."
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			local spent: boolean, remainingBananas: number = SpendBananasHook:Invoke(player, eqCfg.Price)
			if not spent then
				local missing = math.max(1, eqCfg.Price - (remainingBananas or 0))
				local msg = ("Te faltan %d Bananas para comprar %s."):format(missing, eqCfg.Name)
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			setAttributeOnPlayerAndCharacter(player, "HasNightVision", true)
			notify(player, "🕶️ ¡Gafas de Visión Nocturna equipadas! Actívalas con [N]", "success", 3)
			return {
				Success = true,
				Action = "BuyEquipment",
				ItemId = itemId,
				Bananas = remainingBananas,
				Message = "Gafas equipadas",
			}
		elseif itemId == "EMPInhibitor" then
			if player:GetAttribute("HasEMPInhibitor") == true then
				local msg = "Ya tienes el Inhibidor de Señal PEM activo."
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			local spent: boolean, remainingBananas: number = SpendBananasHook:Invoke(player, eqCfg.Price)
			if not spent then
				local missing = math.max(1, eqCfg.Price - (remainingBananas or 0))
				local msg = ("Te faltan %d Bananas para comprar %s."):format(missing, eqCfg.Name)
				notify(player, msg, "info", 2.5)
				return { Success = false, Action = "BuyEquipment", ItemId = itemId, Message = msg }
			end

			setAttributeOnPlayerAndCharacter(player, "HasEMPInhibitor", true)
			notify(player, "🛡️ ¡Inhibidor PEM activo! Tu minimapa y silueta EMP están protegidos.", "success", 3)
			return {
				Success = true,
				Action = "BuyEquipment",
				ItemId = itemId,
				Bananas = remainingBananas,
				Message = "Inhibidor activo",
			}
		end
	end

	return {
		Success = false,
		Action = "BuyEquipment",
		ItemId = itemId,
		Message = "Compra disponible en Intermisión o siendo Sobreviviente en partida.",
	}
end

--------------------------------------------------------------------------------
-- Manejador autoritativo de ShopAction
--------------------------------------------------------------------------------
ShopAction.OnServerInvoke = function(player: Player, action: any, itemId: any)
	if typeof(action) ~= "string" or typeof(itemId) ~= "string" then
		return {
			Success = false,
			Message = "Solicitud inválida.",
		}
	end

	local now = os.clock()
	if now < (lastActionTime[player] or 0) + ACTION_COOLDOWN then
		return {
			Success = false,
			Message = "Espera un momento...",
		}
	end
	lastActionTime[player] = now

	if action == "BuyEquipment" then
		return handleBuyEquipment(player, itemId)
	end

	local finisherCfg = GameConfig.GetFinisherConfig(itemId)
	if not finisherCfg then
		return {
			Success = false,
			Message = "Finisher no encontrado.",
		}
	end

	local profile = GetProfileHook:Invoke(player)
	if typeof(profile) ~= "table" or typeof(profile.OwnedFinishers) ~= "table" then
		return {
			Success = false,
			Message = "Perfil aún cargando, intenta de nuevo.",
		}
	end

	local isOwned = profile.OwnedFinishers[itemId] == true

	if action == "Buy" then
		if isOwned then
			EquipFinisherHook:Invoke(player, itemId)
			return {
				Success = true,
				Action = "Equip",
				FinisherId = itemId,
				Message = ("Equipado: %s"):format(finisherCfg.Name),
			}
		end

		local spent: boolean, remainingBananas: number = SpendBananasHook:Invoke(player, finisherCfg.Price)
		if not spent then
			local missing = math.max(1, finisherCfg.Price - (remainingBananas or 0))
			local msg = ("Te faltan %d Bananas para comprar %s."):format(missing, finisherCfg.Name)
			notify(player, msg, "info", 3)
			return {
				Success = false,
				Action = "Buy",
				FinisherId = itemId,
				Message = msg,
			}
		end

		local unlocked = UnlockFinisherHook:Invoke(player, itemId) == true
		if not unlocked then
			return {
				Success = false,
				Action = "Buy",
				FinisherId = itemId,
				Message = "No se pudo desbloquear el Finisher.",
			}
		end

		EquipFinisherHook:Invoke(player, itemId)
		notify(player, ("✨ ¡Compraste y equipaste %s!"):format(finisherCfg.Name), "reward", 3.5)
		return {
			Success = true,
			Action = "Buy",
			FinisherId = itemId,
			Bananas = remainingBananas,
			Message = ("¡Comprado y equipado: %s!"):format(finisherCfg.Name),
		}
	elseif action == "Equip" then
		if not isOwned then
			return {
				Success = false,
				Action = "Equip",
				FinisherId = itemId,
				Message = "Primero debes comprar este Finisher.",
			}
		end

		if profile.EquippedFinisher == itemId then
			return {
				Success = true,
				Action = "Equip",
				FinisherId = itemId,
				Message = "Ya tienes este Finisher equipado.",
			}
		end

		local equipped = EquipFinisherHook:Invoke(player, itemId) == true
		if not equipped then
			return {
				Success = false,
				Action = "Equip",
				FinisherId = itemId,
				Message = "No se pudo equipar el Finisher.",
			}
		end

		notify(player, ("🎨 Finisher equipado: %s"):format(finisherCfg.Name), "success", 2.5)
		return {
			Success = true,
			Action = "Equip",
			FinisherId = itemId,
			Message = ("Equipado: %s"):format(finisherCfg.Name),
		}
	end

	return {
		Success = false,
		Message = "Acción no soportada.",
	}
end
