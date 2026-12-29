-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/ShipGauge.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--[[
	Ship speedometer, bottom-right while piloting: speed (m/s), a bar filling toward the
	boosted top speed at the current gear (tick = unboosted cruise speed), the gear (1-4)
	and a BOOST light. Every value comes from Lumina (session:shipStatus()); update() only
	writes the properties that changed, so calling it a few times a second is cheap.
	Above it, a roll sensitivity meter: five clickable segments, level 1 (heavy, the default)
	to 5 (quick). The level is kept for the session as a LocalPlayer attribute and sent to
	Lumina with the input frames; Lumina decides what each level does to the roll.
]]
local Players = game:GetService("Players")

local ShipGauge = {}

local ROLL_LEVELS = 5
local ROLL_DEFAULT = 1
local ROLL_ATTRIBUTE = "RollSensitivity"
local ROLL_NAMES = { "heavy", "steady", "medium", "nimble", "quick" }

local PANEL = Color3.fromRGB(14, 18, 24)
local IDLE = Color3.fromRGB(34, 40, 54)
local SELECTED = Color3.fromRGB(46, 120, 200)
local TEXT = Color3.fromRGB(230, 235, 245)
local DIM = Color3.fromRGB(170, 180, 200)
local BOOST_ON = Color3.fromRGB(255, 150, 60)
-- Same blues as the ship's exhaust; white-hot like the afterburner while boosting.
local FILL = ColorSequence.new(Color3.fromRGB(0, 235, 250), Color3.fromRGB(40, 110, 255))
local FILL_BOOST = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(120, 200, 255)),
    ColorSequenceKeypoint.new(0.7, Color3.fromRGB(200, 240, 255)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 255, 255)),
})

local function label(parent, text, size, pos, textSize, color, font)
    local lab = Instance.new("TextLabel")
    lab.BackgroundTransparency = 1
    lab.Size = size
    lab.Position = pos
    lab.Font = font or Enum.Font.GothamBold
    lab.TextSize = textSize
    lab.TextColor3 = color
    lab.TextXAlignment = Enum.TextXAlignment.Left
    lab.Text = text
    lab.ZIndex = 42
    lab.Parent = parent
    return lab
end

local function pill(parent, text, size, pos)
    local p = label(parent, text, size, pos, 11, TEXT)
    p.TextXAlignment = Enum.TextXAlignment.Center
    p.BackgroundTransparency = 0
    p.BackgroundColor3 = IDLE
    p.BorderSizePixel = 0
    Instance.new("UICorner", p).CornerRadius = UDim.new(0, 5)
    return p
end

local function savedRollLevel(): number
    local player = Players.LocalPlayer
    local saved = if player then player:GetAttribute(ROLL_ATTRIBUTE) else nil
    if type(saved) == "number" then
        return math.clamp(math.floor(saved), 1, ROLL_LEVELS)
    end
    return ROLL_DEFAULT
end

local function panel(screen: ScreenGui, name: string, height: number, bottom: number): Frame
    local frame = Instance.new("Frame")
    frame.Name = name
    frame.Visible = false
    frame.AnchorPoint = Vector2.new(1, 1)
    frame.Position = UDim2.new(1, -16, 1, -bottom)
    frame.Size = UDim2.fromOffset(220, height)
    frame.BackgroundColor3 = PANEL
    frame.BackgroundTransparency = 0.12
    frame.BorderSizePixel = 0
    frame.ZIndex = 40
    frame.Parent = screen
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 2
    stroke.Color = Color3.fromRGB(0, 0, 0)
    stroke.Transparency = 0.35
    stroke.Parent = frame
    return frame
end

local function gearText(mult: number): string
    if mult <= 1 then
        return "base boost"
    end
    return string.format("+%d%% boost", math.floor((mult - 1) * 100 + 0.5))
end

