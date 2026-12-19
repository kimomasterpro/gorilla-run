--!strict
--[[
	LobbyAndShopHUD.client.luau
	Interfaz de Lobby, Votación de Modo en Intermisión y Tienda de Finishers (Bloque 4).

	Elementos:
	- Panel de Votación (solo en Intermission): SUPERVIVENCIA vs INFECCIÓN con contador
	  de votos en vivo, resaltado de tu voto y Modal = true para clic fluido en 1ra persona.
	- Botón de Tienda en esquina derecha (visible en Intermission y como Ghost; también
	  tecla [B] en PC).
	- Modal de Tienda con 2 pestañas:
	  - Finishers: catálogo completo de los 5 Finishers (Comprar / Equipar / Equipado) +
	    banner destacado "Ser Monstruo la próxima ronda (29 R$)".
	  - Equipamiento: aviso "Próximamente: Balas Extra, Gafas Nocturnas e Inhibidor PEM".
	- Notifica al servidor mediante SetShopOpen(true/false) para el acelerado inteligente.

	Rojo: src/client/LobbyAndShopHUD.client.luau -> StarterPlayer.StarterPlayerScripts.Client.LobbyAndShopHUD
]]

--------------------------------------------------------------------------------
-- Servicios y dependencias
--------------------------------------------------------------------------------
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

local SharedFolder = ReplicatedStorage:WaitForChild("Shared")
local GameConfig = require(SharedFolder:WaitForChild("GameConfig"))

local RoundStateFolder = ReplicatedStorage:WaitForChild("RoundState")
local PhaseValue = RoundStateFolder:WaitForChild("Phase") :: StringValue
local VotesSurvivalValue = RoundStateFolder:WaitForChild("VotesSurvival") :: IntValue
local VotesInfectionValue = RoundStateFolder:WaitForChild("VotesInfection") :: IntValue
local VotesMapBackroomsValue = RoundStateFolder:WaitForChild("VotesMap_Backrooms") :: IntValue
local VotesMapBodegaValue = RoundStateFolder:WaitForChild("VotesMap_BodegaBackrooms") :: IntValue
local VotesMapCryoLabValue = RoundStateFolder:WaitForChild("VotesMap_CryoLab") :: IntValue
local NextMonsterNameValue = RoundStateFolder:WaitForChild("NextMonsterName") :: StringValue

local RemotesFolder = ReplicatedStorage:WaitForChild("Remotes")
local CastModeVote = RemotesFolder:WaitForChild("CastModeVote") :: RemoteEvent
local CastMapVote = RemotesFolder:WaitForChild("CastMapVote") :: RemoteEvent
local VoteStateUpdated = RemotesFolder:WaitForChild("VoteStateUpdated") :: RemoteEvent
local SetShopOpen = RemotesFolder:WaitForChild("SetShopOpen") :: RemoteEvent
local ShopAction = RemotesFolder:WaitForChild("ShopAction") :: RemoteFunction
local RequestNextMonster = RemotesFolder:WaitForChild("RequestNextMonster") :: RemoteEvent
local OfferResult = RemotesFolder:WaitForChild("OfferResult") :: RemoteEvent

--------------------------------------------------------------------------------
-- Paleta de colores y utilidades UI
--------------------------------------------------------------------------------
local COLORS = {
	Bg = Color3.fromRGB(16, 18, 26),
	CardBg = Color3.fromRGB(24, 28, 40),
	CardHover = Color3.fromRGB(32, 38, 54),
	Stroke = Color3.fromRGB(68, 76, 100),
	TextMain = Color3.fromRGB(245, 248, 255),
	TextMuted = Color3.fromRGB(168, 178, 200),
	Survival = Color3.fromRGB(70, 175, 255),
	Infection = Color3.fromRGB(155, 225, 65),
	Gold = Color3.fromRGB(255, 212, 68),
	Danger = Color3.fromRGB(245, 76, 86),
	Success = Color3.fromRGB(72, 224, 130),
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

local function addPadding(parent: Instance, l: number, r: number, t: number, b: number)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, l)
	pad.PaddingRight = UDim.new(0, r)
	pad.PaddingTop = UDim.new(0, t)
	pad.PaddingBottom = UDim.new(0, b)
	pad.Parent = parent
end

--------------------------------------------------------------------------------
-- ScreenGui principal
--------------------------------------------------------------------------------
local existingGui = PlayerGui:FindFirstChild("LobbyAndShopHUD")
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "LobbyAndShopHUD"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 18
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screenGui.Parent = PlayerGui

--------------------------------------------------------------------------------
-- Estado local de UI
--------------------------------------------------------------------------------
local selectedVote: string? = nil
local selectedMapVote: string? = nil
local shopIsOpen = false
local activeTab: "Finishers" | "Equipment" = "Finishers"
local shopBusy = false
local nextMonsterPending = false

local function parseOwnedFinishers(): { [string]: boolean }
	local owned: { [string]: boolean } = {
		[GameConfig.DEFAULT_FINISHER_ID] = true,
	}
	local raw = LocalPlayer:GetAttribute("OwnedFinishersJSON")
	if typeof(raw) == "string" and raw ~= "" then
		local ok, decoded = pcall(function()
			return HttpService:JSONDecode(raw)
		end)
		if ok and typeof(decoded) == "table" then
			for id, val in decoded do
				if typeof(id) == "string" and val == true then
					owned[id] = true
				end
			end
		end
	end
	return owned
end

local function getLocalBananas(): number
	local ls = LocalPlayer:FindFirstChild("leaderstats")
	local bananas = if ls then ls:FindFirstChild("Bananas") else nil
	if bananas and bananas:IsA("IntValue") then
		return bananas.Value
	end
	return 0
end

--------------------------------------------------------------------------------
-- 1. PANEL DE VOTACIÓN DOBLE (MODO + MAPA, solo en Intermission)
--------------------------------------------------------------------------------
local votePanel = Instance.new("Frame")
votePanel.Name = "ModeVotePanel"
votePanel.BackgroundColor3 = COLORS.Bg
votePanel.BackgroundTransparency = 0.08
votePanel.AnchorPoint = Vector2.new(0.5, 0.5)
votePanel.Position = UDim2.new(0.5, 0, 0.52, 0)
votePanel.Size = UDim2.new(0.92, 0, 0, 344)
votePanel.Visible = false
votePanel.ZIndex = 10
votePanel.Parent = screenGui
addCorner(votePanel, UDim.new(0, 16))
addStroke(votePanel, COLORS.Stroke, 1.5, 0.25)

local voteConstraint = Instance.new("UISizeConstraint")
voteConstraint.MaxSize = Vector2.new(530, 360)
voteConstraint.Parent = votePanel

local voteHeader = Instance.new("TextLabel")
voteHeader.Name = "Header"
voteHeader.BackgroundTransparency = 1
voteHeader.Position = UDim2.fromOffset(16, 10)
voteHeader.Size = UDim2.new(1, -32, 0, 22)
voteHeader.Font = Enum.Font.GothamBlack
voteHeader.TextSize = 15
voteHeader.TextColor3 = COLORS.TextMain
voteHeader.Text = "🗳️ VOTACIÓN DE RONDA (MODO Y MAPA)"
voteHeader.ZIndex = 12
voteHeader.Parent = votePanel

