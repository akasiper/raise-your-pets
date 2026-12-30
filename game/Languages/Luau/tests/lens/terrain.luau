-- How fast terrain arrives and what it costs meanwhile: after joining, on foot and flying, at three
-- round trips, with Lumina's real work on one slow core and links that carry only so much.
-- Uses only what every version of the code has, so an older checkout can be measured the same way
-- (LENS_CODE, see run.py). Run it with RAYON_NUM_THREADS=1: Lumina's node has one core.

local USER = 823489021
local HTTP = { rtt = 0.045, jitter = 0.01, loss = 0, slow = 4, rate = 1.25e6, fair = true }
local TAN_Y = math.tan(math.rad(35))
local TAN_X = TAN_Y * 16 / 9

local function has(chunks, c)
    local mesh = chunks[`{c.cx}_{c.cy}_{c.cz}`]
    return mesh ~= nil and mesh.lod == c.lod
end

-- Wanted chunks that are missing: all of them, those the camera sees, and how many of these have no
-- mesh in any detail (a hole; the others show their old detail meanwhile).
local function missing(client)
    local terrain = client.Client.terrain
    local list = terrain.wantedList
    if not list then
        return math.huge, math.huge, math.huge
    end
    local eye, target, up = client.world:cameraPose()
    local f = (target - eye).Unit
    local right = f:Cross(up).Unit
    local top = right:Cross(f)
    local cell = terrain.blockSize * 8
    local reach = cell * 0.8661
    local all, seen, holes = 0, 0, 0
    for _, c in list do
        if not has(terrain.chunks, c) then
            all += 1
            local d = Vector3.new((c.cx + 0.5) * cell, (c.cy + 0.5) * cell, (c.cz + 0.5) * cell)
                - eye
            local w = d:Dot(f)
            if
                w > -reach
                and math.abs(d:Dot(right)) - w * TAN_X < reach * math.sqrt(1 + TAN_X * TAN_X)
                and math.abs(d:Dot(top)) - w * TAN_Y < reach * math.sqrt(1 + TAN_Y * TAN_Y)
            then
                seen += 1
                holes += if terrain.chunks[`{c.cx}_{c.cy}_{c.cz}`] then 0 else 1
            end
        end
    end
    return all, seen, holes
end

