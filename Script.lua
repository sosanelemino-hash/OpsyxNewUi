--// Services-v0.0.1
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

--// Clean Re-Execution
local UIParent = (gethui and gethui()) or CoreGui
local OldGui = UIParent:FindFirstChild("LunyxESP_UI")
if OldGui then
	OldGui:Destroy()
end

if typeof(_G.LunyxCombatESP_Cleanup) == "function" then
	pcall(_G.LunyxCombatESP_Cleanup)
	_G.LunyxCombatESP_Cleanup = nil
end

local hasMouseRel = (typeof(mousemoverel) == "function")

if not (Drawing and Drawing.new) then
	warn("[Lunyx] Drawing library not available in this executor; nothing was created")
	return
end

--// Configuration
local Config = {
	Enabled = true,
	TeamCheck = false,
	WallCheck = false,
	EspVisInterval = 0.08,
	MaxDistance = 1200,
	ESPInterval = 0, -- every frame; a 60 Hz cap makes boxes lag the camera on faster displays
	ToggleKey = Enum.KeyCode.RightShift,

	Box = {
		Enabled = true,
		Color = Color3.fromRGB(115, 175, 255),
		OutlineColor = Color3.fromRGB(8, 10, 14),
		Thickness = 1,
		WidthRatio = 0.56,
	},
	HealthBar = {
		Enabled = true,
		HighColor = Color3.fromRGB(70, 235, 145),
		LowColor = Color3.fromRGB(245, 70, 95),
		BackgroundColor = Color3.fromRGB(12, 14, 20),
		Width = 2,
		Padding = 4,
	},
	Name = {
		Enabled = true,
		UseDisplayName = true,
		Color = Color3.fromRGB(242, 246, 255),
		Size = 13,
	},
	Distance = {
		Enabled = true,
		Color = Color3.fromRGB(155, 168, 195),
		Size = 12,
	},

	Aimbot = {
		Enabled = true,
		HoldKey = Enum.UserInputType.MouseButton2,
		AimPart = "Head", -- "Head" or "HumanoidRootPart"
		SteerMode = hasMouseRel and "MouseRel" or "CFrame",
		MaxRange = 1200,
		FOV = 180,
		Smoothness = 0.28,
		Jitter = 0.02,
		Prediction = 0.08,
		VisibilityCheck = true, -- wall check for aimbot
		VisInterval = 0.08,
		DeadzonePx = 1.0,
		ShowFOV = true,
		MouseScale = 1.0, -- UNCALIBRATED: pixels sent per pixel of screen error; depends on in-game sensitivity
	},
}

--// Game Adapter: Apocalypse Rising 2
-- Every game-specific value lives here. nil = UNKNOWN, and the code falls back to
-- standard Humanoid behaviour. Nothing below has been confirmed against the live game.
local Adapter = {
	PlaceId = 863266079, -- [from your link] place id in the game URL; the game may use other places too
	HealthAttribute = nil, -- UNKNOWN: character attribute holding health, if the game doesn't use Humanoid.Health
	MaxHealthAttribute = nil, -- UNKNOWN: matching max-health attribute; if nil, the highest seen value is used
	CustomReadHealth = nil, -- UNKNOWN: function(character, player) -> hp, maxHp
}

if game.PlaceId ~= Adapter.PlaceId then
	warn(("[Lunyx] PlaceId %d differs from the configured %d; check Adapter values"):format(game.PlaceId, Adapter.PlaceId))
end

-- Returns health, maxHealth, or nil when health can't be read (counts as invalid target).
local function ReadHealth(entry)
	local char = entry.Character
	if not char then
		return nil
	end

	local hp, maxHp
	if Adapter.CustomReadHealth then
		local ok, h, m = pcall(Adapter.CustomReadHealth, char, entry.Player)
		if not ok then
			return nil
		end
		hp, maxHp = h, m
	elseif Adapter.HealthAttribute then
		hp = char:GetAttribute(Adapter.HealthAttribute)
		maxHp = Adapter.MaxHealthAttribute and char:GetAttribute(Adapter.MaxHealthAttribute)
	else
		local hum = entry.Humanoid
		if not hum then
			return nil
		end
		return hum.Health, hum.MaxHealth
	end

	if typeof(hp) ~= "number" or hp ~= hp then
		return nil
	end
	if typeof(maxHp) ~= "number" or maxHp <= 0 then
		entry.PeakHp = math.max(entry.PeakHp or 0, hp)
		maxHp = math.max(entry.PeakHp, 1)
	end
	return hp, maxHp
end

-- Run _G.LunyxDumpCharacter("PlayerName") to print a character's attributes and hierarchy
-- to the executor console, to fill in the UNKNOWN values above. No argument lists players.
_G.LunyxDumpCharacter = function(playerName)
	if not playerName then
		for _, p in ipairs(Players:GetPlayers()) do
			print("player", p.Name)
		end
		return
	end
	local p = Players:FindFirstChild(playerName)
	local char = p and p.Character
	if not char then
		warn("[Lunyx] no character found for " .. tostring(playerName))
		return
	end
	print("== character attributes")
	for k, v in pairs(char:GetAttributes()) do
		print("attr", k, v)
	end
	print("== player attributes")
	for k, v in pairs(p:GetAttributes()) do
		print("attr", k, v)
	end
	print("== character descendants")
	for _, d in ipairs(char:GetDescendants()) do
		local extra = ""
		if d:IsA("ValueBase") then
			extra = " = " .. tostring(d.Value)
		elseif d:IsA("Humanoid") then
			extra = (" Health=%s MaxHealth=%s RigType=%s"):format(tostring(d.Health), tostring(d.MaxHealth), tostring(d.RigType))
		end
		print(d.ClassName, d:GetFullName() .. extra)
	end
	print("== player value objects")
	for _, d in ipairs(p:GetDescendants()) do
		if d:IsA("ValueBase") then
			print(d.ClassName, d:GetFullName() .. " = " .. tostring(d.Value))
		end
	end
end

--// Shared Raycast Filter
local RayParams = RaycastParams.new()
RayParams.FilterType = Enum.RaycastFilterType.Exclude
RayParams.IgnoreWater = true

local RayIgnore = {}