local voteSubLabel = Instance.new("TextLabel")
voteSubLabel.Name = "SubHeader"
voteSubLabel.BackgroundTransparency = 1
voteSubLabel.Position = UDim2.fromOffset(16, 32)
voteSubLabel.Size = UDim2.new(1, -32, 0, 16)
voteSubLabel.Font = Enum.Font.GothamSemibold
voteSubLabel.TextSize = 11
voteSubLabel.TextColor3 = COLORS.TextMuted
voteSubLabel.Text = "Si todos votan Modo y Mapa (y cierran tienda), inicia en 5s"
voteSubLabel.ZIndex = 12
voteSubLabel.Parent = votePanel

-- Paso 1: Modo de juego
local step1Label = Instance.new("TextLabel")
step1Label.BackgroundTransparency = 1
step1Label.Position = UDim2.fromOffset(16, 52)
step1Label.Size = UDim2.new(1, -32, 0, 16)
step1Label.Font = Enum.Font.GothamBlack
step1Label.TextSize = 11
step1Label.TextXAlignment = Enum.TextXAlignment.Left
step1Label.TextColor3 = COLORS.Gold
step1Label.Text = "PASO 1 — MODO DE JUEGO"
step1Label.ZIndex = 12
step1Label.Parent = votePanel

local cardsRow = Instance.new("Frame")
cardsRow.Name = "CardsRow"
cardsRow.BackgroundTransparency = 1
cardsRow.Position = UDim2.new(0, 14, 0, 72)
cardsRow.Size = UDim2.new(1, -28, 0, 96)
cardsRow.ZIndex = 12
cardsRow.Parent = votePanel

local cardsRowLayout = Instance.new("UIListLayout")
cardsRowLayout.FillDirection = Enum.FillDirection.Horizontal
cardsRowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
cardsRowLayout.Padding = UDim.new(0, 10)
cardsRowLayout.Parent = cardsRow

type VoteCardRefs = {
	button: TextButton,
	stroke: UIStroke,
	countLabel: TextLabel,
	badge: TextLabel,
	accent: Color3,
}

local function createVoteCard(modeId: "Survival" | "Infection", title: string, desc: string, accent: Color3): VoteCardRefs
	local card = Instance.new("TextButton")
	card.Name = "Vote_" .. modeId
	card.AutoButtonColor = false
	card.Modal = true -- Permite hacer clic sin destrabar manualmente la cámara en 1ra persona
	card.Text = ""
	card.BackgroundColor3 = COLORS.CardBg
	card.BackgroundTransparency = 0.08
	card.Size = UDim2.new(0.5, -5, 1, 0)
	card.ZIndex = 13
	card.Parent = cardsRow
	addCorner(card, UDim.new(0, 11))
	local stroke = addStroke(card, COLORS.Stroke, 1.6, 0.3)

	local topBar = Instance.new("Frame")
	topBar.BackgroundColor3 = accent
	topBar.BorderSizePixel = 0
	topBar.Size = UDim2.new(1, 0, 0, 4)
	topBar.ZIndex = 14
	topBar.Parent = card
	addCorner(topBar, UDim.new(0, 4))

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.Position = UDim2.fromOffset(10, 9)
	titleLabel.Size = UDim2.new(1, -20, 0, 20)
	titleLabel.Font = Enum.Font.GothamBlack
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextColor3 = accent
	titleLabel.Text = title
	titleLabel.ZIndex = 14
	titleLabel.Parent = card

	local descLabel = Instance.new("TextLabel")
	descLabel.BackgroundTransparency = 1
	descLabel.Position = UDim2.fromOffset(10, 30)
	descLabel.Size = UDim2.new(1, -20, 0, 36)
	descLabel.Font = Enum.Font.GothamMedium
	descLabel.TextSize = 10
	descLabel.TextWrapped = true
	descLabel.TextXAlignment = Enum.TextXAlignment.Left
	descLabel.TextYAlignment = Enum.TextYAlignment.Top
	descLabel.TextColor3 = COLORS.TextMuted
	descLabel.Text = desc
	descLabel.ZIndex = 14
	descLabel.Parent = card

	local countLabel = Instance.new("TextLabel")
	countLabel.BackgroundTransparency = 1
	countLabel.AnchorPoint = Vector2.new(0, 1)
	countLabel.Position = UDim2.new(0, 10, 1, -7)
	countLabel.Size = UDim2.new(0.55, -10, 0, 18)
	countLabel.Font = Enum.Font.GothamBold
	countLabel.TextSize = 11
	countLabel.TextXAlignment = Enum.TextXAlignment.Left
	countLabel.TextColor3 = COLORS.TextMain
	countLabel.Text = "0 votos"
	countLabel.ZIndex = 14
	countLabel.Parent = card

	local badge = Instance.new("TextLabel")
	badge.BackgroundColor3 = accent
	badge.BackgroundTransparency = 0.12
	badge.AnchorPoint = Vector2.new(1, 1)
	badge.Position = UDim2.new(1, -8, 1, -6)
	badge.Size = UDim2.fromOffset(72, 19)
	badge.Font = Enum.Font.GothamBlack
	badge.TextSize = 9
	badge.TextColor3 = Color3.fromRGB(14, 18, 24)
	badge.Text = "✓ TU VOTO"
	badge.Visible = false
	badge.ZIndex = 15
	badge.Parent = card
	addCorner(badge, UDim.new(1, 0))

	return {
		button = card,
		stroke = stroke,
		countLabel = countLabel,
		badge = badge,
		accent = accent,
	}
end

local survivalCard = createVoteCard(
	"Survival",
	"SUPERVIVENCIA",
	"Sigilo, congelador y Fantasmas de apoyo al caer.",
	COLORS.Survival
)
local infectionCard = createVoteCard(
	"Infection",
	"INFECCIÓN",
	"Cada capturado se vuelve Infectado. ¡Resiste la horda!",
	COLORS.Infection
)

-- Paso 2: Mapa (3 tarjetas)
local step2Label = Instance.new("TextLabel")
step2Label.BackgroundTransparency = 1
step2Label.Position = UDim2.fromOffset(16, 176)
step2Label.Size = UDim2.new(1, -32, 0, 16)
step2Label.Font = Enum.Font.GothamBlack
step2Label.TextSize = 11
step2Label.TextXAlignment = Enum.TextXAlignment.Left
step2Label.TextColor3 = COLORS.Gold
step2Label.Text = "PASO 2 — MAPA"
step2Label.ZIndex = 12
step2Label.Parent = votePanel

local mapsRow = Instance.new("Frame")
mapsRow.Name = "MapsRow"
mapsRow.BackgroundTransparency = 1
mapsRow.Position = UDim2.new(0, 14, 0, 196)
mapsRow.Size = UDim2.new(1, -28, 1, -208)
mapsRow.ZIndex = 12
mapsRow.Parent = votePanel

