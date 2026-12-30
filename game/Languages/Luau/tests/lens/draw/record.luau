-- Records everything one client gets and does during a planned tour (walk, look around, dig, fly
-- up and down past the other player), one line each, for replay.luau to draw again and again.
local server = newServer({})
server.start()
advance(clock + 0.5)
local a = server.join(823489021, { rtt = 0.05, jitter = 0.01, loss = 0 })
local b = server.join(823489022, { rtt = 0.05, jitter = 0.01, loss = 0 })

local function num(v)
    return string.format("%.17g", v)
end
local function line(kind, ...)
    print(`>{kind} {num(clock)} {table.concat({ ... }, " ")}`)
end
local function word(v)
    if type(v) == "buffer" then
        return "x" .. hex(v)
    elseif type(v) == "boolean" then
        return if v then "T" else "F"
    elseif type(v) == "number" then
        return "n" .. num(v)
    end
    return "-"
end

local folder = server.storage:FindFirstChild("LensStream")
for _, name in { "Snapshot", "Mesh", "Peers", "Edits" } do
    folder:FindFirstChild(name).view(a).OnClientEvent:Connect(function(...)
        local args = table.pack(...)
        local out = { name }
        for i = 1, args.n do
            out[i + 1] = word(args[i])
        end
        line("M", table.unpack(out))
    end)
end

local worldText, slot = nil, nil
local function attributesNow()
    local text = server.storage:GetAttribute("LENS_WORLD")
    if text ~= worldText then
        worldText = text
        line("W", text)
    end
    local s = a.player:GetAttribute("LensSlot")
    if s ~= slot then
        slot = s
        line("S", word(s))
    end
end

local NAMES = { "moveX", "moveZ", "ascend", "roll", "gear", "yaw", "pitch", "zoom" }
local EDGES = { "jump", "interact", "boost" }
local function play(seconds, set, label)
    local keys = idle()
    for k, v in set do
        keys[k] = v
    end
    local partner = bot(23, true)
    local frames = 0
    playFrames(server, seconds, function(c)
        if c == b then
            return partner()
        end
        attributesNow()
        local out = {}
        for _, k in NAMES do
            table.insert(out, num(keys[k] or 0))
        end
        for _, k in EDGES do
            table.insert(out, word(keys[k] == true))
        end
        line("I", table.unpack(out))
        return table.clone(keys)
    end, function()
        keys.jump, keys.interact, keys.zoom = false, false, 0
        frames += 1
        if label and frames % 15 == 0 then
            line("C", label)
        end
    end)
end

local function dig(add, px, py)
    -- A ray through the middle of the view, like a click there.
    local eye, look = a.world:cameraPose()
    local f = (look - eye).Unit
    local up = Vector3.yAxis
    local r = f:Cross(up).Unit
    local dir = (f + r * px + r:Cross(f) * py).Unit
    line(
        "D",
        word(add),
        num(2.5),
        num(eye.X),
        num(eye.Y),
        num(eye.Z),
        num(dir.X),
        num(dir.Y),
        num(dir.Z)
    )
    a.Client.terraform(add, 2.5, eye, dir)
end

play(25, {}, nil) -- the ground arrives
play(2, { yaw = 0.05 }, "ground")
play(1, { pitch = -0.02 }, "ground")
play(2, { yaw = 0.05 }, "horizon")
play(2, { moveZ = 1 }, "walk")
play(1, { pitch = 0.03, yaw = 0.02 }, "props")
for i = 1, 6 do
    dig(i % 2 == 0, (i - 3) * 0.1, -0.1)
    play(0.5, {}, "edits")
end
play(1.5, { yaw = -0.03, jump = true }, "edits")
-- To the ship: turn until it is ahead and walk there.
for _ = 1, 40 do
    local snap = a.world:frame()
    if a.world:shipStatus().near then
        break
    end
    local to = snap.ship.pos - snap.pos
    local f, r = snap.camRot.LookVector, snap.camRot.RightVector
    local angle = math.atan2(to:Dot(r), to:Dot(f))
    play(0.4, { moveZ = 1, yaw = math.clamp(angle, -1, 1) / 24, jump = true }, "props")
end
line("N", tostring(a.world:shipStatus().near))
play(0.5, { interact = true }, "ship")
play(2, { ascend = 1 }, "takeoff")
play(4, { ascend = 1, moveZ = 1, boost = true }, "flight")
play(4, { moveZ = 1, yaw = 0.01, pitch = 0.01 }, "flight")
play(6, { moveZ = 1, gear = 2, boost = true, yaw = -0.01, ascend = 1 }, "fast")
play(3, { yaw = 0.04, pitch = 0.02 }, "space")
play(3, { pitch = -0.03, ascend = 1 }, "space")
play(6, { ascend = -1, moveZ = 1, gear = 2 }, "descent")
play(4, { ascend = -1, yaw = 0.03 }, "descent")
for _, w in server.warnings do
    line("X", w)
end
