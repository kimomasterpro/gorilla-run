--!strict
--[[
	MonetizationManager.server.luau
	Autoridad en servidor para las ofertas de 10 Robux (Bloque 3):
	- Revivir en modo Survival (vuelve como Survivor con escudo y 2 balas).
	- Evolución a Monstruo Alfa en modo Infection (ApexMonster con Pulso EMP).

	Reglas de seguridad:
	- Máximo 1 uso por oferta por jugador en cada ronda.
	- Modo de prueba gratis (DEV_TEST_FREE_PURCHASES) SOLO disponible si RunService:IsStudio() es true.
	- En juego publicado usa obligatoriamente MarketplaceService:PromptProductPurchase y ProcessReceipt.

	Rojo: src/server/MonetizationManager.server.luau -> ServerScriptService.Server.MonetizationManager
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local MarketplaceService = game:GetService("MarketplaceService")
local RunService = game:GetService("RunService")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

--------------------------------------------------------------------------------
-- Remotes, RoundState y Hooks de RoundManager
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

local function getOrCreateRemoteEvent(parent: Instance, name: string): RemoteEvent
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("RemoteEvent") then
		return existing
	end
	local remote = Instance.new("RemoteEvent")
	remote.Name = name
	remote.Parent = parent
	return remote
end

local remotesFolder = getOrCreateFolder(ReplicatedStorage, "Remotes")
local ShowOffer = getOrCreateRemoteEvent(remotesFolder, "ShowOffer")
local RequestPurchaseOffer = getOrCreateRemoteEvent(remotesFolder, "RequestPurchaseOffer")
local RequestNextMonster = getOrCreateRemoteEvent(remotesFolder, "RequestNextMonster")
local OfferResult = getOrCreateRemoteEvent(remotesFolder, "OfferResult")
local ShowNotification = getOrCreateRemoteEvent(remotesFolder, "ShowNotification")

local roundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = roundStateFolder:WaitForChild("Phase") :: StringValue
local GameModeValue = roundStateFolder:WaitForChild("GameMode") :: StringValue
local TimeLeftValue = roundStateFolder:WaitForChild("TimeLeft") :: IntValue
local SurvivorsAliveValue = roundStateFolder:WaitForChild("SurvivorsAlive") :: IntValue

local hooksFolder = ServerStorage:WaitForChild("RoundHooks")
local RevivePlayerHook = hooksFolder:WaitForChild("RevivePlayer") :: BindableFunction
local UpgradeToApexHook = hooksFolder:WaitForChild("UpgradeToApex") :: BindableFunction
local ReserveNextMonsterHook = hooksFolder:WaitForChild("ReserveNextMonster") :: BindableFunction
local GetNextMonsterReservedHook = hooksFolder:WaitForChild("GetNextMonsterReserved") :: BindableFunction

--------------------------------------------------------------------------------
-- Registro de compras por ronda e idempotencia de recibos
--------------------------------------------------------------------------------
local usedReviveThisRound: { [Player]: boolean } = {}
local usedApexThisRound: { [Player]: boolean } = {}
local processedReceipts: { [string]: boolean } = {}

local function resetRoundLimits()
	table.clear(usedReviveThisRound)
	table.clear(usedApexThisRound)
	for _, player in Players:GetPlayers() do
		player:SetAttribute("UsedReviveThisRound", false)
		player:SetAttribute("UsedApexThisRound", false)
	end
end

PhaseValue.Changed:Connect(function(newPhase: string)
	if newPhase == "Waiting" or newPhase == "Intermission" or newPhase == "Hiding" then
		resetRoundLimits()
	end
end)

Players.PlayerRemoving:Connect(function(player: Player)
	usedReviveThisRound[player] = nil
	usedApexThisRound[player] = nil
end)

--------------------------------------------------------------------------------
-- Validación de elegibilidad y entrega de beneficios
--------------------------------------------------------------------------------
local function validateEligibility(player: Player, offerType: string): (boolean, string?)
	if PhaseValue.Value ~= "Playing" then
		return false, "La oferta solo está disponible durante la partida."
	end

	if offerType == "Revive" then
		if GameModeValue.Value ~= "Survival" then
			return false, "Revivir solo aplica en modo Supervivencia."
		end
		if player:GetAttribute("Role") ~= "Ghost" then
			return false, "Solo puedes revivir mientras eres fantasma."
		end
		if usedReviveThisRound[player] then
			return false, "Ya usaste tu Revivir en esta ronda."
		end
		if SurvivorsAliveValue.Value <= 0 then
			return false, "La ronda ya está terminando."
		end
		if TimeLeftValue.Value <= GameConfig.REVIVE_MIN_TIME_LEFT then
			return false, "Queda muy poco tiempo para revivir."
		end
		return true, nil
	elseif offerType == "ApexUpgrade" then
		if GameModeValue.Value ~= "Infection" then
			return false, "La evolución Alfa solo aplica en modo Infección."
		end
		if player:GetAttribute("Role") ~= "Minion" then
			return false, "Solo los Infectados Menores pueden evolucionar a Alfa."
		end
		if usedApexThisRound[player] then
			return false, "Ya evolucionaste a Monstruo Alfa en esta ronda."
		end
		if TimeLeftValue.Value <= GameConfig.APEX_MIN_TIME_LEFT then
			return false, "Queda muy poco tiempo en la ronda."
		end
		return true, nil
	end

	return false, "Oferta no válida."
end

local function grantOfferBenefit(player: Player, offerType: string, isStudioTest: boolean): boolean
	local eligible, reason = validateEligibility(player, offerType)
	if not eligible then
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = offerType,
			Message = reason or "No elegible para esta oferta.",
		})
		return false
	end

	-- Marcamos uso antes de invocar para impedir duplicados concurrentes
	if offerType == "Revive" then
		usedReviveThisRound[player] = true
		player:SetAttribute("UsedReviveThisRound", true)
	elseif offerType == "ApexUpgrade" then
		usedApexThisRound[player] = true
		player:SetAttribute("UsedApexThisRound", true)
	end

	local applied = false
	if offerType == "Revive" then
		applied = RevivePlayerHook:Invoke(player) == true
	elseif offerType == "ApexUpgrade" then
		applied = UpgradeToApexHook:Invoke(player) == true
	end

	if not applied then
		-- Revertimos si el hook no pudo aplicarlo
		if offerType == "Revive" then
			usedReviveThisRound[player] = nil
			player:SetAttribute("UsedReviveThisRound", false)
		elseif offerType == "ApexUpgrade" then
			usedApexThisRound[player] = nil
			player:SetAttribute("UsedApexThisRound", false)
		end

		OfferResult:FireClient(player, {
			Success = false,
			OfferType = offerType,
			Message = "No se pudo aplicar la oferta en este momento.",
		})
		return false
	end

	local message = if isStudioTest
		then "Compra de prueba (Studio) aplicada"
		else (if offerType == "Revive" then "¡Reviviste con escudo!" else "¡Evolucionaste a Monstruo Alfa!")

	OfferResult:FireClient(player, {
		Success = true,
		OfferType = offerType,
		Message = message,
	})
	ShowNotification:FireClient(player, {
		Text = message,
		Kind = "reward",
		Duration = 4,
	})
	return true