local mapsRowLayout = Instance.new("UIListLayout")
mapsRowLayout.FillDirection = Enum.FillDirection.Horizontal
mapsRowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
mapsRowLayout.Padding = UDim.new(0, 8)
mapsRowLayout.Parent = mapsRow

type MapCardRefs = {
	id: string,
	button: TextButton,
	stroke: UIStroke,
	countLabel: TextLabel,
	selectedTag: TextLabel,
	accent: Color3,
}

local mapVoteCards: { MapCardRefs } = {}

local function getMapVoteValue(mapId: string): number
	if mapId == "Backrooms" then
		return VotesMapBackroomsValue.Value
	elseif mapId == "BodegaBackrooms" then
		return VotesMapBodegaValue.Value
	elseif mapId == "CryoLab" then
		return VotesMapCryoLabValue.Value
	end
	return 0
end

local function refreshVoteCards()
	local sCount = VotesSurvivalValue.Value
	local iCount = VotesInfectionValue.Value
	survivalCard.countLabel.Text = if sCount == 1 then "1 voto" else ("%d votos"):format(sCount)
	infectionCard.countLabel.Text = if iCount == 1 then "1 voto" else ("%d votos"):format(iCount)

	local isSurvival = (selectedVote == "Survival")
	local isInfection = (selectedVote == "Infection")

	survivalCard.stroke.Color = if isSurvival then COLORS.Survival else COLORS.Stroke
	survivalCard.stroke.Thickness = if isSurvival then 2.8 else 1.5
	survivalCard.stroke.Transparency = if isSurvival then 0 else 0.4
	survivalCard.badge.Visible = isSurvival

	infectionCard.stroke.Color = if isInfection then COLORS.Infection else COLORS.Stroke
	infectionCard.stroke.Thickness = if isInfection then 2.8 else 1.5
	infectionCard.stroke.Transparency = if isInfection then 0 else 0.4
	infectionCard.badge.Visible = isInfection

	for _, mc in mapVoteCards do
		local c = getMapVoteValue(mc.id)
		mc.countLabel.Text = if c == 1 then "1 voto" else ("%d votos"):format(c)
		local isSelected = (selectedMapVote == mc.id)
		mc.stroke.Color = if isSelected then mc.accent else COLORS.Stroke
		mc.stroke.Thickness = if isSelected then 2.8 else 1.5
		mc.stroke.Transparency = if isSelected then 0 else 0.4
		mc.selectedTag.Visible = isSelected
	end
end

for _, mapCfg in GameConfig.MAPS do
	local card = Instance.new("TextButton")
	card.Name = "MapVote_" .. mapCfg.Id
	card.AutoButtonColor = false
	card.Modal = true
	card.Text = ""
	card.BackgroundColor3 = COLORS.CardBg
	card.BackgroundTransparency = 0.08
	card.Size = UDim2.new(1 / 3, -6, 1, 0)
	card.ZIndex = 13
	card.Parent = mapsRow
	addCorner(card, UDim.new(0, 11))
	local stroke = addStroke(card, COLORS.Stroke, 1.5, 0.35)

	local topBar = Instance.new("Frame")
	topBar.BackgroundColor3 = mapCfg.AccentColor
	topBar.BorderSizePixel = 0
	topBar.Size = UDim2.new(1, 0, 0, 4)
	topBar.ZIndex = 14
	topBar.Parent = card
	addCorner(topBar, UDim.new(0, 4))

	local titleLbl = Instance.new("TextLabel")
	titleLbl.BackgroundTransparency = 1
	titleLbl.Position = UDim2.fromOffset(8, 10)
	titleLbl.Size = UDim2.new(1, -16, 0, 20)
	titleLbl.Font = Enum.Font.GothamBlack
	titleLbl.TextSize = 12
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.TextColor3 = mapCfg.AccentColor
	titleLbl.Text = mapCfg.ShortName
	titleLbl.ZIndex = 14
	titleLbl.Parent = card

	local descTop = 30
	if mapCfg.Badge then
		local specialBadge = Instance.new("TextLabel")
		specialBadge.BackgroundColor3 = Color3.fromRGB(235, 45, 145)
		specialBadge.BackgroundTransparency = 0.1
		specialBadge.Position = UDim2.fromOffset(8, 30)
		specialBadge.Size = UDim2.new(1, -16, 0, 17)
		specialBadge.Font = Enum.Font.GothamBlack
		specialBadge.TextSize = 9
		specialBadge.TextColor3 = Color3.fromRGB(255, 232, 85)
		specialBadge.Text = mapCfg.Badge
		specialBadge.ZIndex = 15
		specialBadge.Parent = card
		addCorner(specialBadge, UDim.new(1, 0))
		descTop = 50
	end

	local descLbl = Instance.new("TextLabel")
	descLbl.BackgroundTransparency = 1
	descLbl.Position = UDim2.fromOffset(8, descTop)
	descLbl.Size = UDim2.new(1, -16, 1, -(descTop + 28))
	descLbl.Font = Enum.Font.GothamMedium
	descLbl.TextSize = 10
	descLbl.TextWrapped = true
	descLbl.TextXAlignment = Enum.TextXAlignment.Left
	descLbl.TextYAlignment = Enum.TextYAlignment.Top
	descLbl.TextColor3 = COLORS.TextMuted
	descLbl.Text = mapCfg.Description
	descLbl.ZIndex = 14
	descLbl.Parent = card

	local countLbl = Instance.new("TextLabel")
	countLbl.BackgroundTransparency = 1
	countLbl.AnchorPoint = Vector2.new(0, 1)
	countLbl.Position = UDim2.new(0, 8, 1, -7)
	countLbl.Size = UDim2.new(0.55, -8, 0, 18)
	countLbl.Font = Enum.Font.GothamBold
	countLbl.TextSize = 11
	countLbl.TextXAlignment = Enum.TextXAlignment.Left
	countLbl.TextColor3 = COLORS.TextMain
	countLbl.Text = "0 votos"
	countLbl.ZIndex = 14
	countLbl.Parent = card

	local selTag = Instance.new("TextLabel")
	selTag.BackgroundColor3 = mapCfg.AccentColor
	selTag.AnchorPoint = Vector2.new(1, 1)
	selTag.Position = UDim2.new(1, -7, 1, -6)
	selTag.Size = UDim2.fromOffset(48, 18)
	selTag.Font = Enum.Font.GothamBlack
	selTag.TextSize = 9
	selTag.TextColor3 = Color3.fromRGB(14, 18, 24)
	selTag.Text = "✓ VOTO"
	selTag.Visible = false
	selTag.ZIndex = 15
	selTag.Parent = card
	addCorner(selTag, UDim.new(1, 0))

	local mapId = mapCfg.Id
	card.Activated:Connect(function()
		if PhaseValue.Value ~= "Intermission" then
			return
		end
		selectedMapVote = mapId
		CastMapVote:FireServer(mapId)
		refreshVoteCards()
	end)

	table.insert(mapVoteCards, {
		id = mapId,
		button = card,
		stroke = stroke,
		countLabel = countLbl,
		selectedTag = selTag,
		accent = mapCfg.AccentColor,
	})
