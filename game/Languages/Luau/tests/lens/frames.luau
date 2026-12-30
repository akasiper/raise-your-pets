-- What one rendered frame costs a client, part by part. A real session is recorded once: every
-- message as it reached each client, and the keys of every frame. The recording is then played
-- to fresh clients as fast as it goes, so all versions of the code get the same input and only the
-- client's own work is on the clock. Versions that share a wire (`--base`) take turns on the same
-- recording, and what they draw and send is compared frame by frame.
--
-- Each frame counts with its fastest of ROUNDS plays: whatever else the machine did meanwhile is
-- not the game's cost. "raw" says what it was without that.

local SECONDS, WARM = tonumber(OPTIONS.seconds) or 60, 5
local ROUNDS = tonumber(OPTIONS.rounds) or 5
local WIDTH, HEIGHT = 1280, 720
local realClock = os.clock

local PREDICTS = MODULES["ReplicatedStorage/Shared/LensPredict/Predictor"] ~= nil

-- ── Recording ───────────────────────────────────────────────────────────────

local link = { rtt = 0.15, jitter = 0.02, loss = 0 }
-- Lumina's routes answer every version, but in real time.
local server = newServer({ routes = not PREDICTS })
server.start()
advance(clock + 0.5)
local real, virtual = LUMINA.now(), clock
local function pace()
    if not PREDICTS then
        LUMINA.sleep((clock - virtual) - (LUMINA.now() - real))
    end
end

local tapes = {}
do
    local bots = {}
    local names = { "ship", "foot" }
    for i, bot in { bot(11), bot(23, true) } do
        local client = server.join(823489020 + i, link)
        client.tape = {}
        bots[client] = bot
        tapes[i] = { name = names[i], messages = client.tape, frames = {}, client = client }
    end
    playFrames(server, SECONDS + WARM, function(client)
        local tape = if tapes[1].client == client then tapes[1] else tapes[2]
        local keys = if #tape.frames < 180 then idle() else bots[client]()
        table.insert(tape.frames, {
            at = clock,
            keys = table.clone(keys),
            world = server.storage:GetAttribute("LENS_WORLD"),
            slot = client.player:GetAttribute("LensSlot"),
        })
        return keys
    end, pace)
    for _, tape in tapes do
        tape.stats = PREDICTS and table.clone(tape.client.Client.prediction.p.stats)
    end
    -- The server stops here: from now on the recording is all there is.
    table.clear(events)
end
local folder = server.storage:FindFirstChild("LensStream")
local FIRST = WARM * 60 + 1
local COUNT = #tapes[1].frames - FIRST + 1

-- ── Playing ─────────────────────────────────────────────────────────────────

-- Messages by remote, then the calls the host makes every frame (LensViewport.ts), then one of the
-- two ways to draw: the software renderer's view or the GPU renderer's.
local PARTS = { "Snapshot", "Peers", "Mesh", "Edits", "input", "frame", "status", "view", "gpu" }

-- Calls `part(name, f, ...)` for each piece of work of each frame.
local function play(tape, modules, part, wrap, each)
    clock = tape.frames[1].at - FRAME
    local client = server.join(tape.client.player.UserId, link, modules, wrap)
    client.sent = {}
    local world = client.world
    local inbox = {}
    for _, name in { "Snapshot", "Peers", "Mesh", "Edits" } do
        local r = folder:FindFirstChild(name)
        if r then
            inbox[name] = r.view(client).OnClientEvent.fire
        end
    end
    local input, frame, status, view, gpu =
        world.sendInput, world.frame, world.shipStatus, world.buildView, world.gpuView
    local next = 1
    for n, taped in tape.frames do
        server.storage:SetAttribute("LENS_WORLD", taped.world)
        client.player:SetAttribute("LensSlot", taped.slot)
        local message = tape.messages[next]
        while message and message.at <= taped.at do
            clock = message.at
            part(
                n,
                message.name,
                inbox[message.name],
                table.unpack(message.args, 1, message.args.n)
            )
            next += 1
            message = tape.messages[next]
        end
        clock = taped.at
        if OPTIONS.paced then
            LUMINA.sleep(FRAME)
        end
        part(n, "input", input, world, taped.keys, FRAME)
        part(n, "frame", frame, world)
        part(n, "status", status, world)
        part(n, "view", view, world, WIDTH, HEIGHT)
        part(n, "gpu", gpu, world)
        if each then
            each(n, client)
        end
    end
    table.remove(server.clients)
    return client
