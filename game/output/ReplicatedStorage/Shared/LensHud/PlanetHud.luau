-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/PlanetHud.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Bottom terraform tools + planet settings (size, LOD / chunk distance, load ahead,
-- unload behind, caves, presets). Current values and presets are Lumina's (its planet
-- `settings` reply, relayed by the server); Main only edits values and hands them to the
-- Lens session, and Lumina clamps them.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LensStream = require(script.Parent.Parent.LensStream)
local LensClient = require(script.Parent.Parent.LensStream.Client)
local StallNotice = require(script.Parent.StallNotice)

-- Seeds are u31 on the wire (Lumina's MAX_SEED).
local MAX_SEED = 2147483647

local PlanetHud = {}

local function makeTextButton(parent, text, size, pos, bg)
    local b = Instance.new("TextButton")
    b.Size = size
    b.Position = pos
    b.BackgroundColor3 = bg
    b.TextColor3 = Color3.fromRGB(255, 255, 255)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 14
    b.Text = text
    b.BorderSizePixel = 0
    b.AutoButtonColor = true
    b.Selectable = false
    b.Parent = parent
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 10)
    c.Parent = b
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 2
    stroke.Color = Color3.fromRGB(0, 0, 0)
    stroke.Transparency = 0.35
    stroke.Parent = b
    return b
end