-- Steps through invisible / non-collidable parts, capped at 3 hops.
local function HasLineOfSight(originPos, targetPos, targetCharacter)
	table.clear(RayIgnore)
	if LocalPlayer.Character then
		RayIgnore[#RayIgnore + 1] = LocalPlayer.Character
	end
	if Camera then
		RayIgnore[#RayIgnore + 1] = Camera
	end
	RayParams.FilterDescendantsInstances = RayIgnore
	for _ = 1, 3 do
		local delta = targetPos - originPos
		if delta.Magnitude <= 0.001 then
			return true
		end
		local result = workspace:Raycast(originPos, delta, RayParams)
		if not result then
			return true
		end
		local hit = result.Instance
		if hit:IsDescendantOf(targetCharacter) then
			return true
		end
		if hit.Transparency < 0.9 and hit.CanCollide then
			return false
		end
		RayIgnore[#RayIgnore + 1] = hit
		RayParams.FilterDescendantsInstances = RayIgnore
		originPos = result.Position
	end
	return false
end

--// Shared state (declared before any function that touches it)
local StickyEntry = nil
local WindowFocused = true

--// Player & Rig Cache
local PlayerCache = {}
local ESPCache = {}

local function RecomputeRigBounds(entry)
	local char = entry.Character
	local hum = entry.Humanoid
	local head = entry.Head
	local root = entry.RootPart
	if not char or not root then
		return
	end

	local topOffset = 2.35
	local bottomOffset = -2.7

	if head and head:IsA("BasePart") then
		local headTopY = (head.Position.Y - root.Position.Y) + (head.Size.Y * 0.5) + 0.2
		topOffset = math.clamp(headTopY, 0.8, 5.0)
	end

	if hum and hum.RigType == Enum.HumanoidRigType.R15 and hum.HipHeight > 0 then
		bottomOffset = math.clamp(-(hum.HipHeight + 0.85), -6.0, -0.8)
	elseif hum and hum.RigType == Enum.HumanoidRigType.R6 then
		bottomOffset = -2.85
	end

	entry.TopOffsetY = topOffset
	entry.BottomOffsetY = bottomOffset
end

local function BindCharacter(player, entry, character)
	if entry.CharConns then
		for _, conn in ipairs(entry.CharConns) do
			conn:Disconnect()
		end
	end
	entry.CharConns = {}
	entry.Character = character
	entry.Humanoid = character and character:FindFirstChildOfClass("Humanoid") or nil
	entry.RootPart = character and character:FindFirstChild("HumanoidRootPart") or nil
	entry.Head = character and character:FindFirstChild("Head") or nil
	entry.LastAimVisResult = true
	entry.LastAimVisTime = 0
	entry.LastEspVisResult = true
	entry.LastEspVisTime = 0
	entry.LastHpRatio = -1
	entry.LastStuds = -1
	entry.PeakHp = nil

	if not character then
		return
	end

	RecomputeRigBounds(entry)

	table.insert(entry.CharConns, character.ChildAdded:Connect(function(child)
		if child:IsA("Humanoid") then
			entry.Humanoid = child
			RecomputeRigBounds(entry)
		elseif child.Name == "HumanoidRootPart" and child:IsA("BasePart") then
			entry.RootPart = child
			RecomputeRigBounds(entry)
		elseif child.Name == "Head" and child:IsA("BasePart") then
			entry.Head = child
			RecomputeRigBounds(entry)
		end
	end))

	table.insert(entry.CharConns, character.ChildRemoved:Connect(function(child)
		if child == entry.Humanoid then
			entry.Humanoid = character:FindFirstChildOfClass("Humanoid")
		elseif child == entry.RootPart then
			entry.RootPart = character:FindFirstChild("HumanoidRootPart")
		elseif child == entry.Head then
			entry.Head = character:FindFirstChild("Head")
		end
	end))
end

--// Drawing Pool
local FOVCircle = Drawing.new("Circle")
FOVCircle.Thickness = 1.5
FOVCircle.NumSides = 32
FOVCircle.Filled = false
FOVCircle.Color = Color3.fromRGB(115, 175, 255)
FOVCircle.Transparency = 0.65
FOVCircle.Visible = false

local function NewDrawing(class, props)
	local obj = Drawing.new(class)
	for k, v in pairs(props) do
		obj[k] = v
	end
	return obj
end

local function CreatePlayerTracking(player)
	if not player or player == LocalPlayer or PlayerCache[player] then
		return
	end

	local entry = {
		Player = player,
		Character = nil,
		Humanoid = nil,
		RootPart = nil,
		Head = nil,
		TopOffsetY = 2.35,
		BottomOffsetY = -2.7,
		LastRigTime = 0,
		LastAimVisResult = true,
		LastAimVisTime = 0,
		LastEspVisResult = true,
		LastEspVisTime = 0,
		LastHpRatio = -1,
		LastStuds = -1,
		LastX = -1,
		LastY = -1,
		LastW = -1,
		LastH = -1,
		LastFillH = -1,
		CharConns = {},
		CharAddedConn = nil,
	}

	BindCharacter(player, entry, player.Character)
	entry.CharAddedConn = player.CharacterAdded:Connect(function(char)
		BindCharacter(player, entry, char)
	end)

	PlayerCache[player] = entry

	ESPCache[player] = {
		BoxOutline = NewDrawing("Square", {
			Thickness = 3,
			Filled = false,
			Color = Config.Box.OutlineColor,
			Visible = false,
		}),
		Box = NewDrawing("Square", {
			Thickness = Config.Box.Thickness,
			Filled = false,
			Color = Config.Box.Color,
			Visible = false,
		}),
		HealthOutline = NewDrawing("Square", {
			Thickness = 1,
			Filled = true,
			Color = Config.HealthBar.BackgroundColor,
			Visible = false,
		}),
		HealthFill = NewDrawing("Square", {
			Thickness = 1,
			Filled = true,
			Color = Config.HealthBar.HighColor,
			Visible = false,
		}),
		Name = NewDrawing("Text", {
			Center = true,
			Outline = true,
			OutlineColor = Color3.fromRGB(8, 10, 14),
			Font = Drawing.Fonts.Plex,
			Size = Config.Name.Size,
			Color = Config.Name.Color,
			Text = Config.Name.UseDisplayName and player.DisplayName or player.Name,
			Visible = false,
		}),
		Distance = NewDrawing("Text", {
			Center = true,
			Outline = true,
			OutlineColor = Color3.fromRGB(8, 10, 14),
			Font = Drawing.Fonts.Plex,
			Size = Config.Distance.Size,
			Color = Config.Distance.Color,
			Visible = false,
		}),
	}
end

local function HideESP(data)
	if data.BoxOutline.Visible then data.BoxOutline.Visible = false end
	if data.Box.Visible then data.Box.Visible = false end
	if data.HealthOutline.Visible then data.HealthOutline.Visible = false end
	if data.HealthFill.Visible then data.HealthFill.Visible = false end
	if data.Name.Visible then data.Name.Visible = false end
	if data.Distance.Visible then data.Distance.Visible = false end
end

local function RemovePlayerTracking(player)
	if StickyEntry and StickyEntry.Player == player then
		StickyEntry = nil
	end

	local entry = PlayerCache[player]
	if entry then
		if entry.CharAddedConn then
			entry.CharAddedConn:Disconnect()
		end
		if entry.CharConns then
			for _, conn in ipairs(entry.CharConns) do
				conn:Disconnect()
			end
		end
		PlayerCache[player] = nil
	end

	local data = ESPCache[player]
	if data then
		for _, drawing in pairs(data) do
			pcall(function()
				drawing:Remove()
			end)
		end
		ESPCache[player] = nil
	end
end

--// Vertical Box Projection (2 Viewport Points, world-up offsets)
local function GetBoundingBox(entry)
	local rootPart = entry.RootPart
	if not rootPart then
		return nil
	end

	local rootPos = rootPart.Position
	local topScreen = Camera:WorldToViewportPoint(rootPos + Vector3.new(0, entry.TopOffsetY, 0))
	local botScreen = Camera:WorldToViewportPoint(rootPos + Vector3.new(0, entry.BottomOffsetY, 0))
	if topScreen.Z <= 0 or botScreen.Z <= 0 then
		return nil
	end

	local minY = math.min(topScreen.Y, botScreen.Y)
	local maxY = math.max(topScreen.Y, botScreen.Y)
	local h = maxY - minY
	if h < 4 then
		return nil
	end

	local centerX = (topScreen.X + botScreen.X) * 0.5
	local w = math.clamp(h * Config.Box.WidthRatio, 6, 400)
	local x = centerX - (w * 0.5)

	return math.floor(x), math.floor(minY), math.floor(w), math.floor(h)
end

--// Visibility & Aimbot Logic
local AimHolding = false
local rng = Random.new()
local lastVpX, lastVpY, lastFov = -1, -1, -1
local MouseRemX, MouseRemY = 0, 0

local function IsAimVisible(entry, originPos, targetPos, now)
	if not Config.Aimbot.VisibilityCheck then
		return true
	end

	if (now - entry.LastAimVisTime) < Config.Aimbot.VisInterval then
		return entry.LastAimVisResult
	end
	entry.LastAimVisTime = now

	local visible = HasLineOfSight(originPos, targetPos, entry.Character)
	entry.LastAimVisResult = visible
	return visible
end

local function IsEspVisible(entry, originPos, targetPos, now)
	if not Config.WallCheck then
		return true
	end

	if (now - entry.LastEspVisTime) < Config.EspVisInterval then
		return entry.LastEspVisResult
	end
	entry.LastEspVisTime = now

	local visible = HasLineOfSight(originPos, targetPos, entry.Character)
	entry.LastEspVisResult = visible
	return visible
end

local function IsEntryValid(entry, player)
	if not entry.Character or not entry.Character.Parent then
		return false
	end
	local hp = ReadHealth(entry)
	if not hp or hp <= 0 then
		return false
	end
	if not entry.RootPart or not entry.RootPart.Parent then
		return false
	end
	if Config.TeamCheck and player.Team ~= nil and LocalPlayer.Team ~= nil and player.Team == LocalPlayer.Team then
		return false
	end
	return true
end

local function GetAimPart(entry)
	if Config.Aimbot.AimPart == "Head" and entry.Head and entry.Head.Parent then
		return entry.Head
	end
	return entry.RootPart
end

local function EvaluateAimEntry(entry, camPos, camForward, centerX, centerY, maxFovSq, maxRangeSq, now)
	if not IsEntryValid(entry, entry.Player) then
		return nil
	end

	local part = GetAimPart(entry)
	if not part then
		return nil
	end

	local aimPos = part.Position
	if Config.Aimbot.Prediction > 0 then
		aimPos = aimPos + (part.AssemblyLinearVelocity * Config.Aimbot.Prediction)
	end
	if aimPos ~= aimPos then
		return nil
	end

	local toTarget = aimPos - camPos
	local distSq = toTarget.X * toTarget.X + toTarget.Y * toTarget.Y + toTarget.Z * toTarget.Z
	if distSq > maxRangeSq or distSq < 0.0001 then
		return nil
	end

	local invDist = 1 / math.sqrt(distSq)
	if (toTarget * invDist):Dot(camForward) <= 0.05 then
		return nil
	end

	local screenPos = Camera:WorldToViewportPoint(aimPos)
	if screenPos.Z <= 0 then
		return nil
	end

	local dx = screenPos.X - centerX
	local dy = screenPos.Y - centerY
	local pxDistSq = dx * dx + dy * dy
	if pxDistSq >= maxFovSq then
		return nil
	end

	if not IsAimVisible(entry, camPos, aimPos, now) then
		return nil
	end

	return aimPos, dx, dy, pxDistSq
end

local function GetBestTarget(camPos, camForward, centerX, centerY, now)
	local fov = Config.Aimbot.FOV
	local stickyFovSq = (fov * 1.2) * (fov * 1.2)
	local maxRangeSq = Config.Aimbot.MaxRange * Config.Aimbot.MaxRange

	if StickyEntry then
		local keptPos, kdx, kdy, _ = EvaluateAimEntry(StickyEntry, camPos, camForward, centerX, centerY, stickyFovSq, maxRangeSq, now)
		if keptPos then
			return keptPos, kdx, kdy
		end
		StickyEntry = nil
	end

	local bestEntry = nil
	local bestPos, bestDx, bestDy = nil, 0, 0
	local bestFovSq = fov * fov

	for _, entry in pairs(PlayerCache) do
		local aimPos, dx, dy, pxDistSq = EvaluateAimEntry(entry, camPos, camForward, centerX, centerY, bestFovSq, maxRangeSq, now)
		if aimPos and pxDistSq < bestFovSq then
			bestFovSq = pxDistSq
			bestEntry = entry
			bestPos, bestDx, bestDy = aimPos, dx, dy
		end
	end

	StickyEntry = bestEntry
	return bestPos, bestDx, bestDy
end

local function ApplyAimSteer(cam, camCF, camPos, aimPos, dx, dy, dt)
	local pxDistSq = dx * dx + dy * dy
	local deadzoneSq = Config.Aimbot.DeadzonePx * Config.Aimbot.DeadzonePx
	if pxDistSq <= deadzoneSq then
		return
	end

	local clampedDt = math.clamp(dt or 0.016, 0.001, 0.05)
	local alpha = 1 - math.exp(-(Config.Aimbot.Smoothness * 60) * clampedDt)
	alpha = math.clamp(alpha, 0.02, 0.90)

	if Config.Aimbot.SteerMode == "MouseRel" and hasMouseRel then
		-- accumulate fractional movement, emit whole pixels only
		MouseRemX += dx * alpha * Config.Aimbot.MouseScale
		MouseRemY += dy * alpha * Config.Aimbot.MouseScale
		local mx = MouseRemX >= 0 and math.floor(MouseRemX) or math.ceil(MouseRemX)
		local my = MouseRemY >= 0 and math.floor(MouseRemY) or math.ceil(MouseRemY)
		MouseRemX -= mx
		MouseRemY -= my
		if mx == 0 and my == 0 then
			return
		end
		if pcall(mousemoverel, mx, my) then
			return
		end
	end

	local jitterOffset = Vector3.new(
		rng:NextNumber(-1, 1),
		rng:NextNumber(-1, 1),
		rng:NextNumber(-1, 1)
	) * Config.Aimbot.Jitter

	local desiredLook = CFrame.lookAt(camPos, aimPos + jitterOffset)
	cam.CFrame = camCF:Lerp(desiredLook, alpha)
end

local function StepAimbot(cam, camCF, camPos, dt, now)
	local viewport = cam.ViewportSize
	local vpX, vpY = viewport.X, viewport.Y
	local centerX = vpX * 0.5
	local centerY = vpY * 0.5
	local fov = Config.Aimbot.FOV
	local showFov = Config.Aimbot.Enabled and Config.Aimbot.ShowFOV

	if FOVCircle.Visible ~= showFov then
		FOVCircle.Visible = showFov
	end
	if showFov and (vpX ~= lastVpX or vpY ~= lastVpY or fov ~= lastFov) then
		lastVpX, lastVpY, lastFov = vpX, vpY, fov
		FOVCircle.Position = Vector2.new(centerX, centerY)
		FOVCircle.Radius = fov
	end

	if not Config.Aimbot.Enabled or not AimHolding then
		StickyEntry = nil
		MouseRemX, MouseRemY = 0, 0
		return
	end

	local aimPos, dx, dy = GetBestTarget(camPos, camCF.LookVector, centerX, centerY, now)
	if not aimPos then
		MouseRemX, MouseRemY = 0, 0
		return
	end

	ApplyAimSteer(cam, camCF, camPos, aimPos, dx, dy, dt)
end

--// Render Loop
local lastESPUpdate = 0

local function OnRender(dt)
	Camera = workspace.CurrentCamera
	if not Camera then
		return
	end

	local now = os.clock()

	-- polled, so it works even when the game consumes the click, and can't get stuck on focus loss
	local holdKey = Config.Aimbot.HoldKey
	local holdDown
	if typeof(holdKey) == "EnumItem" and holdKey.EnumType == Enum.KeyCode then
		holdDown = UserInputService:IsKeyDown(holdKey)
	else
		holdDown = UserInputService:IsMouseButtonPressed(holdKey)
	end
	AimHolding = holdDown and WindowFocused and not UserInputService:GetFocusedTextBox()
	if not AimHolding then
		MouseRemX, MouseRemY = 0, 0
	end

	local camCF = Camera.CFrame
	local camPos = camCF.Position

	StepAimbot(Camera, camCF, camPos, dt, now)

	if (now - lastESPUpdate) < Config.ESPInterval then
		return
	end
	lastESPUpdate = now

	local maxRangeSq = Config.MaxDistance * Config.MaxDistance
	local showBox = Config.Enabled and Config.Box.Enabled
	local showHp = Config.Enabled and Config.HealthBar.Enabled
	local showName = Config.Enabled and Config.Name.Enabled
	local showDist = Config.Enabled and Config.Distance.Enabled

	for player, entry in pairs(PlayerCache) do
		local data = ESPCache[player]
		if not data then
			continue
		end

		if not Config.Enabled or not IsEntryValid(entry, player) then
			HideESP(data)
			continue
		end

		if (now - entry.LastRigTime) >= 0.5 then
			entry.LastRigTime = now
			RecomputeRigBounds(entry)
		end

		local rootPos = entry.RootPart.Position
		local delta = rootPos - camPos
		local distSq = delta.X * delta.X + delta.Y * delta.Y + delta.Z * delta.Z
		if distSq > maxRangeSq then
			HideESP(data)
			continue
		end

		if Config.WallCheck then
			local checkPart = (entry.Head and entry.Head.Parent) and entry.Head or entry.RootPart
			if not IsEspVisible(entry, camPos, checkPart.Position, now) then
				HideESP(data)
				continue
			end
		end

		local x, y, w, h = GetBoundingBox(entry)
		if not x then
			HideESP(data)
			continue
		end

		local midX = x + (w * 0.5)
		local geomChanged = x ~= entry.LastX or y ~= entry.LastY or w ~= entry.LastW or h ~= entry.LastH
		if geomChanged then
			entry.LastX, entry.LastY, entry.LastW, entry.LastH = x, y, w, h
		end

		if showBox then
			if geomChanged or not data.Box.Visible then
				data.BoxOutline.Position = Vector2.new(x, y)
				data.BoxOutline.Size = Vector2.new(w, h)
				data.Box.Position = Vector2.new(x, y)
				data.Box.Size = Vector2.new(w, h)
			end
			if not data.Box.Visible then
				data.BoxOutline.Visible = true
				data.Box.Visible = true
			end
		else
			data.BoxOutline.Visible = false
			data.Box.Visible = false
		end

		if showHp then
			local hp, maxHp = ReadHealth(entry)
			local hpRatio = math.clamp((hp or 0) / math.max(maxHp or 1, 1), 0, 1)
			local barW = Config.HealthBar.Width
			local barX = x - Config.HealthBar.Padding - barW
			local fillH = math.max(1, math.floor(h * hpRatio))
			local fillY = y + (h - fillH)

			local hpShown = data.HealthFill.Visible
			if geomChanged or not hpShown then
				data.HealthOutline.Position = Vector2.new(barX - 1, y - 1)
				data.HealthOutline.Size = Vector2.new(barW + 2, h + 2)
			end
			if geomChanged or fillH ~= entry.LastFillH or not hpShown then
				entry.LastFillH = fillH
				data.HealthFill.Position = Vector2.new(barX, fillY)
				data.HealthFill.Size = Vector2.new(barW, fillH)
			end
			if math.abs(hpRatio - entry.LastHpRatio) >= 0.03 then
				entry.LastHpRatio = hpRatio
				data.HealthFill.Color = Config.HealthBar.LowColor:Lerp(Config.HealthBar.HighColor, hpRatio)
			end
			if not hpShown then
				data.HealthOutline.Visible = true
				data.HealthFill.Visible = true
			end
		else
			data.HealthOutline.Visible = false
			data.HealthFill.Visible = false
		end

		if showName then
			local label = Config.Name.UseDisplayName and player.DisplayName or player.Name
			if data.Name.Text ~= label then
				data.Name.Text = label
			end
			if geomChanged or not data.Name.Visible then
				data.Name.Position = Vector2.new(midX, y - Config.Name.Size - 4)
			end
			if not data.Name.Visible then
				data.Name.Visible = true
			end
		else
			data.Name.Visible = false
		end

		if showDist then
			local studs = math.floor(math.sqrt(distSq) + 0.5)
			if studs ~= entry.LastStuds then
				entry.LastStuds = studs
				data.Distance.Text = string.format("[%d studs]", studs)
			end
			if geomChanged or not data.Distance.Visible then
				data.Distance.Position = Vector2.new(midX, y + h + 3)
			end
			if not data.Distance.Visible then
				data.Distance.Visible = true
			end
		else
			data.Distance.Visible = false
		end
	end
end

pcall(RunService.UnbindFromRenderStep, RunService, "LunyxRender")
RunService:BindToRenderStep("LunyxRender", Enum.RenderPriority.Camera.Value + 1, OnRender)

for _, p in ipairs(Players:GetPlayers()) do
	CreatePlayerTracking(p)
end
local AddedConn = Players.PlayerAdded:Connect(CreatePlayerTracking)
local RemovingConn = Players.PlayerRemoving:Connect(RemovePlayerTracking)

--// Settings UI
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")

local FM, FB = Enum.Font.GothamMedium, Enum.Font.GothamBold
local LEFT, RIGHT = Enum.TextXAlignment.Left, Enum.TextXAlignment.Right

local UI = {
	Accent = Color3.fromRGB(115, 175, 255),
	BgMain = Color3.fromRGB(12, 14, 20),
	BgCard = Color3.fromRGB(22, 25, 34),
	BgHover = Color3.fromRGB(30, 34, 46),
	Border = Color3.fromRGB(38, 43, 58),
	Text = Color3.fromRGB(240, 244, 255),
	Muted = Color3.fromRGB(138, 148, 172),
	Off = Color3.fromRGB(44, 49, 64),
	Good = Color3.fromRGB(70, 235, 145),
	Bad = Color3.fromRGB(245, 70, 95),
}

-- extra config fields owned by the UI layer
Config.Watermark = true
Config.Aimbot.FOVColor = Config.Aimbot.FOVColor or FOVCircle.Color

local Themed = {}
local Refreshers = {}
local UIConns = {}
local Pages = {}
local TabButtons = {}
local Listening = nil
local menuOpen = true
local minimized = false
local order = 0
local CurrentTab = nil
local activeSliderUpdater = nil
local draggingWindow = false
local dragStart, startPos

local function Tween(obj, props, t, style, dir)
	local tw = TweenService:Create(obj, TweenInfo.new(t or 0.15, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out), props)
	tw:Play()
	return tw
end

local function Make(class, props)
	local obj = Instance.new(class)
	local parent = props.Parent
	for k, v in pairs(props) do
		if k ~= "Parent" then
			obj[k] = v
		end
	end
	obj.Parent = parent
	return obj
end

local function Round(obj, r)
	return Make("UICorner", { CornerRadius = UDim.new(0, r), Parent = obj })
end

local function Stroke(obj, color, thickness)
	return Make("UIStroke", { Color = color, Thickness = thickness or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = obj })
end

local function Theme(fn)
	Themed[#Themed + 1] = fn
	fn()
end

local function ApplyTheme()
	for _, fn in ipairs(Themed) do
		fn()
	end
end

local function GetPath(path)
	local t = Config
	for i = 1, #path - 1 do
		t = t[path[i]]
	end
	return t[path[#path]]
end

local function SetPath(path, value)
	local t = Config
	for i = 1, #path - 1 do
		t = t[path[i]]
	end
	t[path[#path]] = value
end

local function KeyName(v)
	if typeof(v) ~= "EnumItem" then
		return "?"
	end
	if v == Enum.UserInputType.MouseButton1 then return "MB1" end
	if v == Enum.UserInputType.MouseButton2 then return "MB2" end
	if v == Enum.UserInputType.MouseButton3 then return "MB3" end
	return v.Name
end

--// Window
local WIN_W, WIN_H, HEADER_H, SIDE_W = 540, 400, 44, 128

local ScreenGui = Make("ScreenGui", {
	Name = "LunyxESP_UI",
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	Parent = UIParent,
})

local Main = Make("Frame", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.5, 0, 0.5, 0),
	Size = UDim2.fromOffset(WIN_W, WIN_H),
	BackgroundColor3 = UI.BgMain,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	Parent = ScreenGui,
})
Round(Main, 10)
Stroke(Main, UI.Border, 1)
local MainScale = Make("UIScale", { Scale = 0.92, Parent = Main })

local TopLine = Make("Frame", { Size = UDim2.new(1, 0, 0, 2), BorderSizePixel = 0, ZIndex = 5, Parent = Main })
Make("UIGradient", {
	Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.2, 0),
		NumberSequenceKeypoint.new(0.8, 0),
		NumberSequenceKeypoint.new(1, 1),
	}),
	Parent = TopLine,
})
Theme(function() TopLine.BackgroundColor3 = UI.Accent end)

local Header = Make("Frame", { Position = UDim2.fromOffset(0, 2), Size = UDim2.new(1, 0, 0, HEADER_H - 2), BackgroundTransparency = 1, Parent = Main })

local StatusDot = Make("Frame", {
	Size = UDim2.fromOffset(8, 8),
	Position = UDim2.new(0, 16, 0.5, -4),
	BorderSizePixel = 0,
	BackgroundColor3 = Config.Enabled and UI.Good or UI.Muted,
	Parent = Header,
})
Round(StatusDot, 4)

Make("TextLabel", {
	Size = UDim2.fromOffset(56, HEADER_H - 2), Position = UDim2.fromOffset(32, 0), BackgroundTransparency = 1,
	Font = FB, Text = "LUNYX", TextColor3 = UI.Text, TextSize = 14, TextXAlignment = LEFT, Parent = Header,
})
local Sub = Make("TextLabel", {
	Size = UDim2.fromOffset(60, HEADER_H - 2), Position = UDim2.fromOffset(88, 0), BackgroundTransparency = 1,
	Font = FM, Text = "// v0.0.1", TextSize = 12, TextXAlignment = LEFT, Parent = Header,
})
Theme(function() Sub.TextColor3 = UI.Accent end)

local KeyHint = Make("TextLabel", {
	Size = UDim2.new(0, 90, 1, 0), Position = UDim2.new(1, -138, 0, 0), BackgroundTransparency = 1,
	Font = FM, TextColor3 = UI.Muted, TextSize = 10, TextXAlignment = RIGHT, Parent = Header,
})
local function UpdateKeyHint()
	KeyHint.Text = "[" .. KeyName(Config.ToggleKey) .. "]"
end
UpdateKeyHint()

local MinimizeBtn = Make("TextButton", {
	Size = UDim2.fromOffset(24, 24), Position = UDim2.new(1, -36, 0.5, -12), BackgroundColor3 = UI.BgCard,
	AutoButtonColor = false, Font = FB, Text = "-", TextColor3 = UI.Text, TextSize = 14, Parent = Header,
})
Round(MinimizeBtn, 6)
MinimizeBtn.MouseEnter:Connect(function() Tween(MinimizeBtn, { BackgroundColor3 = UI.BgHover }, 0.12) end)
MinimizeBtn.MouseLeave:Connect(function() Tween(MinimizeBtn, { BackgroundColor3 = UI.BgCard }, 0.12) end)

Make("Frame", { Position = UDim2.fromOffset(0, HEADER_H), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = UI.Border, BorderSizePixel = 0, Parent = Main })
Make("Frame", { Position = UDim2.fromOffset(SIDE_W, HEADER_H + 1), Size = UDim2.new(0, 1, 1, -(HEADER_H + 1)), BackgroundColor3 = UI.Border, BorderSizePixel = 0, Parent = Main })

local Sidebar = Make("Frame", { Position = UDim2.fromOffset(0, HEADER_H + 1), Size = UDim2.new(0, SIDE_W, 1, -(HEADER_H + 1)), BackgroundTransparency = 1, Parent = Main })
Make("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = Sidebar })
Make("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder, Parent = Sidebar })

local Content = Make("Frame", {
	Position = UDim2.fromOffset(SIDE_W + 1, HEADER_H + 1), Size = UDim2.new(1, -(SIDE_W + 1), 1, -(HEADER_H + 1)),
	BackgroundTransparency = 1, ClipsDescendants = true, Parent = Main,
})

--// Toast + Watermark
local Toast = Make("TextLabel", {
	AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -30), Size = UDim2.fromOffset(240, 30),
	BackgroundColor3 = UI.BgCard, BackgroundTransparency = 1, TextTransparency = 1,
	Font = FM, Text = "", TextColor3 = UI.Text, TextSize = 12, ZIndex = 10, Parent = ScreenGui,
})
Round(Toast, 8)
local toastToken = 0
local function Notify(msg)
	toastToken += 1
	local mine = toastToken
	Toast.Text = msg
	Tween(Toast, { BackgroundTransparency = 0.05, TextTransparency = 0 }, 0.15)
	task.delay(1.8, function()
		if toastToken == mine and Toast.Parent then
			Tween(Toast, { BackgroundTransparency = 1, TextTransparency = 1 }, 0.3)
		end
	end)
end

local Watermark = Make("TextLabel", {
	Position = UDim2.fromOffset(16, 16), Size = UDim2.fromOffset(0, 24), AutomaticSize = Enum.AutomaticSize.X,
	BackgroundColor3 = UI.BgMain, BackgroundTransparency = 0.15, Font = FM, TextColor3 = UI.Text, TextSize = 12,
	Text = "LUNYX  |  v0.0.1", Visible = Config.Watermark, Parent = ScreenGui,
})
Round(Watermark, 6)
Stroke(Watermark, UI.Border, 1)
Make("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10), Parent = Watermark })

local fpsAcc, fpsFrames = 0, 0
UIConns[#UIConns + 1] = RunService.Heartbeat:Connect(function(dt)
	fpsAcc += dt
	fpsFrames += 1
	if fpsAcc >= 0.5 then
		if Watermark.Visible then
			Watermark.Text = string.format("LUNYX  |  v0.0.1  |  %d fps  |  %d players", math.floor(fpsFrames / fpsAcc + 0.5), #Players:GetPlayers())
		end
		fpsAcc, fpsFrames = 0, 0
	end
end)

--// Window behaviour
local function SetMenu(open)
	menuOpen = open
	if open then
		Main.Visible = true
		Tween(MainScale, { Scale = 1 }, 0.18, Enum.EasingStyle.Back)
	else
		local tw = Tween(MainScale, { Scale = 0.92 }, 0.12)
		tw.Completed:Connect(function()
			if not menuOpen then
				Main.Visible = false
			end
		end)
	end
end

MinimizeBtn.MouseButton1Click:Connect(function()
	minimized = not minimized
	MinimizeBtn.Text = minimized and "+" or "-"
	local shift = (WIN_H - HEADER_H) / 2
	Tween(Main, {
		Size = UDim2.fromOffset(WIN_W, minimized and HEADER_H or WIN_H),
		Position = Main.Position + UDim2.fromOffset(0, minimized and -shift or shift),
	}, 0.2)
end)

Header.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		draggingWindow = true
		dragStart = input.Position
		startPos = Main.Position
	end
end)

--// Pages and tabs
local SelectTab

local function CreatePage(name)
	local page = Make("ScrollingFrame", {
		Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
		CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y,
		Visible = false, Parent = Content,
	})
	Make("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 10), PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 14), Parent = page })
	Make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = page })
	Theme(function() page.ScrollBarImageColor3 = UI.Accent end)
	Pages[name] = page
	return page
end

local function AddTab(name, idx)
	local btn = Make("TextButton", {
		LayoutOrder = idx, Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = UI.BgCard, BackgroundTransparency = 1,
		AutoButtonColor = false, Text = "", Parent = Sidebar,
	})
	Round(btn, 7)
	local bar = Make("Frame", { Size = UDim2.fromOffset(3, 16), Position = UDim2.new(0, 0, 0.5, -8), BorderSizePixel = 0, BackgroundTransparency = 1, Parent = btn })
	Round(bar, 2)
	Theme(function() bar.BackgroundColor3 = UI.Accent end)
	local label = Make("TextLabel", {
		Size = UDim2.new(1, -14, 1, 0), Position = UDim2.fromOffset(14, 0), BackgroundTransparency = 1,
		Font = FM, Text = name, TextColor3 = UI.Muted, TextSize = 12, TextXAlignment = LEFT, Parent = btn,
	})
	TabButtons[name] = { Btn = btn, Bar = bar, Label = label }
	btn.MouseEnter:Connect(function()
		if CurrentTab ~= name then Tween(btn, { BackgroundTransparency = 0.6 }, 0.12) end
	end)
	btn.MouseLeave:Connect(function()
		if CurrentTab ~= name then Tween(btn, { BackgroundTransparency = 1 }, 0.12) end
	end)
	btn.MouseButton1Click:Connect(function() SelectTab(name) end)
end

SelectTab = function(name)
	CurrentTab = name
	for n, page in pairs(Pages) do
		page.Visible = (n == name)
	end
	for n, t in pairs(TabButtons) do
		local active = (n == name)
		Tween(t.Bar, { BackgroundTransparency = active and 0 or 1 }, 0.15)
		Tween(t.Btn, { BackgroundTransparency = active and 0 or 1 }, 0.15)
		Tween(t.Label, { TextColor3 = active and UI.Text or UI.Muted }, 0.15)
	end
end

--// Controls
local function NewRow(page, height)
	order += 1
	local row = Make("Frame", {
		LayoutOrder = order, Size = UDim2.new(1, 0, 0, height), BackgroundColor3 = UI.BgCard,
		BorderSizePixel = 0, ClipsDescendants = true, Parent = page,
	})
	Round(row, 7)
	return row
end

local function Hover(row, target)
	target.MouseEnter:Connect(function() Tween(row, { BackgroundColor3 = UI.BgHover }, 0.12) end)
	target.MouseLeave:Connect(function() Tween(row, { BackgroundColor3 = UI.BgCard }, 0.12) end)
end

local function RowLabel(row, text, widthScale)
	return Make("TextLabel", {
		Size = UDim2.new(widthScale or 0.6, 0, 0, 32), Position = UDim2.fromOffset(12, 0), BackgroundTransparency = 1,
		Font = FM, Text = text, TextColor3 = UI.Text, TextSize = 12, TextXAlignment = LEFT, Parent = row,
	})
end

local function AddSection(page, text)
	order += 1
	local sec = Make("TextLabel", {
		LayoutOrder = order, Size = UDim2.new(1, 0, 0, 18), BackgroundTransparency = 1, Font = FB,
		Text = string.upper(text), TextSize = 10, TextXAlignment = LEFT, Parent = page,
	})
	Theme(function() sec.TextColor3 = UI.Accent end)
end

local function AddToggle(page, labelText, path, onChange)
	local row = NewRow(page, 32)
	local btn = Make("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", Parent = row })
	RowLabel(row, labelText, 0.75)
	local pill = Make("Frame", { Size = UDim2.fromOffset(34, 18), Position = UDim2.new(1, -46, 0.5, -9), BorderSizePixel = 0, Parent = row })
	Round(pill, 9)
	local knob = Make("Frame", { Size = UDim2.fromOffset(14, 14), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = pill })
	Round(knob, 7)

	local function Render(animate)
		local state = GetPath(path) == true
		local color = state and UI.Accent or UI.Off
		local pos = state and UDim2.fromOffset(18, 2) or UDim2.fromOffset(2, 2)
		if animate then
			Tween(pill, { BackgroundColor3 = color }, 0.15)
			Tween(knob, { Position = pos }, 0.15)
		else
			pill.BackgroundColor3 = color
			knob.Position = pos
		end
	end
	Render(false)
	Refreshers[#Refreshers + 1] = function() Render(false) end
	Themed[#Themed + 1] = function() Render(false) end
	Hover(row, btn)
	btn.MouseButton1Click:Connect(function()
		local v = not GetPath(path)
		SetPath(path, v)
		Render(true)
		if onChange then onChange(v) end
	end)
end

local function AddSlider(page, labelText, path, minVal, maxVal, step, suffix, onChange)
	suffix = suffix or ""
	local decimals = step >= 1 and 0 or (step >= 0.1 and 1 or 2)
	local fmt = "%." .. decimals .. "f"

	local row = NewRow(page, 46)
	Make("TextLabel", {
		Size = UDim2.new(0.6, 0, 0, 20), Position = UDim2.fromOffset(12, 5), BackgroundTransparency = 1,
		Font = FM, Text = labelText, TextColor3 = UI.Text, TextSize = 12, TextXAlignment = LEFT, Parent = row,
	})
	local valueLabel = Make("TextLabel", {
		Size = UDim2.new(0.4, -12, 0, 20), Position = UDim2.new(0.6, 0, 0, 5), BackgroundTransparency = 1,
		Font = FB, TextSize = 12, TextXAlignment = RIGHT, Parent = row,
	})
	Theme(function() valueLabel.TextColor3 = UI.Accent end)

	local hit = Make("TextButton", { Size = UDim2.new(1, -24, 0, 20), Position = UDim2.fromOffset(12, 24), BackgroundTransparency = 1, Text = "", Parent = row })
	local track = Make("Frame", { Size = UDim2.new(1, 0, 0, 6), Position = UDim2.new(0, 0, 0.5, -3), BackgroundColor3 = UI.Off, BorderSizePixel = 0, Parent = hit })
	Round(track, 3)
	local fill = Make("Frame", { Size = UDim2.new(0, 0, 1, 0), BorderSizePixel = 0, Parent = track })
	Round(fill, 3)
	Theme(function() fill.BackgroundColor3 = UI.Accent end)
	local knob = Make("Frame", { Size = UDim2.fromOffset(12, 12), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = track })
	Round(knob, 6)

	local function Show(val)
		local pct = math.clamp((val - minVal) / (maxVal - minVal), 0, 1)
		fill.Size = UDim2.new(pct, 0, 1, 0)
		knob.Position = UDim2.new(pct, -6, 0.5, -6)
		valueLabel.Text = string.format(fmt, val) .. suffix
	end
	Show(GetPath(path))
	Refreshers[#Refreshers + 1] = function() Show(GetPath(path)) end

	local function Update(inputX)
		local width = math.max(hit.AbsoluteSize.X, 1)
		local pct = math.clamp((inputX - hit.AbsolutePosition.X) / width, 0, 1)
		local val = minVal + (maxVal - minVal) * pct
		val = math.clamp(math.floor(val / step + 0.5) * step, minVal, maxVal)
		val = tonumber(string.format("%.4f", val))
		SetPath(path, val)
		Show(val)
		if onChange then onChange(val) end
	end

	Hover(row, hit)
	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			activeSliderUpdater = Update
			Update(input.Position.X)
		end
	end)
end

local function AddCycle(page, labelText, path, options, onChange)
	local row = NewRow(page, 32)
	local btn = Make("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", Parent = row })
	RowLabel(row, labelText, 0.5)
	local tag = Make("TextLabel", {
		Size = UDim2.new(0.45, -12, 1, 0), Position = UDim2.new(0.55, 0, 0, 0), BackgroundTransparency = 1,
		Font = FB, TextSize = 11, TextXAlignment = RIGHT, Parent = row,
	})
	Theme(function() tag.TextColor3 = UI.Accent end)

	local function Render()
		local cur = GetPath(path)
		for _, o in ipairs(options) do
			if o.value == cur then
				tag.Text = o.label
				return
			end
		end
		tag.Text = options[1].label
	end
	Render()
	Refreshers[#Refreshers + 1] = Render
	Hover(row, btn)
	btn.MouseButton1Click:Connect(function()
		local cur = GetPath(path)
		local idx = 0
		for i, o in ipairs(options) do
			if o.value == cur then idx = i end
		end
		local nextOpt = options[(idx % #options) + 1]
		SetPath(path, nextOpt.value)
		Render()
		if onChange then onChange(nextOpt.value) end
	end)
end

local function AddKeybind(page, labelText, path, allowMouse, onChange)
	local row = NewRow(page, 32)
	local btn = Make("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", Parent = row })
	RowLabel(row, labelText, 0.55)
	local tag = Make("TextLabel", {
		Size = UDim2.fromOffset(92, 20), Position = UDim2.new(1, -104, 0.5, -10), BackgroundColor3 = UI.Off,
		Font = FB, TextSize = 11, Parent = row,
	})
	Round(tag, 5)
	Theme(function() tag.TextColor3 = UI.Accent end)

	local function Render()
		if Listening and Listening.Tag == tag then
			tag.Text = "press a key..."
		else
			tag.Text = KeyName(GetPath(path))
		end
	end
	Render()
	Refreshers[#Refreshers + 1] = Render
	Hover(row, btn)

	btn.MouseButton1Click:Connect(function()
		if Listening then
			local prev = Listening
			Listening = nil
			prev.Render()
		end
		Listening = {
			Tag = tag,
			Render = Render,
			Capture = function(input)
				local value
				if input.UserInputType == Enum.UserInputType.Keyboard then
					if input.KeyCode == Enum.KeyCode.Escape then
						Listening = nil
						Render()
						return
					end
					if input.KeyCode == Enum.KeyCode.Unknown then
						return
					end
					value = input.KeyCode
				elseif allowMouse and (input.UserInputType == Enum.UserInputType.MouseButton2 or input.UserInputType == Enum.UserInputType.MouseButton3) then
					value = input.UserInputType
				else
					return
				end
				Listening = nil
				SetPath(path, value)
				Render()
				if onChange then onChange(value) end
			end,
		}
		Render()
	end)
end

local function AddButton(page, labelText, callback, color)
	local row = NewRow(page, 32)
	local btn = Make("TextButton", {
		Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Font = FB, Text = labelText, TextSize = 12, Parent = row,
	})
	if color then
		btn.TextColor3 = color
	else
		Theme(function() btn.TextColor3 = UI.Accent end)
	end
	Hover(row, btn)
	btn.MouseButton1Click:Connect(callback)
end

local function AddColor(page, labelText, get, set)
	local COLLAPSED, EXPANDED = 32, 118
	local row = NewRow(page, COLLAPSED)
	local head = Make("TextButton", { Size = UDim2.new(1, 0, 0, COLLAPSED), BackgroundTransparency = 1, Text = "", Parent = row })
	RowLabel(row, labelText, 0.7)
	local swatch = Make("Frame", { Size = UDim2.fromOffset(34, 16), Position = UDim2.new(1, -46, 0, 8), BorderSizePixel = 0, Parent = row })
	Round(swatch, 5)
	Stroke(swatch, UI.Border, 1)

	local h, s, v = get():ToHSV()
	local expanded = false
	local bars = {}

	local function Refresh()
		swatch.BackgroundColor3 = Color3.fromHSV(h, s, v)
		bars.H.Marker.Position = UDim2.new(h, -5, 0.5, -5)
		bars.S.Marker.Position = UDim2.new(s, -5, 0.5, -5)
		bars.V.Marker.Position = UDim2.new(v, -5, 0.5, -5)
		bars.S.Grad.Color = ColorSequence.new(Color3.fromHSV(h, 0, v), Color3.fromHSV(h, 1, v))
		bars.V.Grad.Color = ColorSequence.new(Color3.new(0, 0, 0), Color3.fromHSV(h, s, 1))
	end

	local function AddBar(key, y, text, onValue)
		Make("TextLabel", {
			Size = UDim2.fromOffset(16, 20), Position = UDim2.fromOffset(12, y), BackgroundTransparency = 1,
			Font = FB, Text = text, TextColor3 = UI.Muted, TextSize = 10, Parent = row,
		})
		local hit = Make("TextButton", { Size = UDim2.new(1, -52, 0, 20), Position = UDim2.fromOffset(32, y), BackgroundTransparency = 1, Text = "", Parent = row })
		local track = Make("Frame", { Size = UDim2.new(1, 0, 0, 8), Position = UDim2.new(0, 0, 0.5, -4), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = hit })
		Round(track, 4)
		local grad = Make("UIGradient", { Parent = track })
		local marker = Make("Frame", { Size = UDim2.fromOffset(10, 10), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Parent = track })
		Round(marker, 5)
		Stroke(marker, Color3.fromRGB(8, 10, 14), 1)
		bars[key] = { Marker = marker, Grad = grad }

		hit.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				local function Update(x)
					local pct = math.clamp((x - hit.AbsolutePosition.X) / math.max(hit.AbsoluteSize.X, 1), 0, 1)
					onValue(pct)
					Refresh()
					set(Color3.fromHSV(h, s, v))
				end
				activeSliderUpdater = Update
				Update(input.Position.X)
			end
		end)
	end
	AddBar("H", 38, "H", function(p) h = p end)
	AddBar("S", 64, "S", function(p) s = p end)
	AddBar("V", 90, "V", function(p) v = p end)

	local rainbow = {}
	for k = 0, 6 do
		rainbow[#rainbow + 1] = ColorSequenceKeypoint.new(k / 6, Color3.fromHSV(k / 6, 1, 1))
	end
	bars.H.Grad.Color = ColorSequence.new(rainbow)
	Refresh()

	Refreshers[#Refreshers + 1] = function()
		h, s, v = get():ToHSV()
		Refresh()
	end

	Hover(row, head)
	head.MouseButton1Click:Connect(function()
		expanded = not expanded
		Tween(row, { Size = UDim2.new(1, 0, 0, expanded and EXPANDED or COLLAPSED) }, 0.18)
	end)
end

--// Apply helpers
local function ApplyEspColors()
	for player, data in pairs(ESPCache) do
		data.Box.Color = Config.Box.Color
		data.BoxOutline.Color = Config.Box.OutlineColor
		data.Name.Color = Config.Name.Color
		data.Distance.Color = Config.Distance.Color
		local entry = PlayerCache[player]
		if entry then
			entry.LastHpRatio = -1
		end
	end
	FOVCircle.Color = Config.Aimbot.FOVColor
end

--// Persistence
local CONFIG_FILE = "Lunyxv0.0.1_config.json"
local canFile = typeof(writefile) == "function" and typeof(readfile) == "function" and typeof(isfile) == "function"

local Persist = {
	{ path = { "Enabled" }, kind = "bool" },
	{ path = { "TeamCheck" }, kind = "bool" },
	{ path = { "WallCheck" }, kind = "bool" },
	{ path = { "Watermark" }, kind = "bool" },
	{ path = { "MaxDistance" }, kind = "num", min = 100, max = 5000 },
	{ path = { "ToggleKey" }, kind = "enum" },
	{ path = { "Box", "Enabled" }, kind = "bool" },
	{ path = { "Box", "Color" }, kind = "color" },
	{ path = { "HealthBar", "Enabled" }, kind = "bool" },
	{ path = { "HealthBar", "HighColor" }, kind = "color" },
	{ path = { "HealthBar", "LowColor" }, kind = "color" },
	{ path = { "Name", "Enabled" }, kind = "bool" },
	{ path = { "Name", "Color" }, kind = "color" },
	{ path = { "Distance", "Enabled" }, kind = "bool" },
	{ path = { "Distance", "Color" }, kind = "color" },
	{ path = { "Aimbot", "Enabled" }, kind = "bool" },
	{ path = { "Aimbot", "VisibilityCheck" }, kind = "bool" },
	{ path = { "Aimbot", "ShowFOV" }, kind = "bool" },
	{ path = { "Aimbot", "AimPart" }, kind = "str", allowed = { "Head", "HumanoidRootPart" } },
	{ path = { "Aimbot", "SteerMode" }, kind = "str", allowed = { "MouseRel", "CFrame" } },
	{ path = { "Aimbot", "FOV" }, kind = "num", min = 40, max = 450 },
	{ path = { "Aimbot", "Smoothness" }, kind = "num", min = 0.05, max = 0.65 },
	{ path = { "Aimbot", "Prediction" }, kind = "num", min = 0, max = 0.25 },
	{ path = { "Aimbot", "MouseScale" }, kind = "num", min = 0.1, max = 4 },
	{ path = { "Aimbot", "FOVColor" }, kind = "color" },
	{ path = { "Aimbot", "HoldKey" }, kind = "enum", allowMouse = true },
}

local function ColorToArray(c)
	return { math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5) }
end

local function ArrayToColor(a)
	if typeof(a) ~= "table" then
		return nil
	end
	local r, g, b = a[1], a[2], a[3]
	if typeof(r) ~= "number" or typeof(g) ~= "number" or typeof(b) ~= "number" then
		return nil
	end
	return Color3.fromRGB(math.clamp(r, 0, 255), math.clamp(g, 0, 255), math.clamp(b, 0, 255))
end

local function DecodeEnum(raw, p)
	if typeof(raw) ~= "table" or typeof(raw.t) ~= "string" or typeof(raw.n) ~= "string" then
		return nil
	end
	if raw.t ~= "KeyCode" and raw.t ~= "UserInputType" then
		return nil
	end
	local ok, item = pcall(function() return Enum[raw.t][raw.n] end)
	if not ok or typeof(item) ~= "EnumItem" then
		return nil
	end
	if raw.t == "KeyCode" then
		if item == Enum.KeyCode.Unknown then
			return nil
		end
		return item
	end
	if p.allowMouse and (item == Enum.UserInputType.MouseButton2 or item == Enum.UserInputType.MouseButton3) then
		return item
	end
	return nil
end

local function Serialize()
	local out = { Accent = ColorToArray(UI.Accent) }
	for _, p in ipairs(Persist) do
		local v = GetPath(p.path)
		local key = table.concat(p.path, ".")
		if p.kind == "color" then
			out[key] = ColorToArray(v)
		elseif p.kind == "enum" then
			out[key] = { t = (v.EnumType == Enum.KeyCode) and "KeyCode" or "UserInputType", n = v.Name }
		else
			out[key] = v
		end
	end
	return out
end

local function Deserialize(data)
	if typeof(data) ~= "table" then
		return 0
	end
	local applied = 0
	local accent = ArrayToColor(data.Accent)
	if accent then
		UI.Accent = accent
		applied += 1
	end
	for _, p in ipairs(Persist) do
		local raw = data[table.concat(p.path, ".")]
		local value
		if raw ~= nil then
			if p.kind == "bool" then
				if typeof(raw) == "boolean" then value = raw end
			elseif p.kind == "num" then
				if typeof(raw) == "number" and raw == raw then value = math.clamp(raw, p.min, p.max) end
			elseif p.kind == "str" then
				if typeof(raw) == "string" and table.find(p.allowed, raw) then value = raw end
			elseif p.kind == "color" then
				value = ArrayToColor(raw)
			elseif p.kind == "enum" then
				value = DecodeEnum(raw, p)
			end
		end
		if value ~= nil then
			SetPath(p.path, value)
			applied += 1
		end
	end
	return applied
end

local Defaults = Serialize()

local function ApplyAll()
	StatusDot.BackgroundColor3 = Config.Enabled and UI.Good or UI.Muted
	Watermark.Visible = Config.Watermark
	StickyEntry = nil
	UpdateKeyHint()
	ApplyEspColors()
	ApplyTheme()
	for _, fn in ipairs(Refreshers) do
		fn()
	end
end

local function SaveConfig()
	if not canFile then
		Notify("No file access in this executor")
		return
	end
	local ok = pcall(function()
		writefile(CONFIG_FILE, HttpService:JSONEncode(Serialize()))
	end)
	Notify(ok and "Config saved" or "Save failed")
end

local function LoadConfig()
	if not canFile then
		Notify("No file access in this executor")
		return
	end
	local okExists, exists = pcall(isfile, CONFIG_FILE)
	if not okExists or not exists then
		Notify("No saved config found")
		return
	end
	local okRead, raw = pcall(readfile, CONFIG_FILE)
	local okDecode, data = false, nil
	if okRead then
		okDecode, data = pcall(function() return HttpService:JSONDecode(raw) end)
	end
	if not okDecode then
		Notify("Config file is unreadable")
		return
	end
	local applied = Deserialize(data)
	ApplyAll()
	Notify(("Config loaded (%d values)"):format(applied))
end

--// Build pages
local PageAim = CreatePage("Aimbot")
local PageVis = CreatePage("Visuals")
local PageCol = CreatePage("Colors")
local PageSet = CreatePage("Settings")
AddTab("Aimbot", 1)
AddTab("Visuals", 2)
AddTab("Colors", 3)
AddTab("Settings", 4)

-- Aimbot
AddSection(PageAim, "Targeting")
AddToggle(PageAim, "Aimbot", { "Aimbot", "Enabled" })
AddKeybind(PageAim, "Aim Key (hold)", { "Aimbot", "HoldKey" }, true)
AddToggle(PageAim, "Aim Wall Check", { "Aimbot", "VisibilityCheck" })
AddCycle(PageAim, "Aim Bone", { "Aimbot", "AimPart" }, {
	{ label = "HEAD", value = "Head" },
	{ label = "ROOT", value = "HumanoidRootPart" },
}, function() StickyEntry = nil end)
AddCycle(PageAim, "Steer Mode", { "Aimbot", "SteerMode" }, {
	{ label = "MOUSEREL", value = "MouseRel" },
	{ label = "CFRAME", value = "CFrame" },
})
AddSection(PageAim, "Tuning")
AddToggle(PageAim, "Show FOV Ring", { "Aimbot", "ShowFOV" })
AddSlider(PageAim, "FOV Radius", { "Aimbot", "FOV" }, 40, 450, 1, "px")
AddSlider(PageAim, "Aim Smoothness", { "Aimbot", "Smoothness" }, 0.05, 0.65, 0.01, "")
AddSlider(PageAim, "Lead / Pred", { "Aimbot", "Prediction" }, 0, 0.25, 0.01, "s")
AddSlider(PageAim, "Mouse Scale (uncal.)", { "Aimbot", "MouseScale" }, 0.1, 4, 0.05, "x")

-- Visuals
AddSection(PageVis, "ESP")
AddToggle(PageVis, "Master ESP", { "Enabled" }, function(v)
	StatusDot.BackgroundColor3 = v and UI.Good or UI.Muted
end)
AddToggle(PageVis, "2D Box", { "Box", "Enabled" })
AddToggle(PageVis, "Health Bar", { "HealthBar", "Enabled" })
AddToggle(PageVis, "Name & Distance", { "Name", "Enabled" }, function(v)
	Config.Distance.Enabled = v
end)
AddToggle(PageVis, "ESP Wall Check", { "WallCheck" })
AddToggle(PageVis, "Team Check", { "TeamCheck" })
AddSlider(PageVis, "Max Range", { "MaxDistance" }, 100, 5000, 10, "st")

-- Colors
AddSection(PageCol, "Interface")
AddColor(PageCol, "Accent", function() return UI.Accent end, function(c)
	UI.Accent = c
	ApplyTheme()
end)
AddSection(PageCol, "ESP")
AddColor(PageCol, "Box", function() return Config.Box.Color end, function(c)
	Config.Box.Color = c
	ApplyEspColors()
end)
AddColor(PageCol, "Name", function() return Config.Name.Color end, function(c)
	Config.Name.Color = c
	ApplyEspColors()
end)
AddColor(PageCol, "Distance", function() return Config.Distance.Color end, function(c)
	Config.Distance.Color = c
	ApplyEspColors()
end)
AddColor(PageCol, "Health (full)", function() return Config.HealthBar.HighColor end, function(c)
	Config.HealthBar.HighColor = c
	ApplyEspColors()
end)
AddColor(PageCol, "Health (low)", function() return Config.HealthBar.LowColor end, function(c)
	Config.HealthBar.LowColor = c
	ApplyEspColors()
end)
AddSection(PageCol, "Aimbot")
AddColor(PageCol, "FOV Ring", function() return Config.Aimbot.FOVColor end, function(c)
	Config.Aimbot.FOVColor = c
	ApplyEspColors()
end)

-- Settings
AddSection(PageSet, "Menu")
AddKeybind(PageSet, "Menu Key", { "ToggleKey" }, false, function() UpdateKeyHint() end)
AddToggle(PageSet, "Watermark", { "Watermark" }, function(v)
	Watermark.Visible = v
end)
AddSection(PageSet, "Config")
AddButton(PageSet, "Save Config", SaveConfig)
AddButton(PageSet, "Load Config", LoadConfig)
AddButton(PageSet, "Reset to Defaults", function()
	Deserialize(Defaults)
	ApplyAll()
	Notify("Defaults restored")
end)
AddSection(PageSet, "Session")
AddButton(PageSet, "Unload", function()
	if typeof(_G.LunyxCombatESP_Cleanup) == "function" then
		_G.LunyxCombatESP_Cleanup()
	end
end, UI.Bad)

SelectTab("Aimbot")
Tween(MainScale, { Scale = 1 }, 0.25, Enum.EasingStyle.Back)

--// Input
local InputBeganConn = UserInputService.InputBegan:Connect(function(input, processed)
	if Listening then
		Listening.Capture(input)
		return
	end
	if processed then
		return
	end
	if input.KeyCode == Config.ToggleKey then
		SetMenu(not menuOpen)
	end
end)

local InputChangedConn = UserInputService.InputChanged:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseMovement then
		if draggingWindow then
			local delta = input.Position - dragStart
			Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
		end
		if activeSliderUpdater then
			activeSliderUpdater(input.Position.X)
		end
	end
end)

local InputEndedConn = UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		draggingWindow = false
		activeSliderUpdater = nil
	end
end)

UIConns[#UIConns + 1] = UserInputService.WindowFocused:Connect(function()
	WindowFocused = true
end)
UIConns[#UIConns + 1] = UserInputService.WindowFocusReleased:Connect(function()
	WindowFocused = false
	MouseRemX, MouseRemY = 0, 0
end)

--// Cleanup
_G.LunyxCombatESP_Cleanup = function()
	RunService:UnbindFromRenderStep("LunyxRender")
	AddedConn:Disconnect()
	RemovingConn:Disconnect()
	InputBeganConn:Disconnect()
	InputChangedConn:Disconnect()
	InputEndedConn:Disconnect()
	for _, c in ipairs(UIConns) do
		c:Disconnect()
	end
	for p in pairs(PlayerCache) do
		RemovePlayerTracking(p)
	end
	if FOVCircle then
		pcall(function()
			FOVCircle:Remove()
		end)
	end
	if ScreenGui then
		ScreenGui:Destroy()
	end
	_G.LunyxCombatESP_Cleanup = nil
end