end

VotesMapBackroomsValue.Changed:Connect(refreshVoteCards)
VotesMapBodegaValue.Changed:Connect(refreshVoteCards)
VotesMapCryoLabValue.Changed:Connect(refreshVoteCards)

survivalCard.button.Activated:Connect(function()
	if PhaseValue.Value ~= "Intermission" then
		return
	end
	selectedVote = "Survival"
	CastModeVote:FireServer("Survival")
	refreshVoteCards()
end)

infectionCard.button.Activated:Connect(function()
	if PhaseValue.Value ~= "Intermission" then
		return
	end
	selectedVote = "Infection"
	CastModeVote:FireServer("Infection")
	refreshVoteCards()
end)

VotesSurvivalValue.Changed:Connect(refreshVoteCards)
VotesInfectionValue.Changed:Connect(refreshVoteCards)
VoteStateUpdated.OnClientEvent:Connect(refreshVoteCards)

--------------------------------------------------------------------------------
-- 2. BOTÓN DE TIENDA (esquina derecha, visible en Intermission y como Ghost)
--------------------------------------------------------------------------------
local shopToggleButton = Instance.new("TextButton")
shopToggleButton.Name = "ShopToggleButton"
shopToggleButton.AutoButtonColor = true
shopToggleButton.BackgroundColor3 = COLORS.Bg
shopToggleButton.BackgroundTransparency = 0.14
shopToggleButton.AnchorPoint = Vector2.new(1, 0)
-- Debajo de los badges de Bananas y Rol de RoundHUD (Y = 62..132)
shopToggleButton.Position = UDim2.new(1, -14, 0, 138)
shopToggleButton.Size = UDim2.fromOffset(124, 34)
shopToggleButton.Font = Enum.Font.GothamBlack
shopToggleButton.TextSize = 12
shopToggleButton.TextColor3 = COLORS.Gold
shopToggleButton.Text = if UserInputService.TouchEnabled then "🛒 TIENDA" else "🛒 TIENDA [B]"
shopToggleButton.Visible = false
shopToggleButton.ZIndex = 14
shopToggleButton.Parent = screenGui
addCorner(shopToggleButton, UDim.new(1, 0))
addStroke(shopToggleButton, COLORS.Gold, 1.4, 0.25)

--------------------------------------------------------------------------------
-- 3. MODAL DE TIENDA (Finishers + Próximamente Equipamiento + Ser Monstruo 29 R$)
--------------------------------------------------------------------------------
local shopModal = Instance.new("Frame")
shopModal.Name = "ShopModal"
shopModal.BackgroundColor3 = COLORS.Bg
shopModal.BackgroundTransparency = 0.05
shopModal.AnchorPoint = Vector2.new(0.5, 0.5)
shopModal.Position = UDim2.fromScale(0.5, 0.52)
shopModal.Size = UDim2.new(0.9, 0, 0, 424)
shopModal.Visible = false
shopModal.ZIndex = 30
shopModal.Parent = screenGui
addCorner(shopModal, UDim.new(0, 16))
addStroke(shopModal, COLORS.Gold, 1.6, 0.25)

local shopConstraint = Instance.new("UISizeConstraint")
shopConstraint.MaxSize = Vector2.new(540, 440)
shopConstraint.Parent = shopModal

-- Encabezado del modal
local shopTitle = Instance.new("TextLabel")
shopTitle.BackgroundTransparency = 1
shopTitle.Position = UDim2.fromOffset(18, 12)
shopTitle.Size = UDim2.new(0.5, 0, 0, 28)
shopTitle.Font = Enum.Font.GothamBlack
shopTitle.TextSize = 18
shopTitle.TextXAlignment = Enum.TextXAlignment.Left
shopTitle.TextColor3 = COLORS.TextMain
shopTitle.Text = "🛒 TIENDA"
shopTitle.ZIndex = 32
shopTitle.Parent = shopModal

local shopBananasLabel = Instance.new("TextLabel")
shopBananasLabel.BackgroundColor3 = COLORS.CardBg
shopBananasLabel.AnchorPoint = Vector2.new(1, 0)
shopBananasLabel.Position = UDim2.new(1, -54, 0, 12)
shopBananasLabel.Size = UDim2.fromOffset(108, 28)
shopBananasLabel.Font = Enum.Font.GothamBlack
shopBananasLabel.TextSize = 13
shopBananasLabel.TextColor3 = COLORS.Gold
shopBananasLabel.Text = "🍌 0"
shopBananasLabel.ZIndex = 32
shopBananasLabel.Parent = shopModal
addCorner(shopBananasLabel, UDim.new(1, 0))
addStroke(shopBananasLabel, COLORS.Gold, 1, 0.45)

local shopCloseBtn = Instance.new("TextButton")
shopCloseBtn.Name = "CloseShop"
shopCloseBtn.Modal = true -- Destraba el ratón automáticamente mientras la tienda esté abierta
shopCloseBtn.BackgroundColor3 = COLORS.CardBg
shopCloseBtn.AnchorPoint = Vector2.new(1, 0)
shopCloseBtn.Position = UDim2.new(1, -14, 0, 12)
shopCloseBtn.Size = UDim2.fromOffset(30, 28)
shopCloseBtn.Font = Enum.Font.GothamBlack
shopCloseBtn.TextSize = 14
shopCloseBtn.TextColor3 = COLORS.TextMuted
shopCloseBtn.Text = "X"
shopCloseBtn.ZIndex = 33
shopCloseBtn.Parent = shopModal
addCorner(shopCloseBtn, UDim.new(1, 0))

-- Barra de pestañas
local tabsBar = Instance.new("Frame")
tabsBar.BackgroundTransparency = 1
tabsBar.Position = UDim2.fromOffset(16, 48)
tabsBar.Size = UDim2.new(1, -32, 0, 32)
tabsBar.ZIndex = 32
tabsBar.Parent = shopModal

local tabsLayout = Instance.new("UIListLayout")
tabsLayout.FillDirection = Enum.FillDirection.Horizontal
tabsLayout.Padding = UDim.new(0, 8)
tabsLayout.Parent = tabsBar

local function createTabButton(text: string): TextButton
	local btn = Instance.new("TextButton")
	btn.AutoButtonColor = false
	btn.Modal = true
	btn.BackgroundColor3 = COLORS.CardBg
	btn.Size = UDim2.new(0.5, -4, 1, 0)
	btn.Font = Enum.Font.GothamBold
	btn.TextSize = 13
	btn.TextColor3 = COLORS.TextMain
	btn.Text = text
	btn.ZIndex = 33
	btn.Parent = tabsBar
	addCorner(btn, UDim.new(0, 10))
	return btn
end

local finishersTabBtn = createTabButton("✨ Finishers")
local equipmentTabBtn = createTabButton("🔧 Equipamiento")