function ShipGauge.mount(screen: ScreenGui)
    local root = panel(screen, "ShipGauge", 96, 16)
    local rollPanel = panel(screen, "RollSensitivity", 44, 120)
    label(
        rollPanel,
        "ROLL SENSITIVITY",
        UDim2.fromOffset(130, 14),
        UDim2.fromOffset(12, 6),
        11,
        DIM
    )
    local rollInfo = label(
        rollPanel,
        "",
        UDim2.fromOffset(70, 14),
        UDim2.new(1, -82, 0, 6),
        11,
        DIM,
        Enum.Font.GothamMedium
    )
    rollInfo.TextXAlignment = Enum.TextXAlignment.Right
    local rollLevel = savedRollLevel()
    local segments = {}
    local function showRoll()
        for i, seg in segments do
            seg.BackgroundColor3 = if i <= rollLevel then SELECTED else IDLE
        end
        rollInfo.Text = string.format("%d · %s", rollLevel, ROLL_NAMES[rollLevel])
    end
    for i = 1, ROLL_LEVELS do
        local seg = Instance.new("TextButton")
        seg.Name = "Level" .. i
        seg.Text = ""
        seg.AutoButtonColor = false
        seg.BorderSizePixel = 0
        seg.Position = UDim2.fromOffset(12 + (i - 1) * 40, 24)
        seg.Size = UDim2.fromOffset(36, 12)
        seg.ZIndex = 42
        seg.Parent = rollPanel
        Instance.new("UICorner", seg).CornerRadius = UDim.new(0, 3)
        seg.Activated:Connect(function()
            rollLevel = i
            local player = Players.LocalPlayer
            if player then
                player:SetAttribute(ROLL_ATTRIBUTE, i)
            end
            showRoll()
        end)
        segments[i] = seg
    end
    showRoll()

    label(root, "SPEED", UDim2.fromOffset(80, 14), UDim2.fromOffset(12, 8), 11, DIM)
    local readout = Instance.new("Frame")
    readout.BackgroundTransparency = 1
    readout.Position = UDim2.fromOffset(12, 18)
    readout.Size = UDim2.fromOffset(140, 34)
    readout.Parent = root
    local row = Instance.new("UIListLayout")
    row.FillDirection = Enum.FillDirection.Horizontal
    row.VerticalAlignment = Enum.VerticalAlignment.Bottom
    row.Padding = UDim.new(0, 5)
    row.SortOrder = Enum.SortOrder.LayoutOrder
    row.Parent = readout
    local speed = label(readout, "0", UDim2.fromOffset(0, 34), UDim2.new(), 32, TEXT)
    speed.Name = "Speed"
    speed.AutomaticSize = Enum.AutomaticSize.X
    speed.LayoutOrder = 1
    local unit =
        label(readout, "m/s", UDim2.fromOffset(0, 26), UDim2.new(), 13, DIM, Enum.Font.GothamMedium)
    unit.AutomaticSize = Enum.AutomaticSize.X
    unit.LayoutOrder = 2
    local boost = pill(root, "BOOST", UDim2.fromOffset(58, 18), UDim2.new(1, -70, 0, 8))
    boost.Name = "Boost"
    boost.TextColor3 = DIM

    local track = Instance.new("Frame")
    track.Name = "Track"
    track.Position = UDim2.fromOffset(12, 56)
    track.Size = UDim2.new(1, -24, 0, 8)
    track.BackgroundColor3 = IDLE
    track.BorderSizePixel = 0
    track.ZIndex = 41
    track.ClipsDescendants = true
    track.Parent = root
    Instance.new("UICorner", track).CornerRadius = UDim.new(0, 4)
    local fill = Instance.new("Frame")
    fill.Name = "Fill"
    fill.Size = UDim2.fromScale(0, 1)
    fill.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
    fill.BorderSizePixel = 0
    fill.ZIndex = 42
    fill.Parent = track
    Instance.new("UICorner", fill).CornerRadius = UDim.new(0, 4)
    local gradient = Instance.new("UIGradient")
    gradient.Color = FILL
    gradient.Parent = fill
    local cruiseTick = Instance.new("Frame")
    cruiseTick.Name = "CruiseTick"
    cruiseTick.AnchorPoint = Vector2.new(0.5, 0)
    cruiseTick.Size = UDim2.new(0, 2, 1, 0)
    cruiseTick.BackgroundColor3 = TEXT
    cruiseTick.BackgroundTransparency = 0.3
    cruiseTick.BorderSizePixel = 0
    cruiseTick.ZIndex = 43
    cruiseTick.Parent = track

    label(root, "GEAR", UDim2.fromOffset(34, 18), UDim2.fromOffset(12, 70), 11, DIM)
    local gears = {}
    for i = 1, 4 do
        gears[i] = pill(
            root,
            tostring(i),
            UDim2.fromOffset(20, 18),
            UDim2.fromOffset(44 + (i - 1) * 24, 70)
        )
    end
    local gearInfo = label(
        root,
        "",
        UDim2.fromOffset(74, 18),
        UDim2.new(1, -86, 0, 70),
        11,
        DIM,
        Enum.Font.GothamMedium
    )
    gearInfo.TextXAlignment = Enum.TextXAlignment.Right

    local shown: { [string]: any } = {}
    local function changed(key: string, value: any): boolean
        if shown[key] == value then
            return false
        end
        shown[key] = value
        return true
    end

    return {
        -- status = session:shipStatus(); hidden unless piloted.
        update = function(status)
            local piloted = status.piloted == true
            if changed("visible", piloted) then
                root.Visible = piloted
                rollPanel.Visible = piloted
            end
            if not piloted then
                return
            end
            local maxSpeed = math.max(status.maxSpeed or 1, 1)
            local text = string.format("%.0f", status.speed or 0)
            if changed("speed", text) then
                speed.Text = text
            end
            local frac = math.floor(math.clamp((status.speed or 0) / maxSpeed, 0, 1) * 200 + 0.5)
                / 200
            if changed("fill", frac) then
                fill.Size = UDim2.fromScale(frac, 1)
            end
            local tick = math.clamp((status.cruiseSpeed or 0) / maxSpeed, 0, 1)
            if changed("tick", tick) then
                cruiseTick.Position = UDim2.fromScale(tick, 0)
            end
            local boosting = status.boosting == true
            if changed("boost", boosting) then
                boost.BackgroundColor3 = if boosting then BOOST_ON else IDLE
                boost.TextColor3 = if boosting then Color3.fromRGB(20, 14, 8) else DIM
                gradient.Color = if boosting then FILL_BOOST else FILL
            end
            local gear = status.gear or 1
            if changed("gear", gear) then
                for i, p in gears do
                    p.BackgroundColor3 = if i == gear then SELECTED else IDLE
                    p.TextColor3 = if i == gear then TEXT else DIM
                end
                gearInfo.Text = gearText(status.gearMult or 1)
            end
        end,
        -- Current roll sensitivity level (1 heavy ..= 5 quick) for the input frames.
        rollSensitivity = function(): number
            return rollLevel
        end,
        destroy = function()
            root:Destroy()
            rollPanel:Destroy()
        end,
    }
end

return ShipGauge