function PlanetHud.mount(screen, hooks)
    hooks = hooks or {}
    local stallNotice = StallNotice.mount(screen)
    local bar = Instance.new("Frame")
    bar.Name = "PlanetTerraformBar"
    bar.AnchorPoint = Vector2.new(0.5, 1)
    bar.Position = UDim2.new(0.5, 0, 1, -16)
    -- Half size vs original 320×60 bar
    bar.Size = UDim2.fromOffset(160, 30)
    bar.BackgroundColor3 = Color3.fromRGB(12, 14, 20)
    bar.BackgroundTransparency = 0.1
    bar.BorderSizePixel = 0
    bar.ZIndex = 80
    bar.Parent = screen
    Instance.new("UICorner", bar).CornerRadius = UDim.new(0, 8)

    local tool = "none"
    local GREEN = Color3.fromRGB(28, 160, 72)
    local GREEN_ON = Color3.fromRGB(60, 220, 100)
    local RED = Color3.fromRGB(190, 40, 40)
    local RED_ON = Color3.fromRGB(255, 70, 70)

    local addBtn =
        makeTextButton(bar, "ADD TERRAIN", UDim2.fromOffset(70, 22), UDim2.fromOffset(6, 4), GREEN)
    addBtn.TextSize = 10
    addBtn.ZIndex = 81
    local remBtn =
        makeTextButton(bar, "REMOVE", UDim2.fromOffset(70, 22), UDim2.fromOffset(84, 4), RED)
    remBtn.TextSize = 10
    remBtn.ZIndex = 81

    local function select(which)
        tool = which
        addBtn.BackgroundColor3 = if which == "add" then GREEN_ON else GREEN
        remBtn.BackgroundColor3 = if which == "remove" then RED_ON else RED
        addBtn.Text = if which == "add" then "ADD ✓" else "ADD TERRAIN"
        remBtn.Text = if which == "remove" then "REMOVE ✓" else "REMOVE"
        if hooks.onTool then
            hooks.onTool(tool)
        end
    end
    addBtn.MouseButton1Click:Connect(function()
        select(if tool == "add" then "none" else "add")
    end)
    remBtn.MouseButton1Click:Connect(function()
        select(if tool == "remove" then "none" else "remove")
    end)

    local gear = makeTextButton(
        screen,
        "Planet",
        UDim2.fromOffset(80, 34),
        UDim2.new(1, -96, 0, 12),
        Color3.fromRGB(40, 48, 64)
    )
    gear.Name = "PlanetToggle"
    gear.ZIndex = 80

    -- Scrolls when the screen is shorter than the content; rows are laid out top to bottom.
    local panel = Instance.new("ScrollingFrame")
    panel.Name = "PlanetSettings"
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

    local title = Instance.new("TextLabel")
    title.BackgroundTransparency = 1
    title.Size = UDim2.new(1, -16, 0, 26)
    title.Position = UDim2.fromOffset(8, 6)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 15
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.TextColor3 = Color3.fromRGB(230, 235, 245)
    title.Text = "Planet settings"
    title.ZIndex = 82
    title.Parent = panel

    local function field(labelText, y, default)
        local lab = Instance.new("TextLabel")
        lab.BackgroundTransparency = 1
        lab.Position = UDim2.fromOffset(10, y)
        lab.Size = UDim2.fromOffset(150, 22)
        lab.Font = Enum.Font.Gotham
        lab.TextSize = 12
        lab.TextXAlignment = Enum.TextXAlignment.Left
        lab.TextColor3 = Color3.fromRGB(180, 190, 210)
        lab.Text = labelText
        lab.ZIndex = 82
        lab.Parent = panel
        local box = Instance.new("TextBox")
        box.Position = UDim2.fromOffset(168, y)
        box.Size = UDim2.fromOffset(96, 22)
        box.BackgroundColor3 = Color3.fromRGB(40, 44, 58)
        box.TextColor3 = Color3.new(1, 1, 1)
        box.Font = Enum.Font.Gotham
        box.TextSize = 12
        box.Text = if default == nil then "" else tostring(default)
        box.ClearTextOnFocus = false
        box.Selectable = true
        box.ZIndex = 82
        box.Parent = panel
        -- No default selection highlight rectangle while focusing fields
        local noSel = Instance.new("ImageLabel")
        noSel.Name = "EmptySelection"
        noSel.BackgroundTransparency = 1
        noSel.ImageTransparency = 1
        noSel.Size = UDim2.fromScale(1, 1)
        noSel.Visible = false
        noSel.Parent = box
        box.SelectionImageObject = noSel
        Instance.new("UICorner", box).CornerRadius = UDim.new(0, 4)
        return box
    end

    local defaults = (LensClient.world() or {}).settings or {}
    local radiusBox = field("Radius m (24-1M)", 36, defaults.planet_radius)
    local chunksBox = field("Max chunks (≤200k)", 62, defaults.max_loaded_chunks)
    local distBox = field("Chunk distance", 88, defaults.max_chunk_distance)
    local aheadBox =
        field("Load ahead", 114, (defaults.renderer and defaults.renderer.look_ahead_chunks) or 30)
    local behindBox = field(
        "Unload behind",
        140,
        (defaults.renderer and defaults.renderer.unload_behind_chunks) or 15
    )
    local caveSizeBox = field("Cave size", 166, defaults.cave_size)
    local caveDensBox = field("Cave tunnels", 192, defaults.cave_density)
    local caveRareBox = field("Cave rarity 0-1", 218, defaults.cave_rarity)
    local blockBox = field("Block size m (↓=HD)", 244, defaults.block_size)
    local seedBox = field("Seed", 270, defaults.seed or 0)

    local seedHint = Instance.new("TextLabel")
    seedHint.BackgroundTransparency = 1
    seedHint.Position = UDim2.fromOffset(10, 294)
    seedHint.Size = UDim2.new(1, -20, 0, 28)
    seedHint.Font = Enum.Font.Gotham
    seedHint.TextSize = 11
    seedHint.TextWrapped = true
    seedHint.TextXAlignment = Enum.TextXAlignment.Left
    seedHint.TextYAlignment = Enum.TextYAlignment.Top
    seedHint.TextColor3 = Color3.fromRGB(140, 150, 170)
    seedHint.Text = `Seed range: min 0, max {MAX_SEED}. Same seed = same planet.`
    seedHint.ZIndex = 82
    seedHint.Parent = panel

    local presetLab = Instance.new("TextLabel")
    presetLab.BackgroundTransparency = 1
    presetLab.Position = UDim2.fromOffset(10, 362)
    presetLab.Size = UDim2.new(1, -20, 0, 18)
    presetLab.Font = Enum.Font.GothamBold
    presetLab.TextSize = 12
    presetLab.TextXAlignment = Enum.TextXAlignment.Left
    presetLab.TextColor3 = Color3.fromRGB(200, 210, 230)
    presetLab.Text = "Templates"
    presetLab.ZIndex = 82
    presetLab.Parent = panel

    local function readPatch()
        return {
            planet_radius = tonumber(radiusBox.Text) or defaults.planet_radius,
            max_loaded_chunks = tonumber(chunksBox.Text) or defaults.max_loaded_chunks,
            max_chunk_distance = tonumber(distBox.Text) or defaults.max_chunk_distance,
            renderer = {
                look_ahead_chunks = tonumber(aheadBox.Text) or 30,
                unload_behind_chunks = tonumber(behindBox.Text) or 15,
            },
            cave_size = tonumber(caveSizeBox.Text) or defaults.cave_size,
            cave_density = tonumber(caveDensBox.Text) or defaults.cave_density,
            cave_rarity = tonumber(caveRareBox.Text) or defaults.cave_rarity,
            block_size = tonumber(blockBox.Text) or defaults.block_size,
            seed = tonumber(seedBox.Text) or 0,
            cave_enabled = true,
        }
    end

    local function fillBoxes(s)
        if s.planet_radius then
            radiusBox.Text = tostring(s.planet_radius)
        end
        if s.max_loaded_chunks then
            chunksBox.Text = tostring(s.max_loaded_chunks)
        end
        if s.max_chunk_distance then
            distBox.Text = tostring(s.max_chunk_distance)
        end
        if s.renderer then
            if s.renderer.look_ahead_chunks then
                aheadBox.Text = tostring(s.renderer.look_ahead_chunks)
            end
            if s.renderer.unload_behind_chunks then
                behindBox.Text = tostring(s.renderer.unload_behind_chunks)
            end
        end
        if s.cave_size then
            caveSizeBox.Text = tostring(s.cave_size)
        end
        if s.cave_density then
            caveDensBox.Text = tostring(s.cave_density)
        end
        if s.cave_rarity then
            caveRareBox.Text = tostring(s.cave_rarity)
        end
        if s.block_size then
            blockBox.Text = tostring(s.block_size)
        end
        if s.seed then
            seedBox.Text = tostring(s.seed)
        end
    end

    local function applySettings(patch)
        if hooks.onSettings then
            hooks.onSettings(patch)
        end
    end

    local randomSeed = makeTextButton(
        panel,
        "Random seed",
        UDim2.new(1, -20, 0, 26),
        UDim2.fromOffset(10, 326),
        Color3.fromRGB(60, 80, 70)
    )
    randomSeed.ZIndex = 82
    randomSeed.TextSize = 12
    randomSeed.MouseButton1Click:Connect(function()
        seedBox.Text = tostring(Random.new():NextInteger(0, MAX_SEED))
        applySettings(readPatch())
    end)

    local apply = makeTextButton(
        panel,
        "Apply",
        UDim2.new(1, -20, 0, 32),
        UDim2.fromOffset(10, 390),
        Color3.fromRGB(50, 90, 160)
    )
    apply.ZIndex = 82
    apply.MouseButton1Click:Connect(function()
        applySettings(readPatch())
    end)

    local hint = Instance.new("TextLabel")
    hint.BackgroundTransparency = 1
    hint.Size = UDim2.new(1, -20, 0, 100)
    hint.Font = Enum.Font.Gotham
    hint.TextSize = 11
    hint.TextWrapped = true
    hint.TextXAlignment = Enum.TextXAlignment.Left
    hint.TextYAlignment = Enum.TextYAlignment.Top
    hint.TextColor3 = Color3.fromRGB(140, 150, 170)
    hint.Text =
        "Chunk distance = LOD view range (near rings full detail, farther rings low poly, beyond that the far planet). Load ahead = chunks preloaded in front of you. Unload behind = drop chunks past that many behind. Changing radius or block size rebuilds the planet."
    hint.ZIndex = 82
    hint.Parent = panel

    -- Template buttons from Lumina's presets (rebuilt when the streamed world changes).
    local presetButtons = {}
    local function layoutPresets()
        for _, b in presetButtons do
            b:Destroy()
        end
        table.clear(presetButtons)
        local info = LensClient.world() or {}
        local y = 384
        for _, p in info.presets or {} do
            local btn = makeTextButton(
                panel,
                p.label,
                UDim2.new(1, -20, 0, 30),
                UDim2.fromOffset(10, y),
                if p.id == "realistic"
                    then Color3.fromRGB(70, 55, 120)
                    else Color3.fromRGB(45, 70, 100)
            )
            btn.ZIndex = 82
            btn.TextSize = 13
            btn.MouseButton1Click:Connect(function()
                -- Templates change view/terrain knobs, not which planet you are on.
                local patch = table.clone(p.settings)
                patch.renderer = table.clone(p.settings.renderer)
                patch.seed = tonumber(seedBox.Text) or 0
                fillBoxes(patch)
                applySettings(patch)
            end)
            table.insert(presetButtons, btn)
            y += 36
        end
        apply.Position = UDim2.fromOffset(10, y + 6)
        hint.Position = UDim2.fromOffset(10, y + 46)
        panel.CanvasSize = UDim2.fromOffset(0, y + 156)
        if info.settings and next(defaults) == nil then
            defaults = info.settings
            fillBoxes(defaults)
        end
    end
    layoutPresets()
    local worldChanged = ReplicatedStorage:GetAttributeChangedSignal(LensStream.WORLD)
        :Connect(layoutPresets)

    gear.MouseButton1Click:Connect(function()
        panel.Visible = not panel.Visible
    end)

    return {
        getTool = function()
            return tool
        end,
        destroy = function()
            worldChanged:Disconnect()
            stallNotice.destroy()
            bar:Destroy()
            gear:Destroy()
            panel:Destroy()
        end,
        setSettingsDisplay = fillBoxes,
    }
end

return PlanetHud