-- Banner destacado "Ser Monstruo la próxima ronda (29 R$)"
local nextMonsterBanner = Instance.new("Frame")
nextMonsterBanner.Name = "NextMonsterBanner"
nextMonsterBanner.BackgroundColor3 = Color3.fromRGB(48, 22, 32)
nextMonsterBanner.Position = UDim2.fromOffset(16, 88)
nextMonsterBanner.Size = UDim2.new(1, -32, 0, 52)
nextMonsterBanner.ZIndex = 32
nextMonsterBanner.Parent = shopModal
addCorner(nextMonsterBanner, UDim.new(0, 12))
addStroke(nextMonsterBanner, COLORS.Danger, 1.4, 0.25)

local nextMonsterTitle = Instance.new("TextLabel")
nextMonsterTitle.BackgroundTransparency = 1
nextMonsterTitle.Position = UDim2.fromOffset(12, 6)
nextMonsterTitle.Size = UDim2.new(1, -152, 0, 20)
nextMonsterTitle.Font = Enum.Font.GothamBlack
nextMonsterTitle.TextSize = 13
nextMonsterTitle.TextXAlignment = Enum.TextXAlignment.Left
nextMonsterTitle.TextColor3 = COLORS.TextMain
nextMonsterTitle.Text = "👹 Ser Monstruo la próxima ronda"
nextMonsterTitle.ZIndex = 33
nextMonsterTitle.Parent = nextMonsterBanner

local nextMonsterSub = Instance.new("TextLabel")
nextMonsterSub.BackgroundTransparency = 1
nextMonsterSub.Position = UDim2.fromOffset(12, 26)
nextMonsterSub.Size = UDim2.new(1, -152, 0, 18)
nextMonsterSub.Font = Enum.Font.GothamSemibold
nextMonsterSub.TextSize = 11
nextMonsterSub.TextXAlignment = Enum.TextXAlignment.Left
nextMonsterSub.TextColor3 = COLORS.TextMuted
nextMonsterSub.Text = "Asegura el rol de Monstruo Principal en la siguiente partida"
nextMonsterSub.ZIndex = 33
nextMonsterSub.Parent = nextMonsterBanner

local nextMonsterBtn = Instance.new("TextButton")
nextMonsterBtn.Name = "BuyNextMonster"
nextMonsterBtn.Modal = true
nextMonsterBtn.BackgroundColor3 = COLORS.Danger
nextMonsterBtn.AnchorPoint = Vector2.new(1, 0.5)
nextMonsterBtn.Position = UDim2.new(1, -10, 0.5, 0)
nextMonsterBtn.Size = UDim2.fromOffset(124, 34)
nextMonsterBtn.Font = Enum.Font.GothamBlack
nextMonsterBtn.TextSize = 12
nextMonsterBtn.TextColor3 = Color3.new(1, 1, 1)
nextMonsterBtn.Text = "COMPRAR · 29 R$"
nextMonsterBtn.ZIndex = 34
nextMonsterBtn.Parent = nextMonsterBanner
addCorner(nextMonsterBtn, UDim.new(0, 9))

-- Contenedor Pestaña Finishers (ScrollingFrame)
local finishersScroll = Instance.new("ScrollingFrame")
finishersScroll.Name = "FinishersList"
finishersScroll.BackgroundTransparency = 1
finishersScroll.BorderSizePixel = 0
finishersScroll.Position = UDim2.fromOffset(16, 148)
finishersScroll.Size = UDim2.new(1, -32, 1, -162)
finishersScroll.CanvasSize = UDim2.fromOffset(0, 0)
finishersScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
finishersScroll.ScrollBarThickness = 5
finishersScroll.ScrollBarImageColor3 = COLORS.Stroke
finishersScroll.ZIndex = 32
finishersScroll.Parent = shopModal

local finishersLayout = Instance.new("UIListLayout")
finishersLayout.FillDirection = Enum.FillDirection.Vertical
finishersLayout.Padding = UDim.new(0, 8)
finishersLayout.Parent = finishersScroll
addPadding(finishersScroll, 0, 6, 2, 6)

-- Contenedor Pestaña Equipamiento Táctico (Bloque 5)
local equipmentPanel = Instance.new("Frame")
equipmentPanel.Name = "EquipmentPanel"
equipmentPanel.BackgroundTransparency = 1
equipmentPanel.Position = UDim2.fromOffset(16, 88)
equipmentPanel.Size = UDim2.new(1, -32, 1, -102)
equipmentPanel.Visible = false
equipmentPanel.ZIndex = 32
equipmentPanel.Parent = shopModal

local equipHintBanner = Instance.new("TextLabel")
equipHintBanner.Name = "EquipHint"
equipHintBanner.BackgroundColor3 = COLORS.CardBg
equipHintBanner.Size = UDim2.new(1, 0, 0, 30)
equipHintBanner.Font = Enum.Font.GothamSemibold
equipHintBanner.TextSize = 11
equipHintBanner.TextColor3 = COLORS.TextMuted
equipHintBanner.Text = "💡 Consumibles por ronda. Si sales Monstruo, tus Bananas se reembolsan."
equipHintBanner.ZIndex = 33
equipHintBanner.Parent = equipmentPanel
addCorner(equipHintBanner, UDim.new(0, 9))
addStroke(equipHintBanner, COLORS.Stroke, 1, 0.45)

local equipmentScroll = Instance.new("ScrollingFrame")
equipmentScroll.Name = "EquipmentList"
equipmentScroll.BackgroundTransparency = 1
equipmentScroll.BorderSizePixel = 0
equipmentScroll.Position = UDim2.fromOffset(0, 38)
equipmentScroll.Size = UDim2.new(1, 0, 1, -38)
equipmentScroll.CanvasSize = UDim2.fromOffset(0, 0)
equipmentScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
equipmentScroll.ScrollBarThickness = 5
equipmentScroll.ScrollBarImageColor3 = COLORS.Stroke
equipmentScroll.ZIndex = 32
equipmentScroll.Parent = equipmentPanel

local equipmentLayout = Instance.new("UIListLayout")
equipmentLayout.FillDirection = Enum.FillDirection.Vertical
equipmentLayout.Padding = UDim.new(0, 10)
equipmentLayout.Parent = equipmentScroll
addPadding(equipmentScroll, 0, 6, 2, 6)

--------------------------------------------------------------------------------
-- Construcción de tarjetas de Finishers
--------------------------------------------------------------------------------
type FinisherRowRefs = {
	id: string,
	price: number,
	accent: Color3,
	actionBtn: TextButton,
	stroke: UIStroke,
}

type EquipmentRowRefs = {
	id: string,
	price: number,
	maxTotalAmmo: number?,
	accent: Color3,
	statusLabel: TextLabel,
	actionBtn: TextButton,
	stroke: UIStroke,
}

local finisherRows: { FinisherRowRefs } = {}
local equipmentRows: { EquipmentRowRefs } = {}

local function isAliveSurvivorMidRound(): boolean
	local phase = PhaseValue.Value
	if phase ~= "Hiding" and phase ~= "Playing" then
		return false
	end
	if LocalPlayer:GetAttribute("Role") ~= "Survivor" or LocalPlayer:GetAttribute("IsGhost") == true then
		return false
	end
	local char = LocalPlayer.Character
	local hum = if char then char:FindFirstChildOfClass("Humanoid") else nil
	return hum ~= nil and hum.Health > 0