end

--------------------------------------------------------------------------------
-- RemoteEvent: RequestPurchaseOffer
--------------------------------------------------------------------------------
RequestPurchaseOffer.OnServerEvent:Connect(function(player: Player, offerType: any)
	if offerType ~= "Revive" and offerType ~= "ApexUpgrade" then
		return
	end

	local eligible, reason = validateEligibility(player, offerType)
	if not eligible then
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = offerType,
			Message = reason or "Oferta no disponible.",
		})
		return
	end

	local productId = if offerType == "Revive"
		then GameConfig.REVIVE_PRODUCT_ID
		else GameConfig.APEX_UPGRADE_PRODUCT_ID

	-- Modo prueba SOLO en Roblox Studio
	if RunService:IsStudio() and (GameConfig.DEV_TEST_FREE_PURCHASES == true or productId == 0) then
		grantOfferBenefit(player, offerType, true)
		return
	end

	-- En producción exige siempre un Developer Product ID válido mediante MarketplaceService
	if productId <= 0 then
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = offerType,
			Message = "Producto de 10 R$ aún no configurado.",
		})
		return
	end

	local ok = pcall(function()
		MarketplaceService:PromptProductPurchase(player, productId)
	end)
	if not ok then
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = offerType,
			Message = "No se pudo abrir la ventana de compra.",
		})
	end
end)

