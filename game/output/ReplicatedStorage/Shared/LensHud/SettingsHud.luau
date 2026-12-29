-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/SettingsHud.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--[[
	Display settings, opened from the gear button left of Stats: renderer (GPU at native
	screen resolution, or the classic comic software renderer), comic style on/off, and the
	classic renderer's resolution (Auto = dynamic resolution, or a fixed size from 216p up
	to 4K). LensViewport owns the switching; this module only shows the choices.
]]
local SettingsHud = {}

local IDLE = Color3.fromRGB(34, 40, 54)
local SELECTED = Color3.fromRGB(46, 120, 200)

local function makeButton(parent, text, size, pos, bg)
    local b = Instance.new("TextButton")
    b.Size = size
    b.Position = pos
    b.BackgroundColor3 = bg
    b.TextColor3 = Color3.fromRGB(255, 255, 255)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 13
    b.Text = text
    b.BorderSizePixel = 0
    b.AutoButtonColor = true
    b.Selectable = false
    b.ZIndex = 82
    b.Parent = parent
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 8)
    return b
end

local function makeLabel(parent, text, pos, size, textSize, color)
    local lab = Instance.new("TextLabel")
    lab.BackgroundTransparency = 1
    lab.Position = pos
    lab.Size = size
    lab.Font = Enum.Font.Gotham
    lab.TextSize = textSize
    lab.TextXAlignment = Enum.TextXAlignment.Left
    lab.TextYAlignment = Enum.TextYAlignment.Top
    lab.TextWrapped = true
    lab.TextColor3 = color
    lab.Text = text
    lab.ZIndex = 82
    lab.Parent = parent
    return lab
end

-- options: { { label: string, detail: string } }, index 1 = Auto. onSelect(index).
-- modes: { { id: string, label: string, detail: string } } listed under Renderer; onMode(id).
function SettingsHud.mount(
    screen: ScreenGui,
    options,
    onSelect: (number) -> (),
    modes,
    onMode: (string) -> ()
)
    local gear = makeButton(
        screen,
        "⚙",
        UDim2.fromOffset(38, 34),
        UDim2.new(1, -232, 0, 12),
        Color3.fromRGB(40, 48, 64)
    )
    gear.Name = "DisplaySettingsToggle"
    gear.TextSize = 20
    gear.ZIndex = 80
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 2
    stroke.Color = Color3.fromRGB(0, 0, 0)
    stroke.Transparency = 0.35
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = gear

    local panel = Instance.new("ScrollingFrame")
    panel.Name = "LensDisplaySettings"
    panel.Visible = false
    panel.AnchorPoint = Vector2.new(1, 0)
    panel.Position = UDim2.new(1, -12, 0, 52)
    panel.Size = UDim2.new(0, 280, 1, -64)
    panel.ScrollBarThickness = 4
    panel.ScrollingDirection = Enum.ScrollingDirection.Y
    panel.BackgroundColor3 = Color3.fromRGB(18, 20, 28)
    panel.BackgroundTransparency = 0.08
    panel.BorderSizePixel = 0
    panel.ZIndex = 81
    panel.Parent = screen
    Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)

    local title = makeLabel(
        panel,
        "Display settings",
        UDim2.fromOffset(10, 8),
        UDim2.new(1, -20, 0, 22),
        15,
        Color3.fromRGB(230, 235, 245)
    )
    title.Font = Enum.Font.GothamBold
    local function header(text: string, at: number)
        makeLabel(
            panel,
            text,
            UDim2.fromOffset(10, at),
            UDim2.new(1, -20, 0, 18),
            12,
            Color3.fromRGB(170, 180, 200)
        )
    end

    header("Renderer", 34)
    local modeButtons = {}
    local y = 56
    for _, mode in modes or {} do
        local btn = makeButton(panel, "", UDim2.new(1, -20, 0, 34), UDim2.fromOffset(10, y), IDLE)
        btn.Name = `Mode_{mode.id}`
        btn.TextXAlignment = Enum.TextXAlignment.Left
        btn.RichText = true
        btn.Text = `  {mode.label}  <font size="11" color="#A8B4CC">{mode.detail}</font>`
        btn.MouseButton1Click:Connect(function()
            onMode(mode.id)
        end)
        modeButtons[mode.id] = btn
        y += 40
    end

    header("Classic renderer resolution", y + 6)
    y += 28
    local buttons = {}
    for i, option in options do
        local btn = makeButton(panel, "", UDim2.new(1, -20, 0, 34), UDim2.fromOffset(10, y), IDLE)
        btn.Name = `Resolution{i}`
        btn.TextXAlignment = Enum.TextXAlignment.Left
        btn.RichText = true
        btn.Text = `  {option.label}  <font size="11" color="#A8B4CC">{option.detail}</font>`
        btn.MouseButton1Click:Connect(function()
            onSelect(i)
        end)
        buttons[i] = btn
        y += 40
    end

    local status = makeLabel(
        panel,
        "",
        UDim2.fromOffset(10, y + 4),
        UDim2.new(1, -20, 0, 34),
        12,
        Color3.fromRGB(220, 226, 238)
    )
    local hint = makeLabel(
        panel,
        "GPU draws the planet with your device's graphics chip at your screen's full resolution (up to 4K). Classic comic is the exact halftone software renderer; its Auto picks the sharpest size that keeps 60 FPS, and choosing a size switches to it.",
        UDim2.fromOffset(10, y + 42),
        UDim2.new(1, -20, 0, 96),
        10,
        Color3.fromRGB(140, 150, 170)
    )
    hint.Name = "Hint"
    panel.CanvasSize = UDim2.fromOffset(0, y + 146)

    local function setOpen(open: boolean)
        panel.Visible = open
        if open then
            for _, name in { "PlanetSettings", "LuminaStatsPanel" } do
                local other = screen:FindFirstChild(name)
                if other and other:IsA("GuiObject") then
                    other.Visible = false
                end
            end
        end
    end
    gear.MouseButton1Click:Connect(function()
        setOpen(not panel.Visible)
    end)
    -- Opening Stats or Planet closes this panel (one side panel at a time).
    for _, name in { "StatsToggle", "PlanetToggle" } do
        local other = screen:FindFirstChild(name)
        if other and other:IsA("GuiButton") then
            other.MouseButton1Click:Connect(function()
                setOpen(false)
            end)
        end
    end

    return {
        -- on[id] = true highlights that renderer button; label[id] overrides its text.
        setModes = function(on: { [string]: boolean }, labels: { [string]: string }?)
            for id, btn in modeButtons do
                btn.BackgroundColor3 = if on[id] then SELECTED else IDLE
                if labels and labels[id] then
                    btn.Text = labels[id]
                end
            end
        end,
        setSelected = function(index: number)
            for i, btn in buttons do
                btn.BackgroundColor3 = if i == index then SELECTED else IDLE
            end
        end,
        setStatus = function(text: string)
            status.Text = text
        end,
        isOpen = function()
            return panel.Visible
        end,
        destroy = function()
            gear:Destroy()
            panel:Destroy()
        end,
    }
end

return SettingsHud