end

local function isGhostInRound(): boolean
	return LocalPlayer:GetAttribute("Role") == "Ghost" and LocalPlayer:GetAttribute("IsGhost") == true
end

local function refreshShopUI()
	local bananas = getLocalBananas()
	local phase = PhaseValue.Value
	local inMidRoundSurvivor = isAliveSurvivorMidRound()
	local finishersAllowed = (phase == "Intermission") or isGhostInRound()

	-- Si somos Sobreviviente en partida, forzamos pestaña Equipamiento (Finishers solo Intermission/Ghost)
	if inMidRoundSurvivor and not finishersAllowed then
		activeTab = "Equipment"
	end

	shopBananasLabel.Text = ("🍌 %d"):format(bananas)

	-- Pestañas
	finishersTabBtn.Visible = finishersAllowed
	equipmentTabBtn.Size = if finishersAllowed then UDim2.new(0.5, -4, 1, 0) else UDim2.fromScale(1, 1)

	local isFinishersTab = (activeTab == "Finishers") and finishersAllowed
	finishersTabBtn.BackgroundColor3 = if isFinishersTab then COLORS.Gold else COLORS.CardBg
	finishersTabBtn.TextColor3 = if isFinishersTab then Color3.fromRGB(16, 18, 24) else COLORS.TextMuted
	equipmentTabBtn.BackgroundColor3 = if not isFinishersTab then COLORS.Gold else COLORS.CardBg
	equipmentTabBtn.TextColor3 = if not isFinishersTab then Color3.fromRGB(16, 18, 24) else COLORS.TextMuted

	nextMonsterBanner.Visible = isFinishersTab
	finishersScroll.Visible = isFinishersTab
	equipmentPanel.Visible = not isFinishersTab

	-- Texto contextual en Equipamiento
	if phase == "Intermission" then
		equipHintBanner.Text = "💡 Pre-ronda: si sales elegido Monstruo, tus Bananas se reembolsan."
	elseif inMidRoundSurvivor then
		equipHintBanner.Text = "⚡ Compra táctica en vivo: se equipa al instante con tus Bananas."
	else
		equipHintBanner.Text = "👻 Los Fantasmas no pueden comprar equipamiento de Sobreviviente."
	end

	-- Estado de "Ser Monstruo la próxima ronda"
	local reservedName = NextMonsterNameValue.Value
	if reservedName ~= "" then
		nextMonsterSub.Text = ("Reservado por: %s"):format(reservedName)
		nextMonsterBtn.Text = if reservedName == LocalPlayer.DisplayName then "✓ RESERVADO" else "OCUPADO"
		nextMonsterBtn.BackgroundColor3 = if reservedName == LocalPlayer.DisplayName then COLORS.Success else COLORS.CardHover
		nextMonsterBtn.TextColor3 = if reservedName == LocalPlayer.DisplayName then Color3.fromRGB(14, 18, 24) else COLORS.TextMuted
	elseif nextMonsterPending then
		nextMonsterBtn.Text = "Procesando..."
		nextMonsterBtn.BackgroundColor3 = COLORS.CardHover
		nextMonsterBtn.TextColor3 = COLORS.TextMain
	else
		nextMonsterSub.Text = "Asegura el rol de Monstruo Principal en la siguiente partida"
		nextMonsterBtn.Text = "COMPRAR · 29 R$"
		nextMonsterBtn.BackgroundColor3 = COLORS.Danger
		nextMonsterBtn.TextColor3 = Color3.new(1, 1, 1)
	end

	-- Estado de los 5 Finishers
	local owned = parseOwnedFinishers()
	local equippedAttr = LocalPlayer:GetAttribute("EquippedFinisher")
	local equippedId = if typeof(equippedAttr) == "string" then equippedAttr else GameConfig.DEFAULT_FINISHER_ID

	for _, row in finisherRows do
		local isOwned = owned[row.id] == true
		local isEquipped = (equippedId == row.id)

		if isEquipped then
			row.actionBtn.Text = "✓ EQUIPADO"
			row.actionBtn.BackgroundColor3 = COLORS.Success
			row.actionBtn.TextColor3 = Color3.fromRGB(12, 20, 16)
			row.stroke.Color = COLORS.Success
			row.stroke.Transparency = 0.1
		elseif isOwned then
			row.actionBtn.Text = "EQUIPAR"
			row.actionBtn.BackgroundColor3 = COLORS.CardHover
			row.actionBtn.TextColor3 = COLORS.TextMain
			row.stroke.Color = row.accent
			row.stroke.Transparency = 0.45
		else
			local canAfford = bananas >= row.price
			row.actionBtn.Text = if row.price == 0 then "GRATIS" else ("🍌 %d"):format(row.price)
			row.actionBtn.BackgroundColor3 = if canAfford then COLORS.Gold else Color3.fromRGB(45, 48, 62)
			row.actionBtn.TextColor3 = if canAfford then Color3.fromRGB(16, 18, 24) else COLORS.TextMuted
			row.stroke.Color = COLORS.Stroke
			row.stroke.Transparency = 0.45
		end
	end

	-- Estado de los 3 artículos de Equipamiento Táctico
	local canBuyEquipmentNow = (phase == "Intermission") or inMidRoundSurvivor
	local pendingAmmoAttr = LocalPlayer:GetAttribute("PendingExtraAmmo")
	local pendingAmmo = if typeof(pendingAmmoAttr) == "number" then pendingAmmoAttr else 0
	local freezeAmmoAttr = LocalPlayer:GetAttribute("FreezeAmmo")
	local liveAmmo = if typeof(freezeAmmoAttr) == "number" then freezeAmmoAttr else 0

	local hasNV = if phase == "Intermission"
		then (LocalPlayer:GetAttribute("PendingNightVision") == true)
		else (LocalPlayer:GetAttribute("HasNightVision") == true)
	local hasPEM = if phase == "Intermission"
		then (LocalPlayer:GetAttribute("PendingEMPInhibitor") == true)
		else (LocalPlayer:GetAttribute("HasEMPInhibitor") == true)

	for _, row in equipmentRows do
		if row.id == "ExtraAmmo" then
			local maxCap = row.maxTotalAmmo or 4
			local currentCount = if phase == "Intermission"
				then math.min(maxCap, GameConfig.FREEZE_GUN_AMMO + pendingAmmo)
				else math.min(maxCap, liveAmmo)
			local atCap = currentCount >= maxCap

			row.statusLabel.Text = ("Stock: %d / %d"):format(currentCount, maxCap)
			if atCap then
				row.actionBtn.Text = ("Máx. %d/%d"):format(maxCap, maxCap)
				row.actionBtn.BackgroundColor3 = COLORS.Success
				row.actionBtn.TextColor3 = Color3.fromRGB(12, 20, 16)
				row.stroke.Color = COLORS.Success
				row.stroke.Transparency = 0.15
			elseif not canBuyEquipmentNow then
				row.actionBtn.Text = "No disp."
				row.actionBtn.BackgroundColor3 = Color3.fromRGB(45, 48, 62)
				row.actionBtn.TextColor3 = COLORS.TextMuted
				row.stroke.Color = COLORS.Stroke
				row.stroke.Transparency = 0.45
			else
				local canAfford = bananas >= row.price
				row.actionBtn.Text = ("🍌 %d"):format(row.price)
				row.actionBtn.BackgroundColor3 = if canAfford then COLORS.Gold else Color3.fromRGB(45, 48, 62)
				row.actionBtn.TextColor3 = if canAfford then Color3.fromRGB(16, 18, 24) else COLORS.TextMuted
				row.stroke.Color = row.accent
				row.stroke.Transparency = 0.4
			end
		else
			local alreadyOwned = if row.id == "NightVision" then hasNV else hasPEM
			row.statusLabel.Text = if alreadyOwned then "En mochila" else "1 por ronda"

			if alreadyOwned then
				row.actionBtn.Text = "✓ EN MOCHILA"
				row.actionBtn.BackgroundColor3 = COLORS.Success
				row.actionBtn.TextColor3 = Color3.fromRGB(12, 20, 16)
				row.stroke.Color = COLORS.Success
				row.stroke.Transparency = 0.15
			elseif not canBuyEquipmentNow then
				row.actionBtn.Text = "No disp."
				row.actionBtn.BackgroundColor3 = Color3.fromRGB(45, 48, 62)
				row.actionBtn.TextColor3 = COLORS.TextMuted
				row.stroke.Color = COLORS.Stroke
				row.stroke.Transparency = 0.45
			else
				local canAfford = bananas >= row.price
				row.actionBtn.Text = ("🍌 %d"):format(row.price)
				row.actionBtn.BackgroundColor3 = if canAfford then COLORS.Gold else Color3.fromRGB(45, 48, 62)
				row.actionBtn.TextColor3 = if canAfford then Color3.fromRGB(16, 18, 24) else COLORS.TextMuted
				row.stroke.Color = row.accent
				row.stroke.Transparency = 0.4
			end
		end
	end