--------------------------------------------------------------------------------
-- RemoteEvent: RequestNextMonster (Ser Monstruo la próxima ronda — 29 R$)
--------------------------------------------------------------------------------
local function grantNextMonsterBenefit(player: Player, isStudioTest: boolean): boolean
	local reservedOk: boolean, errMsg: string? = ReserveNextMonsterHook:Invoke(player)
	if not reservedOk then
		local msg = errMsg or "No se pudo reservar el turno de Monstruo."
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = "NextMonster",
			Message = msg,
		})
		ShowNotification:FireClient(player, {
			Text = msg,
			Kind = "info",
			Duration = 3.5,
		})
		return false
	end

	local message = if isStudioTest
		then "Compra de prueba (Studio) aplicada: ¡Serás el próximo Monstruo!"
		else "👹 ¡Reservado! Serás el Monstruo Principal la próxima ronda."

	OfferResult:FireClient(player, {
		Success = true,
		OfferType = "NextMonster",
		Message = message,
	})
	ShowNotification:FireClient(player, {
		Text = message,
		Kind = "reward",
		Duration = 4,
	})
	return true
end

RequestNextMonster.OnServerEvent:Connect(function(player: Player)
	local existingReserved: Player? = GetNextMonsterReservedHook:Invoke()
	if existingReserved ~= nil then
		local msg = if existingReserved == player
			then "Ya tienes reservado ser el Monstruo en la próxima ronda."
			else ("Ya reservó %s para la próxima ronda. ¡Inténtalo en la siguiente!"):format(existingReserved.DisplayName)
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = "NextMonster",
			Message = msg,
		})
		ShowNotification:FireClient(player, {
			Text = msg,
			Kind = "info",
			Duration = 3.5,
		})
		return
	end

	local productId = GameConfig.NEXT_MONSTER_PRODUCT_ID

	-- Modo prueba SOLO en Roblox Studio
	if RunService:IsStudio() and (GameConfig.DEV_TEST_FREE_PURCHASES == true or productId == 0) then
		grantNextMonsterBenefit(player, true)
		return
	end

	if productId <= 0 then
		local msg = "Producto de 29 R$ aún no configurado."
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = "NextMonster",
			Message = msg,
		})
		ShowNotification:FireClient(player, {
			Text = msg,
			Kind = "info",
			Duration = 3,
		})
		return
	end

	local ok = pcall(function()
		MarketplaceService:PromptProductPurchase(player, productId)
	end)
	if not ok then
		OfferResult:FireClient(player, {
			Success = false,
			OfferType = "NextMonster",
			Message = "No se pudo abrir la ventana de compra.",
		})
	end
end)

--------------------------------------------------------------------------------
-- MarketplaceService.ProcessReceipt (autoridad estricta en compras reales)
--------------------------------------------------------------------------------
MarketplaceService.ProcessReceipt = function(receiptInfo): Enum.ProductPurchaseDecision
	local purchaseId = tostring(receiptInfo.PurchaseId)
	if processedReceipts[purchaseId] then
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local productId = receiptInfo.ProductId

	-- Producto 29 R$: Ser Monstruo la próxima ronda
	if GameConfig.NEXT_MONSTER_PRODUCT_ID > 0 and productId == GameConfig.NEXT_MONSTER_PRODUCT_ID then
		local reserved = grantNextMonsterBenefit(player, false)
		if reserved then
			processedReceipts[purchaseId] = true
			return Enum.ProductPurchaseDecision.PurchaseGranted
		end
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local offerType: string? = nil

	if GameConfig.REVIVE_PRODUCT_ID > 0 and productId == GameConfig.REVIVE_PRODUCT_ID then
		offerType = "Revive"
	elseif GameConfig.APEX_UPGRADE_PRODUCT_ID > 0 and productId == GameConfig.APEX_UPGRADE_PRODUCT_ID then
		offerType = "ApexUpgrade"
	end

	if not offerType then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local granted = grantOfferBenefit(player, offerType, false)
	if granted then
		processedReceipts[purchaseId] = true
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	-- Si la ronda terminó justo durante la compra de Evolución Alfa, la reservamos para la siguiente ronda
	if offerType == "ApexUpgrade" and PhaseValue.Value ~= "Playing" then
		player:SetAttribute("NextRoundApex", true)
		processedReceipts[purchaseId] = true
		OfferResult:FireClient(player, {
			Success = true,
			OfferType = offerType,
			Message = "¡Ronda terminada! Serás Monstruo Alfa la próxima vez que te toque cazar.",
		})
		ShowNotification:FireClient(player, {
			Text = "👑 Evolución Alfa reservada para tu próxima ronda de Monstruo.",
			Kind = "reward",
			Duration = 4.5,
		})
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	return Enum.ProductPurchaseDecision.NotProcessedYet
end

-- Evitar warning de variable sin uso si ShowOffer solo lo dispara RoundManager
local _ = ShowOffer