-- FNV-1a over every number of every chunk, in key order.
local function fingerprint(chunks)
    local keys, h, b = {}, 2166136261, buffer.create(8)
    for key in chunks do
        table.insert(keys, key)
    end
    table.sort(keys)
    local function mix(v)
        buffer.writef64(b, 0, v)
        for at = 0, 4, 4 do
            h = bit32.bxor(h, buffer.readu32(b, at))
            h = (h % 65536 * 16777619 + (h // 65536 * 16777619 % 65536) * 65536) % 4294967296
        end
    end
    local tris = 0
    for _, key in keys do
        local mesh = chunks[key]
        tris += mesh.triCount
        for _, v in { mesh.cx, mesh.cy, mesh.cz, mesh.lod, mesh.vertCount, mesh.triCount } do
            mix(v)
        end
        if mesh.triCount > 0 then
            for _, part in { "verts", "normals", "light", "tris", "mats" } do
                for _, v in mesh[part] or {} do
                    mix(v)
                end
            end
            for _, v in { mesh.centerX, mesh.centerY, mesh.centerZ, mesh.boundRadius } do
                mix(v)
            end
        end
    end
    return string.format("%08x", h), #keys, tris
end

local function count(t)
    local n = 0
    for _ in t do
        n += 1
    end
    return n
end

-- The finished picture in four directions, terrain only: a hash over every pixel. The camera is put
-- on whole centimetres, so it is the same in every run.
local function picture(client)
    local width, height = 480, 270
    local lens = client.lens
    local world = client.world
    local worker = lens("LensRenderer/PlanetBands").newWorker(width, height, 0, height)
    worker:apply(world:meshUpdate({}, {}))
    local h, colours = 2166136261, {}
    local pose, yaw = world.cameraPose, world.lookYaw
    function world.cameraPose()
        local angle = yaw * math.pi / 2
        local eye = client.world:frame().pos
        eye = Vector3.new(math.round(eye.X * 100), math.round(eye.Y * 100), math.round(eye.Z * 100))
            / 100
        local up = eye.Unit
        eye += up * 3
        local side = up:Cross(Vector3.new(0, 0, 1)).Unit
        local ahead = side:Cross(up)
        local to = side * math.cos(angle) + ahead * math.sin(angle) - up * 0.2
        return eye, eye + to, up
    end
    for turn = 0, 3 do
        yaw = turn
        local view = world:buildView(width, height)
        view.props, view.particles = {}, {}
        view.px, view.py, view.pz = view.ex, view.ey, view.ez
        local resolve = view.resolve
        resolve.casters, resolve.fxTick, resolve.atmosphere = {}, 0, 1
        resolve.speedLines, resolve.speedNdcX, resolve.speedNdcY = nil, 0, 0
        local rgba = worker:render(view)
        for at = 0, width * height * 4 - 4, 4 do
            local v = buffer.readu32(rgba, at)
            h = bit32.bxor(h, v)
            h = (h % 65536 * 16777619 + (h // 65536 * 16777619 % 65536) * 65536) % 4294967296
            colours[v] = true
        end
    end
    world.cameraPose = pose
    return string.format("%08x", h), count(colours)
end

-- Longest time one frame of `client` spent on its messages and its update, in ms.
local function costs(client)
    local last, worst, total = nil, 0, 0
    return function()
        local now = client.frameCost
        for _, s in client.cost do
            now += s
        end
        if last then
            worst = math.max(worst, now - last)
            total += now - last
        end
        last = now
        return worst * 1000, total * 1000
    end
end

-- What the renderer does with new chunks each frame: packs them once (main thread), and unpacks
-- that packet in every drawing Actor. Returns the longest frame of each, in ms, at every call.
local function intake(client)
    local Bands = client.lens("LensRenderer/PlanetBands")
    local published, far = {}, {}
    local pack, unpack = 0, 0
    return function()
        local from = os.clock()
        local packet = Bands.pack(client.world:meshUpdate(published, far))
        local packed = os.clock()
        Bands.unpack(packet)
        pack = math.max(pack, packed - from)
        unpack = math.max(unpack, os.clock() - packed)
        return pack * 1000, unpack * 1000
    end
end

local function setup(rtt, players, rate)
    LUMINA.restart()
    math.randomseed(5)
    local server = newServer({ http = HTTP, cpu = 1 })
    server.start()
    advance(clock + 0.5)
    local clients = {}
    for i = 1, players do
        clients[i] =
            server.join(USER + i, { rtt = rtt, jitter = rtt * 0.1, loss = 0, rate = rate or 2.5e6 })
    end
    return server, clients
end

local function kb(client)
    return (if client.bytes.Mesh then client.bytes.Mesh.down else 0) / 1000
end

local prints = {}
for _, rtt in { 0.05, 0.15, 0.3 } do
    -- One player joins and stands still until everything is there.
    local server, clients = setup(rtt, 1)
    local a = clients[1]
    local from, posts = clock, server.posts
    local cost, render = costs(a), intake(a)
    local packed, unpacked = 0, 0
    local first, view, full, held = nil, nil, nil, 0
    while clock - from < 60 and not full do
        playFrames(server, FRAME, function() end)
        cost()
        packed, unpacked = render()
        local all, seen = missing(a)
        if not first and count(a.Client.terrain.chunks) > 0 then
            first = clock - from
        end
        if not view and seen == 0 then
            view = clock - from
        end
        held = if all == 0 then held + 1 else 0
        if held >= 3 then
            full = clock - from
        end
    end
    local worst, total = cost()
    local chunks = count(a.Client.terrain.chunks)
    local bytes = kb(a)
    playFrames(server, 6, function() end)
    local print1, n, tris = fingerprint(a.Client.terrain.chunks)
    local pixels, colours = picture(a)
    check(`{rtt}: the picture shows something`, colours > 50, colours)
    local terrain = a.Client.terrain
    local far = fingerprint({
        far = {
            cx = 0,
            cy = 0,
            cz = 0,
            lod = 0,
            vertCount = terrain.far.vertCount,
            triCount = #terrain.far.tris,
            verts = terrain.far.verts,
            light = terrain.far.light,
            tris = terrain.far.tris,
            mats = terrain.far.mats,
            centerX = terrain.complete,
            centerY = 0,
            centerZ = 0,
            boundRadius = 0,
        },
    })
    prints[rtt] = print1 .. far .. pixels
    print(
        string.format(
            "%3.0f ms, join: first chunk %.2f s, view complete %.2f s, all %d chunks %.2f s (%.0f chunks/s), %.0f KB, longest frame %.1f ms of %.0f ms, renderer intake %.1f ms and %.1f ms per Actor, %.1f posts/s, set %s (%d chunks, %d triangles), far planet %s, picture %s (%d colours)",
            rtt * 1000,
            first or -1,
            view or -1,
            chunks,
            full or -1,
            chunks / ((full or 60) - (first or 0)),
            bytes,
            worst,
            total,
            packed,
            unpacked,
            (server.posts - posts) / (clock - from),
            print1,
            n,
            tris,
            far,
            pixels,
            colours
        )
    )
    check(`{rtt}: everything arrives`, full ~= nil)
    check(`{rtt}: no warnings`, #server.warnings == 0, server.warnings[1])
end
check(
    "the same terrain at every round trip",
    prints[0.05] == prints[0.15] and prints[0.15] == prints[0.3]
)

for _, rtt in { 0.05, 0.15, 0.3 } do
    for _, how in { "walking", "flying" } do
        local server, clients = setup(rtt, 1)
        local a = clients[1]
        playFrames(server, 40, function() end)
        local walk = idle()
        walk.moveZ = 1
        if how == "flying" then
            playFrames(server, 20, function()
                local v = a.world:frame()
                if not v then
                    return idle()
                end
                local to = v.ship.pos - v.pos
                local keys = idle()
                if to.Magnitude > 5 then
                    keys.moveZ = math.clamp(to:Dot(v.camRot.LookVector) / to.Magnitude, -1, 1)
                    keys.moveX = math.clamp(to:Dot(v.camRot.RightVector) / to.Magnitude, -1, 1)
                end
                return keys
            end)
            local pressed = false
            playFrames(server, 1, function()
                local keys = idle()
                keys.interact = not pressed
                pressed = true
                return keys
            end)
            playFrames(server, 1, function()
                local keys = idle()
                keys.ascend = 1
                return keys
            end)
        end
        local stats = a.Client.prediction.p.stats
        local confirms, corrections = stats.confirms, stats.corrections
        local cost, bytes, start = costs(a), kb(a), clock
        local posts = server.posts
        server.ticks, server.tickTook, server.tickWorst = 0, 0, 0
        local frames, late, lacking, holes, holed, travelled = 0, 0, 0, 0, 0, 0
        local last = a.world:frame().pos
        playFrames(server, 20, function()
            return walk
        end, function()
            cost()
            local _, seen, hole = missing(a)
            frames += 1
            late += if seen > 0 then 1 else 0
            holes += hole
            holed += if hole > 0 then 1 else 0
            lacking += seen
            local at = a.world:frame().pos
            travelled += (at - last).Magnitude
            last = at
        end)
        local worst = cost()
        print(
            string.format(
                "%3.0f ms, %s %.0f m/s: view incomplete %.0f%% of the time (%.1f chunks), with holes %.0f%% (%.1f chunks), %.0f KB/s, %.2f posts/s, longest frame %.1f ms, %d of %d answers corrected, a tick POST took %.0f ms (at most %.0f)",
                rtt * 1000,
                how,
                travelled / 20,
                late / frames * 100,
                lacking / frames,
                holed / frames * 100,
                holes / frames,
                (kb(a) - bytes) / (clock - start),
                (server.posts - posts) / (clock - start),
                worst,
                stats.corrections - corrections,
                stats.confirms - confirms,
                server.tickTook / math.max(server.ticks, 1) * 1000,
                server.tickWorst * 1000
            )
        )
        check(
            `{rtt} {how}: corrections stay the exception`,
            (stats.corrections - corrections) < (stats.confirms - confirms) * 0.1
        )
    end
end

for _, link in { { 0.15, 1e5 }, { 0.6, 2.5e6 } } do
    -- A slow or far connection: Lumina's answers must still get through while terrain comes.
    local server, clients = setup(link[1], 1, link[2])
    local a = clients[1]
    local from, last, silence, locked = clock, nil, 0, 0
    local confirms, full = 0, nil
    while clock - from < 60 and not full do
        playFrames(server, FRAME, function() end)
        local p = a.Client.prediction.p
        if p and p.stats.confirms > confirms then
            confirms = p.stats.confirms
            silence = math.max(silence, clock - (last or clock))
            last = clock
        end
        locked += if last and a.Client.stalled() then 1 else 0
        if missing(a) == 0 then
            full = clock - from
        end
    end
    print(
        string.format(
            "%3.0f ms, join over %.0f KB/s: everything after %.1f s, at most %.0f ms without an answer from Lumina",
            link[1] * 1000,
            link[2] / 1000,
            full or -1,
            silence * 1000
        )
    )
    check("slow: everything arrives", full ~= nil)
    check("slow: never locked", locked == 0, locked)
end

for i, fair in { true, true, false } do
    -- They go different ways: two, then eight.
    local players = if i == 1 then 2 else 8
    HTTP.fair = fair
    local server, clients = setup(0.15, players)
    playFrames(server, 20, function() end)
    server.ticks, server.tickTook, server.tickWorst = 0, 0, 0
    local bytes, late, frames = 0, 0, 0
    for _, c in clients do
        bytes -= kb(c)
    end
    local posts, start, down = server.posts, clock, server.httpDown
    playFrames(server, 20, function(c)
        local keys = idle()
        local angle = table.find(clients, c) * math.pi / 4
        keys.moveX, keys.moveZ = math.cos(angle), math.sin(angle)
        return keys
    end, function()
        for _, c in clients do
            local _, seen = missing(c)
            late += if seen > 0 then 1 else 0
            frames += 1
        end
    end)
    for _, c in clients do
        bytes += kb(c)
    end
    print(
        string.format(
            "150 ms, %d players walking apart (%s): view incomplete %.0f%% of the time, %.0f KB/s together (%.0f KB/s from Lumina), %.2f posts/s, a tick POST took %.0f ms (at most %.0f)",
            players,
            if fair then "pipe shared" else "pipe in turn, the worst case",
            late / frames * 100,
            bytes / (clock - start),
            (server.httpDown - down) / 1000 / (clock - start),
            (server.posts - posts) / (clock - start),
            server.tickTook / server.ticks * 1000,
            server.tickWorst * 1000
        )
    )
    check(`{players} players: no warnings`, #server.warnings == 0, server.warnings[1])
end

do
    -- Digging while the terrain still loads: nobody may keep a mesh from before the dig.
    local server, clients = setup(0.3, 1)
    local a = clients[1]
    playFrames(server, 0.7, function() end)
    local before = {}
    for n = 1, 12 do
        playFrames(server, 0.2, function() end)
        for key, mesh in a.Client.terrain.chunks do
            before[key] = before[key] or mesh
        end
        local eye, target = a.world:cameraPose()
        local turn = CFrame.fromAxisAngle(a.world:frame().camRot.UpVector, n * 0.5)
        a.Client.terraform(n % 4 == 0, 2, eye, turn * (target - eye).Unit)
    end
    playFrames(server, 45, function() end)
    local b = server.join(USER + 9, { rtt = 0.05, jitter = 0, loss = 0 })
    playFrames(server, 45, function() end)
    local compared, stale, dug = 0, 0, 0
    for key, mesh in a.Client.terrain.chunks do
        local fresh = b.Client.terrain.chunks[key]
        if fresh and fresh.lod == mesh.lod then
            compared += 1
            stale += if fingerprint({ mesh }) ~= fingerprint({ fresh }) then 1 else 0
            local old = before[key]
            dug += if old
                    and old.lod == mesh.lod
                    and fingerprint({ mesh }) ~= fingerprint({ old })
                then 1
                else 0
        end
    end
    print(
        string.format(
            "300 ms, digging while loading: %d chunks compared with a new player's, %d changed by the digging, %d out of date",
            compared,
            dug,
            stale
        )
    )
    check("digging: compared", compared > 500, compared)
    check("digging: something changed", dug > 0)
    check("digging: nothing out of date", stale == 0, stale)
end

do
    -- Two players press keys without a pause and walk through new terrain: the most requests there
    -- can be. Roblox allows 500 in any minute.
    local server = setup(0.05, 2)
    local bots = { bot(3, true), bot(4, true) }
    local times, seen, most = {}, server.posts, 0
    playFrames(server, 150, function(c)
        return bots[table.find(server.clients, c)]()
    end, function()
        for _ = seen + 1, server.posts do
            table.insert(times, clock)
        end
        seen = server.posts
        while times[1] and clock - times[1] > 60 do
            table.remove(times, 1)
        end
        most = math.max(most, #times)
    end)
    print(string.format("busiest minute: %d requests", most))
    check("requests: below Roblox's limit", most < 500, most)
end