end

for _, finisher in GameConfig.FINISHERS do
	local card = Instance.new("Frame")
	card.Name = "Finisher_" .. finisher.Id
	card.BackgroundColor3 = COLORS.CardBg
	card.Size = UDim2.new(1, 0, 0, 62)
	card.ZIndex = 33
	card.Parent = finishersScroll
	addCorner(card, UDim.new(0, 11))
	local stroke = addStroke(card, COLORS.Stroke, 1.3, 0.45)

	local accentBar = Instance.new("Frame")
	accentBar.BackgroundColor3 = finisher.AccentColor
	accentBar.BorderSizePixel = 0
	accentBar.Position = UDim2.fromOffset(8, 10)
	accentBar.Size = UDim2.new(0, 4, 1, -20)
	accentBar.ZIndex = 34
	accentBar.Parent = card
	addCorner(accentBar, UDim.new(1, 0))

	local nameLabel = Instance.new("TextLabel")
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.fromOffset(20, 8)
	nameLabel.Size = UDim2.new(1, -148, 0, 20)
	nameLabel.Font = Enum.Font.GothamBlack
	nameLabel.TextSize = 14
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	nameLabel.TextColor3 = COLORS.TextMain
	nameLabel.Text = finisher.Name
	nameLabel.ZIndex = 34
	nameLabel.Parent = card

	local descLabel = Instance.new("TextLabel")
	descLabel.BackgroundTransparency = 1
	descLabel.Position = UDim2.fromOffset(20, 28)
	descLabel.Size = UDim2.new(1, -148, 0, 28)
	descLabel.Font = Enum.Font.GothamMedium
	descLabel.TextSize = 11
	descLabel.TextWrapped = true
	descLabel.TextXAlignment = Enum.TextXAlignment.Left
	descLabel.TextYAlignment = Enum.TextYAlignment.Top
	descLabel.TextColor3 = COLORS.TextMuted
	descLabel.Text = finisher.Description
	descLabel.ZIndex = 34
	descLabel.Parent = card

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "ActionButton"
	actionBtn.Modal = true
	actionBtn.BackgroundColor3 = COLORS.Gold
	actionBtn.AnchorPoint = Vector2.new(1, 0.5)
	actionBtn.Position = UDim2.new(1, -10, 0.5, 0)
	actionBtn.Size = UDim2.fromOffset(112, 34)
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextSize = 12
	actionBtn.TextColor3 = Color3.fromRGB(16, 18, 24)
	actionBtn.Text = "COMPRAR"
	actionBtn.ZIndex = 35
	actionBtn.Parent = card
	addCorner(actionBtn, UDim.new(0, 9))

	local finisherId = finisher.Id
	actionBtn.Activated:Connect(function()
		if shopBusy then
			return
		end
		local owned = parseOwnedFinishers()
		local equipped = LocalPlayer:GetAttribute("EquippedFinisher")
		if equipped == finisherId then
			return
		end
		shopBusy = true
		actionBtn.Text = "..."
		local action = if owned[finisherId] == true then "Equip" else "Buy"
		task.spawn(function()
			pcall(function()
				ShopAction:InvokeServer(action, finisherId)
			end)
			shopBusy = false
			refreshShopUI()
		end)
	end)

	table.insert(finisherRows, {
		id = finisher.Id,
		price = finisher.Price,
		accent = finisher.AccentColor,
		actionBtn = actionBtn,
		stroke = stroke,
	})
end

