-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/StatsHud.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--[[
	Lumina engine runtime stats (Lens planet session — not Roblox Stats), opened from
	the Stats button: FPS, Lens render/mesh/stream timings, net, memory, chunks,
	triangles, position/altitude and kinematics.
]]
local StatsHud = {}

local function makeTextButton(parent, text, size, pos, bg)
    local b = Instance.new("TextButton")
    b.Name = "StatsButton"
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
    b.ZIndex = 80
    b.Parent = parent
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 10)
    local stroke = Instance.new("UIStroke")
    stroke.Thickness = 2
    stroke.Color = Color3.fromRGB(0, 0, 0)
    stroke.Transparency = 0.35
    stroke.Parent = b
    return b
end

local function row(parent, y, label): TextLabel
    local lab = Instance.new("TextLabel")
    lab.BackgroundTransparency = 1
    lab.Position = UDim2.fromOffset(12, y)
    lab.Size = UDim2.new(1, -24, 0, 18)
    lab.Font = Enum.Font.Gotham
    lab.TextSize = 12
    lab.TextXAlignment = Enum.TextXAlignment.Left
    lab.TextColor3 = Color3.fromRGB(200, 210, 230)
    lab.Text = label
    lab.ZIndex = 83
    lab.Parent = parent
    return lab
end

local function fmt3(v: Vector3): string
    return string.format("%.2f, %.2f, %.2f", v.X, v.Y, v.Z)
end