end

local function timed(tape, modules)
    local times = {}
    for _, name in PARTS do
        times[name] = table.create(#tape.frames, 0)
    end
    collectgarbage("collect")
    play(tape, modules, function(n, name, f, ...)
        local from = realClock()
        f(...)
        times[name][n] += realClock() - from
    end)
    return times
end

-- Bytes each part leaves behind. Nothing is collected while counting.
local function garbage(tape, modules)
    local bytes = {}
    for _, name in PARTS do
        bytes[name] = table.create(#tape.frames, 0)
    end
    collectgarbage("collect")
    collectgarbage("stop")
    play(tape, modules, function(n, name, f, ...)
        local from = collectgarbage("count")
        f(...)
        bytes[name][n] += (collectgarbage("count") - from) * 1024
    end)
    collectgarbage("restart")
    return bytes
end

-- ── What is drawn and sent ──────────────────────────────────────────────────

local function put(out, v)
    if type(v) == "number" then
        table.insert(out, v)
    else
        table.insert(out, v.X)
        table.insert(out, v.Y)
        table.insert(out, v.Z)
    end
end

local function putTurn(out, cf)
    put(out, cf.LookVector)
    put(out, cf.UpVector)
end

local NUMBERS = {
    "x",
    "y",
    "z",
    "pos",
    "vel",
    "viewYaw",
    "camPitch",
    "camDist",
    "camAllowed",
    "squash",
    "detach",
    "speedFx",
    "atmosphere",
    "speed",
    "escapeVelocity",
    "gravity",
    "gear",
    "flags",
    "ballPos",
}

local function pictures(tape, modules)
    local list = {}
    local client = play(
        tape,
        modules,
        function(_, _, f, ...)
            f(...)
        end,
        nil,
        function(n, client)
            local v, tick = client.world:frame()
            local out = {}
            if v then
                put(out, tick or -1)
                for _, name in NUMBERS do
                    put(out, v[name])
                end
                putTurn(out, v.rot)
                putTurn(out, v.camRot)
                put(out, v.ship.pos)
                put(out, v.ship.vel)
                putTurn(out, v.ship.rot)
                put(out, v.ship.thrust)
            end
            for _, pose in client.world:propPoses() do
                put(out, pose.id)
                put(out, pose.cf.Position)
                putTurn(out, pose.cf)
                put(out, pose.scale)
            end
            local gpu = client.world:gpuView()
            put(out, gpu.farSkip)
            put(out, gpu.fogStart)
            put(out, gpu.fogEnd)
            put(out, gpu.eye)
            put(out, gpu.look)
            put(out, gpu.sunDir)
            list[n] = out
        end
    )
    return list, client
end

local function compare(name, a, b, sentA, sentB)
    local worst, same, at = 0, 0, 0
    for n, p in a do
        local q = b[n]
        local off = if #p == #q then 0 else math.huge
        for i, v in p do
            off = math.max(off, math.abs(v - (q[i] or math.huge)))
        end
        if off == 0 then
            same += 1
        elseif off > worst then
            worst, at = off, n
        end
    end
    local packets = #sentA == #sentB
    for i, x in sentA do
        packets = packets and hex(x) == hex(sentB[i])
    end
    print(
        `{name}: {same} of {#a} frames drawn exactly the same, largest difference {worst} (frame {at}); packets sent: {if packets
            then "the same"
            else "DIFFERENT"}`
    )
    check(name .. ": every frame is drawn as before", worst <= 1e-5, worst)
    check(name .. ": the same inputs are sent", packets)
end

-- ── Numbers ─────────────────────────────────────────────────────────────────

local function summary(list)
    local sorted = table.clone(list)
    table.sort(sorted)
    local sum = 0
    for _, v in sorted do
        sum += v
    end
    local n = #sorted
    return {
        mean = sum / n,
        median = sorted[(n + 1) // 2],
        p95 = sorted[math.ceil(n * 0.95)],
        worst = sorted[n],
    }
end

local GROUPS = {
    { "input and picture", { "input", "frame" } },
    { "snapshots (decode, compare, replay)", { "Snapshot" } },
    { "other players' messages", { "Peers" } },
    { "= prediction and state, all of it", { "input", "frame", "Snapshot", "Peers", "Edits" } },
    { "terrain, meshes, light messages", { "Mesh" } },
    { "HUD state (shipStatus)", { "status" } },
    { "GPU renderer's view (gpuView)", { "gpu" } },
    { "software renderer's view (buildView)", { "view" } },
    {
        "= everything, GPU renderer",
        { "input", "frame", "Snapshot", "Peers", "Edits", "Mesh", "status", "gpu" },
    },
}

local function pick(times, parts)
    local out = table.create(COUNT, 0)
    for _, name in parts do
        for i = 1, COUNT do
            out[i] += times[name][FIRST + i - 1]
        end
    end
    return out
end

local versions = { { name = "this code", modules = MODULES } }
if OPTIONS.base then
    table.insert(versions, 1, { name = "base", modules = BASE })
end

print(
    `{SECONDS} s at 60 frames/s, {link.rtt * 1000} ms round trip, {ROUNDS} rounds, times in us per frame`
)
for _, tape in tapes do
    for _, version in versions do
        version.best, version.raw = nil, {}
    end
    for _ = 1, ROUNDS do
        for _, version in versions do
            local times = timed(tape, version.modules)
            local best = version.best or times
            for name, list in times do
                for n, t in list do
                    best[name][n] = math.min(best[name][n], t)
                end
            end
            version.best = best
        end
    end
    -- Which frames ran a tick, got a snapshot or saw a key change: the same for all versions.
    local kinds = table.create(#tape.frames)
    do
        local sent, got = 0, false
        play(
            tape,
            versions[#versions].modules,
            function(_, name, f, ...)
                f(...)
                got = got or name == "Snapshot"
            end,
            nil,
            function(n, client)
                local keys, before = tape.frames[n].keys, tape.frames[math.max(n - 1, 1)].keys
                local pressed = false
                for k, v in keys do
                    pressed = pressed or (before[k] ~= v and k ~= "yaw")
                end
                kinds[n] = if got
                    then "with a snapshot"
                    elseif pressed then "with a key change"
                    elseif #client.sent > sent then "with a tick"
                    else "between ticks"
                sent, got = #client.sent, false
            end
        )
    end
    for _, version in versions do
        local bytes = garbage(tape, version.modules)
        print(`\n-- player {tape.name}, {version.name}`)
        print(
            string.format(
                "%-38s %7s %7s %7s %7s %9s %11s",
                "",
                "mean",
                "median",
                "p95",
                "worst",
                "ms per s",
                "bytes/frame"
            )
        )
        for _, group in GROUPS do
            local s = summary(pick(version.best, group[2]))
            print(
                string.format(
                    "%-38s %7.1f %7.1f %7.1f %7.1f %9.2f %11.0f",
                    group[1],
                    s.mean * 1e6,
                    s.median * 1e6,
                    s.p95 * 1e6,
                    s.worst * 1e6,
                    s.mean * 60000,
                    summary(pick(bytes, group[2])).mean
                )
            )
        end
        local all = pick(version.best, GROUPS[4][2])
        for _, kind in { "between ticks", "with a tick", "with a key change", "with a snapshot" } do
            local list = {}
            for i, t in all do
                if kinds[FIRST + i - 1] == kind then
                    table.insert(list, t)
                end
            end
            if #list > 0 then
                local s = summary(list)
                print(
                    string.format(
                        "  prediction, frames %-17s %7.1f %7.1f %7.1f %7.1f   %4d frames",
                        kind,
                        s.mean * 1e6,
                        s.median * 1e6,
                        s.p95 * 1e6,
                        s.worst * 1e6,
                        #list
                    )
                )
            end
        end
    end
    if tape.stats then
        print(
            `recorded: {tape.stats.confirms} answers, {tape.stats.corrections} corrected, {tape.stats.replayed} ticks replayed`
        )
    end
    if OPTIONS.base then
        local a, clientA = pictures(tape, BASE)
        local b, clientB = pictures(tape, MODULES)
        compare("player " .. tape.name, a, b, clientA.sent, clientB.sent)
    end
end

-- ── Where the time goes inside ──────────────────────────────────────────────

-- Own time of each function (without the ones below it that are listed too), us per frame. The
-- clock itself costs a little per call, so many small calls look worse than they are.
if OPTIONS.inside then
    local WATCH = {
        ["LensPredict/Motion"] = { "step", "input" },
        ["LensPredict/Predictor"] = { "step", "confirm", "frame", "reset" },
        ["LensPredict/Ring"] = { "saveState", "loadState", "copyState", "saveInput", "loadInput" },
        ["LensPredict/View"] = { "write", "mix", "pose", "blend", "place" },
        ["LensPredict/Ground"] = { "cameraReach", "deckCeiling", "deckSupport", "radius" },
        ["LensStream/Prediction"] = { "input", "advance", "frame", "receive" },
        ["LensStream/Client"] = { "update", "world", "propAt", "eachPeer" },
        ["LensStream/Sim"] = {
            "quantize",
            "readSnapshot",
            "putClientPacket",
            "decode",
            "writeInputFrame",
        },
        ["LensStream/Peers"] = { "receive", "each" },
        ["LensStream/Frame"] = { "decode", "each" },
        ["LensStream/Fx"] = { "poses", "particles", "transforms" },
        ["LensStream/TerrainDecode"] = { "records", "batch", "chunk", "far", "wanted" },
        ["LensStream/Playback"] = { "sample", "push", "tickAt" },
        ["LensStream/Clock"] = { "arrive", "at" },
        ["LensRenderer/StreamWorld"] = {
            "sendInput",
            "propPoses",
            "cameraPose",
            "updateCover",
            "buildView",
            "gpuView",
            "shipStatus",
        },
    }
    for _, tape in tapes do
        for _, version in versions do
            local found, stack, depth, counting = {}, {}, 0, false
            local function wrap(path, module)
                local short = string.gsub(path, "^ReplicatedStorage/Shared/", "")
                for _, name in WATCH[short] or {} do
                    local f = module[name]
                    if f then
                        local e = { name = `{short}.{name}`, calls = 0, own = 0, all = 0 }
                        table.insert(found, e)
                        module[name] = function(...)
                            depth += 1
                            stack[depth] = 0
                            local from = realClock()
                            local a, b, c = f(...)
                            local took = realClock() - from
                            if counting then
                                e.calls += 1
                                e.all += took
                                e.own += took - stack[depth]
                            end
                            depth -= 1
                            if depth > 0 then
                                stack[depth] += took
                            end
                            return a, b, c
                        end
                    end
                end
            end
            play(tape, version.modules, function(n, _, f, ...)
                counting = n >= FIRST
                f(...)
            end, wrap)
            table.sort(found, function(a, b)
                return a.own > b.own
            end)
            print(`\n-- inside: player {tape.name}, {version.name}`)
            print(string.format("%-34s %12s %8s %8s", "", "calls/frame", "own us", "with inner"))
            for _, e in found do
                if e.calls > 0 and e.own / COUNT * 1e6 >= 0.05 then
                    print(
                        string.format(
                            "%-34s %12.2f %8.2f %8.2f",
                            e.name,
                            e.calls / COUNT,
                            e.own / COUNT * 1e6,
                            e.all / COUNT * 1e6
                        )
                    )
                end
            end
        end
    end
end