-- Construcción de las 3 tarjetas de Equipamiento Táctico de Ronda
for _, eq in GameConfig.EQUIPMENT do
	local card = Instance.new("Frame")
	card.Name = "Equipment_" .. eq.Id
	card.BackgroundColor3 = COLORS.CardBg
	card.Size = UDim2.new(1, 0, 0, 74)
	card.ZIndex = 33
	card.Parent = equipmentScroll
	addCorner(card, UDim.new(0, 11))
	local stroke = addStroke(card, COLORS.Stroke, 1.3, 0.45)

	local accentBar = Instance.new("Frame")
	accentBar.BackgroundColor3 = eq.AccentColor
	accentBar.BorderSizePixel = 0
	accentBar.Position = UDim2.fromOffset(8, 10)
	accentBar.Size = UDim2.new(0, 4, 1, -20)
	accentBar.ZIndex = 34
	accentBar.Parent = card
	addCorner(accentBar, UDim.new(1, 0))

	local nameLabel = Instance.new("TextLabel")
	nameLabel.BackgroundTransparency = 1
	nameLabel.Position = UDim2.fromOffset(20, 8)
	nameLabel.Size = UDim2.new(1, -148, 0, 20)
	nameLabel.Font = Enum.Font.GothamBlack
	nameLabel.TextSize = 14
	nameLabel.TextXAlignment = Enum.TextXAlignment.Left
	nameLabel.TextColor3 = COLORS.TextMain
	nameLabel.Text = eq.Name
	nameLabel.ZIndex = 34
	nameLabel.Parent = card

	local descLabel = Instance.new("TextLabel")
	descLabel.BackgroundTransparency = 1
	descLabel.Position = UDim2.fromOffset(20, 28)
	descLabel.Size = UDim2.new(1, -148, 0, 38)
	descLabel.Font = Enum.Font.GothamMedium
	descLabel.TextSize = 11
	descLabel.TextWrapped = true
	descLabel.TextXAlignment = Enum.TextXAlignment.Left
	descLabel.TextYAlignment = Enum.TextYAlignment.Top
	descLabel.TextColor3 = COLORS.TextMuted
	descLabel.Text = eq.Description
	descLabel.ZIndex = 34
	descLabel.Parent = card

	local statusLabel = Instance.new("TextLabel")
	statusLabel.BackgroundTransparency = 1
	statusLabel.AnchorPoint = Vector2.new(1, 0)
	statusLabel.Position = UDim2.new(1, -12, 0, 7)
	statusLabel.Size = UDim2.fromOffset(112, 16)
	statusLabel.Font = Enum.Font.GothamBold
	statusLabel.TextSize = 10
	statusLabel.TextXAlignment = Enum.TextXAlignment.Right
	statusLabel.TextColor3 = eq.AccentColor
	statusLabel.Text = ""
	statusLabel.ZIndex = 34
	statusLabel.Parent = card

	local actionBtn = Instance.new("TextButton")
	actionBtn.Name = "BuyEquipmentButton"
	actionBtn.Modal = true
	actionBtn.BackgroundColor3 = COLORS.Gold
	actionBtn.AnchorPoint = Vector2.new(1, 1)
	actionBtn.Position = UDim2.new(1, -10, 1, -10)
	actionBtn.Size = UDim2.fromOffset(112, 34)
	actionBtn.Font = Enum.Font.GothamBlack
	actionBtn.TextSize = 12
	actionBtn.TextColor3 = Color3.fromRGB(16, 18, 24)
	actionBtn.Text = ("🍌 %d"):format(eq.Price)
	actionBtn.ZIndex = 35
	actionBtn.Parent = card
	addCorner(actionBtn, UDim.new(0, 9))

	local itemId = eq.Id
	actionBtn.Activated:Connect(function()
		if shopBusy then
			return
		end
		shopBusy = true
		actionBtn.Text = "..."
		task.spawn(function()
			pcall(function()
				ShopAction:InvokeServer("BuyEquipment", itemId)
			end)
			shopBusy = false
			refreshShopUI()
		end)
	end)

	table.insert(equipmentRows, {
		id = eq.Id,
		price = eq.Price,
		maxTotalAmmo = eq.MaxTotalAmmo,
		accent = eq.AccentColor,
		statusLabel = statusLabel,
		actionBtn = actionBtn,
		stroke = stroke,
	})
end

--------------------------------------------------------------------------------
-- Apertura/Cierre de Tienda, Pestañas y Compra de NextMonster
--------------------------------------------------------------------------------
local function canOpenShop(): boolean
	if PhaseValue.Value == "Intermission" then
		return true
	end
	if isGhostInRound() then
		return true
	end
	return isAliveSurvivorMidRound()
end

local function setShopModalOpen(open: boolean)
	local targetOpen = open and canOpenShop()
	if targetOpen and isAliveSurvivorMidRound() and PhaseValue.Value ~= "Intermission" then
		-- Durante Hiding/Playing, el Sobreviviente abre directo en Equipamiento
		activeTab = "Equipment"
	end
	if shopIsOpen ~= targetOpen then
		shopIsOpen = targetOpen
		SetShopOpen:FireServer(shopIsOpen)
	end
	shopModal.Visible = shopIsOpen
	-- Ocultar panel de votación mientras navegas la tienda para no solapar
	votePanel.Visible = (PhaseValue.Value == "Intermission") and not shopIsOpen
	if shopIsOpen then
		refreshShopUI()
	end
end

local function refreshVisibility()
	local phase = PhaseValue.Value
	local shopAllowed = canOpenShop()
	shopToggleButton.Visible = shopAllowed

	if isAliveSurvivorMidRound() then
		shopToggleButton.Text = if UserInputService.TouchEnabled then "🎒 EQUIPO" else "🎒 EQUIPO [B]"
	else
		shopToggleButton.Text = if UserInputService.TouchEnabled then "🛒 TIENDA" else "🛒 TIENDA [B]"
	end

	if phase ~= "Intermission" then
		selectedVote = nil
		selectedMapVote = nil
	end

	if not shopAllowed and shopIsOpen then
		setShopModalOpen(false)
	else
		votePanel.Visible = (phase == "Intermission") and not shopIsOpen
	end

	refreshVoteCards()
	if shopIsOpen then
		refreshShopUI()
	end
end

shopToggleButton.Activated:Connect(function()
	setShopModalOpen(not shopIsOpen)
end)

shopCloseBtn.Activated:Connect(function()
	setShopModalOpen(false)
end)

finishersTabBtn.Activated:Connect(function()
	activeTab = "Finishers"
	refreshShopUI()
end)

equipmentTabBtn.Activated:Connect(function()
	activeTab = "Equipment"
	refreshShopUI()
end)

nextMonsterBtn.Activated:Connect(function()
	if nextMonsterPending or NextMonsterNameValue.Value ~= "" then
		return
	end
	nextMonsterPending = true
	refreshShopUI()
	RequestNextMonster:FireServer()
end)

OfferResult.OnClientEvent:Connect(function(payload: any)
	if typeof(payload) == "table" and payload.OfferType == "NextMonster" then
		nextMonsterPending = false
		refreshShopUI()
	end
end)

-- Tecla [B] en PC para abrir/cerrar tienda cómodamente en Intermission o como Ghost
UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
	if gameProcessed or UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.B and canOpenShop() then
		setShopModalOpen(not shopIsOpen)
	elseif input.KeyCode == Enum.KeyCode.Escape and shopIsOpen then
		setShopModalOpen(false)
	end
end)

--------------------------------------------------------------------------------
-- Suscripciones reactivas
--------------------------------------------------------------------------------
PhaseValue.Changed:Connect(refreshVisibility)
NextMonsterNameValue.Changed:Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("Role"):Connect(refreshVisibility)
LocalPlayer:GetAttributeChangedSignal("IsGhost"):Connect(refreshVisibility)
LocalPlayer:GetAttributeChangedSignal("EquippedFinisher"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("OwnedFinishersJSON"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("PendingExtraAmmo"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("PendingNightVision"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("PendingEMPInhibitor"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("FreezeAmmo"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("HasNightVision"):Connect(refreshShopUI)
LocalPlayer:GetAttributeChangedSignal("HasEMPInhibitor"):Connect(refreshShopUI)

task.spawn(function()
	local ls = LocalPlayer:WaitForChild("leaderstats", 30)
	local bananas = if ls then ls:WaitForChild("Bananas", 15) else nil
	if bananas and bananas:IsA("IntValue") then
		bananas.Changed:Connect(refreshShopUI)
		refreshShopUI()
	end
end)

refreshVisibility()
refreshShopUI()