function StatsHud.mount(screen: ScreenGui)
    local btn = makeTextButton(
        screen,
        "Stats",
        UDim2.fromOffset(80, 34),
        UDim2.new(1, -186, 0, 12),
        Color3.fromRGB(36, 58, 72)
    )
    btn.Name = "StatsToggle"

    -- Always-visible Lumina FPS, left of the settings gear (gear spans x -232..-194).
    local fpsBadge = Instance.new("TextLabel")
    fpsBadge.Name = "LuminaFpsBadge"
    fpsBadge.AnchorPoint = Vector2.new(1, 0)
    fpsBadge.Position = UDim2.new(1, -240, 0, 12)
    fpsBadge.Size = UDim2.fromOffset(104, 34)
    fpsBadge.BackgroundColor3 = Color3.fromRGB(20, 24, 32)
    fpsBadge.BackgroundTransparency = 0.15
    fpsBadge.BorderSizePixel = 0
    fpsBadge.Font = Enum.Font.GothamBold
    fpsBadge.TextSize = 14
    fpsBadge.TextColor3 = Color3.fromRGB(200, 210, 230)
    fpsBadge.Text = "Lumina — FPS"
    fpsBadge.ZIndex = 80
    fpsBadge.Parent = screen
    Instance.new("UICorner", fpsBadge).CornerRadius = UDim.new(0, 10)
    local badgeStroke = Instance.new("UIStroke")
    badgeStroke.Thickness = 2
    badgeStroke.Color = Color3.fromRGB(0, 0, 0)
    badgeStroke.Transparency = 0.35
    badgeStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    badgeStroke.Parent = fpsBadge
    local FPS_GOOD = Color3.fromRGB(120, 230, 140)
    local FPS_OK = Color3.fromRGB(245, 210, 90)
    local FPS_BAD = Color3.fromRGB(245, 100, 90)
    local shownFps = -1

    local panel = Instance.new("Frame")
    panel.Name = "LuminaStatsPanel"
    panel.Visible = false
    panel.AnchorPoint = Vector2.new(1, 0)
    panel.Position = UDim2.new(1, -12, 0, 52)
    panel.Size = UDim2.fromOffset(340, 560)
    panel.BackgroundColor3 = Color3.fromRGB(14, 18, 24)
    panel.BackgroundTransparency = 0.06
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
    title.Text = "Lumina engine runtime stats"
    title.ZIndex = 82
    title.Parent = panel

    local labels = {
        fps = row(panel, 40, "Lumina FPS —"),
        fpsMin = row(panel, 58, "Lumina FPS (1s min) —"),
        frameMs = row(panel, 76, "Lumina frame — ms"),
        hbMs = row(panel, 94, "Lens render — ms"),
        physMs = row(panel, 112, "Lumina physics step — ms"),
        streamMs = row(panel, 130, "Lumina stream tick — ms"),
        ping = row(panel, 156, "Ping — ms"),
        rtt = row(panel, 174, "Lumina RTT — ms"),
        latency = row(panel, 192, "Latency (1-way) — ms"),
        recv = row(panel, 218, "Net recv — KB/s"),
        send = row(panel, 236, "Net send — KB/s"),
        packets = row(panel, 254, "Data packets —"),
        mem = row(panel, 280, "Lua memory — MB"),
        inst = row(panel, 298, "Lens frame —"),
        chunks = row(panel, 316, "Chunks loaded —"),
        tris = row(panel, 334, "Triangles drawn —"),
        parallel = row(panel, 352, "Mesh queue —"),
        sunVis = row(panel, 370, "Sun visibility —"),
        stream = row(panel, 388, "Far planet / LOD reach —"),
        pos = row(panel, 414, "Player pos —"),
        vel = row(panel, 432, "Velocity —"),
        accel = row(panel, 450, "Acceleration —"),
        alt = row(panel, 468, "Altitude —"),
        esc = row(panel, 486, "Escape velocity —"),
        ground = row(panel, 504, "Grounded —"),
    }

    local hint = Instance.new("TextLabel")
    hint.BackgroundTransparency = 1
    hint.Position = UDim2.fromOffset(12, 524)
    hint.Size = UDim2.new(1, -24, 0, 28)
    hint.Font = Enum.Font.Gotham
    hint.TextSize = 10
    hint.TextXAlignment = Enum.TextXAlignment.Left
    hint.TextYAlignment = Enum.TextYAlignment.Top
    hint.TextWrapped = true
    hint.TextColor3 = Color3.fromRGB(120, 130, 150)
    hint.Text =
        "FPS / frame / render / physics / stream = Lumina Lens planet session (comic renderer), not Roblox Stats. Lengths are Lumina meters (1 stud = 0.28 m)."
    hint.ZIndex = 82
    hint.Parent = panel

    btn.MouseButton1Click:Connect(function()
        panel.Visible = not panel.Visible
        local planet = screen:FindFirstChild("PlanetSettings")
        if panel.Visible and planet and planet:IsA("GuiObject") then
            planet.Visible = false
        end
    end)

    return {
        isOpen = function()
            return panel.Visible
        end,
        destroy = function()
            btn:Destroy()
            fpsBadge:Destroy()
            panel:Destroy()
        end,
        update = function(s)
            s = s or {}
            local fpsNow = math.floor((s.fps or 0) + 0.5)
            if fpsNow ~= shownFps then
                shownFps = fpsNow
                fpsBadge.Text = string.format("Lumina %d FPS", fpsNow)
                fpsBadge.TextColor3 = if fpsNow >= 55
                    then FPS_GOOD
                    elseif fpsNow >= 30 then FPS_OK
                    else FPS_BAD
            end
            if not panel.Visible then
                return
            end
            labels.fps.Text = string.format("Lumina FPS — %.0f", s.fps or 0)
            labels.fpsMin.Text =
                string.format("Lumina FPS (1s min) — %.0f", s.fps_min or s.fps or 0)
            labels.frameMs.Text = string.format("Lumina frame — %.2f ms", s.frame_ms or 0)
            labels.hbMs.Text = string.format(
                "Lens render — %.2f ms (geometry %.1f · shading %.1f)",
                s.render_ms or 0,
                s.geometry_ms or 0,
                s.resolve_ms or 0
            )
            labels.physMs.Text = string.format("Lumina physics step — %.2f ms", s.physics_ms or 0)
            labels.streamMs.Text = string.format("Lumina stream tick — %.1f ms", s.stream_ms or 0)
            labels.ping.Text = string.format("Ping — %.0f ms", s.ping_ms or 0)
            labels.rtt.Text = string.format(
                "Lumina RTT — %s",
                if s.lumina_rtt_ms ~= nil then string.format("%.0f ms", s.lumina_rtt_ms) else "—"
            )
            labels.latency.Text = string.format(
                "Latency (1-way) — %s",
                if s.latency_ms ~= nil then string.format("%.0f ms", s.latency_ms) else "—"
            )
            labels.recv.Text = string.format("Net recv — %.1f KB/s", s.net_recv_kbs or 0)
            labels.send.Text = string.format("Net send — %.1f KB/s", s.net_send_kbs or 0)
            labels.packets.Text = string.format(
                "Data packets — in %d · out %d",
                s.packets_in or 0,
                s.packets_out or 0
            )
            labels.mem.Text = string.format("Lua memory — %.1f MB", s.lua_mb or 0)
            labels.inst.Text = string.format("Lens frame — %s", s.lens_frame or "—")
            labels.chunks.Text = string.format("Chunks loaded — %d", s.chunks or 0)
            labels.tris.Text = string.format("Triangles drawn — %d", s.triangles or 0)
            labels.parallel.Text = string.format(
                "Mesh queue — %d · last %.1f ms · drawn %d chunks",
                s.mesh_queue or 0,
                s.mesh_ms or 0,
                s.chunks_drawn or 0
            )
            labels.sunVis.Text =
                string.format("Sun visibility — %.0f%%", (s.sun_visibility or 0) * 100)
            labels.stream.Text = string.format(
                "Far planet / LOD reach — %s · %.0f m",
                if s.far_mode then "orbit" else "surface",
                s.cover_reach or 0
            )
            if typeof(s.pos) == "Vector3" then
                labels.pos.Text = "Player pos — " .. fmt3(s.pos) .. " m"
            elseif typeof(s.player_pos_m) == "Vector3" then
                labels.pos.Text = "Player pos — " .. fmt3(s.player_pos_m) .. " m"
            else
                labels.pos.Text = "Player pos — —"
            end
            if typeof(s.vel) == "Vector3" then
                labels.vel.Text =
                    string.format("Velocity — %s (%.2f m/s)", fmt3(s.vel), s.vel.Magnitude)
            else
                labels.vel.Text = "Velocity — —"
            end
            if typeof(s.accel) == "Vector3" then
                labels.accel.Text = "Acceleration — " .. fmt3(s.accel) .. " m/s²"
            else
                labels.accel.Text = "Acceleration — —"
            end
            labels.alt.Text = string.format(
                "Altitude — %.1f m (r = %.1f m)",
                s.altitude or s.altitude_m or 0,
                s.radial_m or (typeof(s.pos) == "Vector3" and s.pos.Magnitude) or 0
            )
            labels.esc.Text = string.format("Escape velocity — %.2f m/s", s.escape_velocity or 0)
            labels.ground.Text = "Grounded — " .. (if s.grounded then "yes" else "no")
        end,
    }
end

return StatsHud
