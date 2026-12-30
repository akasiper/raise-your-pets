-- How long every action takes to show, from the frame it is made in, with the real relay, clients
-- and Lumina over simulated links (engine.luau). Uses only what every version of the code has, so an
-- older checkout can be measured the same way (LENS_CODE, see run.py); limits are checked only
-- for code that has them.
--
-- HTTP is as measured from outside against the dev host on 2026-12-29: 47 ms median, 61 ms p90.

local A, B = 823489021, 823489022
local HTTP = { rtt = 0.036, jitter = 0.022, loss = 0 }
local new = MODULES["ReplicatedStorage/Shared/LensPredict/Dent"] ~= nil

local function stats(list)
    table.sort(list)
    local function at(f)
        return (list[math.clamp(math.ceil(#list * f), 1, math.max(#list, 1))] or 0 / 0) * 1000
    end
    return at(0.5), at(0.9)
end

local function report(name, list)
    local mid, high = stats(list)
    print(string.format("  %-46s %5.0f ms median, %5.0f ms p90  (%d)", name, mid, high, #list))
    return mid
end

local function session(link, players, opts)
    LUMINA.restart()
    local server = newServer(opts or { http = HTTP })
    server.start()
    advance(clock + 0.5)
    local clients = {}
    for i = 1, players do
        clients[i] = server.join(if i == 1 then A elseif i == 2 then B else B + i, link)
    end
    return server, clients
end

local function peerPosition(client, other)
    local id = 64 + other.player:GetAttribute("LensSlot") * 2
    for _, pose in client.world:propPoses() do
        if pose.id == id or pose.id == id + 1 then
            return pose.cf.Position
        end
    end
    return nil
end

-- ── A click with the terraform tool ─────────────────────────────────────────

local function terraform(link)
    local server, clients = session(link, 2)
    local a, b = clients[1], clients[2]
    playFrames(server, 25, idle) -- every chunk around them has arrived
    local own, real, others, lumina = {}, {}, {}, {}
    for try = 1, 14 do
        playFrames(server, 2 + try * 0.0137, idle)
        local v = a.world:frame()
        local turn = try * 0.45
        local up = v.pos.Unit
        local out = v.camRot.LookVector * math.cos(turn) + v.camRot.RightVector * math.sin(turn)
        local eye = v.pos + up * 6 + out * 7
        local held = {}
        for i, client in { a, b } do
            held[i] = table.clone(client.Client.terrain.chunks)
        end
        -- The first frame in which a chunk is another mesh than at the click.
        local function changed(i, client, sent)
            for key, mesh in client.Client.terrain.chunks do
                if held[i][key] and held[i][key] ~= mesh and not (sent and mesh.guess) then
                    return true
                end
            end
            return false
        end
        local from = clock
        local strokes, knew = LUMINA.terraforms(), nil
        a.world:requestTerraform(eye, -up, try % 3 == 0, 2)
        local seen, sent, other = nil, nil, nil
        playFrames(server, 2.5, idle, function()
            knew = knew or (LUMINA.terraforms() > strokes and clock - from)
            seen = seen or (changed(1, a, false) and clock - from)
            sent = sent or (changed(1, a, true) and clock - from)
            other = other or (changed(2, b, true) and clock - from)
        end)
        if sent and other then
            table.insert(own, seen)
            table.insert(real, sent)
            table.insert(others, other)
            table.insert(lumina, knew)
        end
    end
    report("terraform: Lumina has it", lumina)
    local shown = report("terraform: the player's own picture changes", own)
    local mesh = report("terraform: Lumina's mesh on the own screen", real)
    report("terraform: on another player's screen", others)
    if new then
        check("terraform shows in the next frame", shown <= FRAME * 1000 + 1, shown)
        check(
            "Lumina's mesh takes one exchange",
            mesh < (link.rtt + 2 * link.jitter) * 1000 + 160,
            mesh
        )
    end
    check("no warnings", #server.warnings == 0, server.warnings[1])
end

-- ── Other players and world objects ─────────────────────────────────────────

-- Another player: how long ago they were where they are drawn, how far that is from where they are
-- on their own screen now, and how uneven the drawn movement is.
local function others(link)
    local server, clients = session(link, 2)
    local a, b = clients[1], clients[2]
    playFrames(server, 4, idle)
    local trail, ago, off, rough, objects, own, beside = {}, {}, 0, {}, {}, {}, {}
    local steps, last, speed = 0, nil, nil
    local control = bot(23, true)
    a.bytes, b.bytes = {}, {}
    playFrames(server, 90, function(c)
        return if c == b then control() else idle()
    end, function()
        local v = b.world:frame()
        table.insert(trail, { p = v.pos, at = clock })
        if #trail > 90 then
            table.remove(trail, 1)
        end
        if #trail > 2 then
            local x, y, z = trail[#trail].p, trail[#trail - 1].p, trail[#trail - 2].p
            table.insert(own, (x - y - (y - z)).Magnitude)
        end
        local p = peerPosition(a, b)
        if not p then
            return
        end
        local _, tick = a.world:frame()
        local truth = LUMINA.player(A)
        if tick and truth then
            table.insert(objects, (truth.tick - tick) / 30)
        end
        if v.vel.Magnitude > 4 then
            local best, at = math.huge, 0
            for i = 2, #trail do
                local q, r = trail[i - 1], trail[i]
                local d = r.p - q.p
                local f = if d.Magnitude > 0
                    then math.clamp((p - q.p):Dot(d) / d:Dot(d), 0, 1)
                    else 1
                local far = (q.p + d * f - p).Magnitude
                if far <= best then
                    best, at = far, q.at + (r.at - q.at) * f
                end
            end
            table.insert(beside, best)
            if best < 0.5 then
                table.insert(ago, clock - at)
            end
            off += (p - v.pos).Magnitude
            steps += 1
            if last then
                local now = (p - last) / FRAME
                if speed then
                    table.insert(rough, (now - speed).Magnitude * FRAME)
                end
                speed = now
            end
        end
        last = p
    end)
    local lag = report("another player: drawn this far in the past", ago)
    report("world objects and effects: behind Lumina", objects)
    local mid, high = stats(rough)
    local ownMid, ownHigh = stats(own)
    local _, aside = stats(beside)
    print(
        string.format(
            "  another player: %.2f m from where they are now (mean while moving); uneven steps %.1f mm median, %.1f mm p90 (their own screen %.1f and %.1f); beside their path %.0f mm p90; %.2f KB/s, %.1f packets/s",
            off / steps,
            mid,
            high,
            ownMid,
            ownHigh,
            aside,
            a.bytes.Peers.down / 90000,
            a.bytes.Peers.packets / 90
        )
    )
    if new then
        check("others are at most a trip behind", lag < (link.rtt + link.jitter) * 1000 + 110, lag)
    end
end

-- ── The own keys, as Lumina and the player see them ─────────────────────────

local function keys(link)
    local server, clients = session(link, 1)
    local a = clients[1]
    playFrames(server, 6, idle)
    local seen, knew = {}, {}
    for try = 1, 20 do
        playFrames(server, 1.6 + try * 0.0137, idle)
        local rest, there = a.world:frame().pos, LUMINA.player(A)
        local from = clock
        local own, lumina = nil, nil
        playFrames(server, 1, function()
            local k = idle()
            k.jump = clock - from < FRAME * 1.5
            return k
        end, function()
            own = own or ((a.world:frame().pos - rest).Magnitude > 0.02 and clock - from)
            local p = LUMINA.player(A)
            local up = Vector3.new(p.x - there.x, p.y - there.y, p.z - there.z)
            lumina = lumina or (up.Magnitude > 0.02 and clock - from)
        end)
        if own and lumina then
            table.insert(seen, own)
            table.insert(knew, lumina)
        end
    end
    report("jump: the own picture changes", seen)
    report("jump: Lumina has it", knew)
end

for _, l in
    {
        { rtt = 0.05, jitter = 0.01, loss = 0.01 },
        { rtt = 0.15, jitter = 0.03, loss = 0.02 },
        { rtt = 0.3, jitter = 0.08, loss = 0.05 },
    }
do
    print(
        string.format(
            "-- player to Roblox server: %.0f ms round trip, %.0f%% loss",
            l.rtt * 1000,
            l.loss * 100
        )
    )
    keys(l)
    others(l)
    terraform(l)
end

-- ── A guess that does not come true, and an answer that gets lost ───────────

-- Every chunk both hold in full detail is the same mesh on both screens, and Lumina's.
local function sameGround(a, b)
    local mine, theirs = a.Client.terrain.chunks, b.Client.terrain.chunks
    local count = 0
    for key, mesh in mine do
        local other = theirs[key]
        if mesh.guess or (other and other.guess) then
            return false, `{key} is a guess`
        elseif other and other.lod == mesh.lod then
            count += 1
            for i, v in mesh.verts or {} do
                if not other.verts or v ~= other.verts[i] then
                    return false, key
                end
            end
        end
    end
    return count > 0, count
end

if new then
    local link = { rtt = 0.15, jitter = 0.02, loss = 0 }
    local server, clients = session(link, 2)
    local a, b = clients[1], clients[2]
    playFrames(server, 25, idle)
    local v = a.world:frame()
    local up = v.pos.Unit
    local eye = v.pos + up * 6 + v.camRot.LookVector * 7
    local function guesses()
        local n = 0
        for _, mesh in a.Client.terrain.chunks do
            n += if mesh.guess then 1 else 0
        end
        return n
    end

    server.loseTerraform = true
    local old = table.clone(b.Client.terrain.chunks)
    a.world:requestTerraform(eye, -up, false, 3)
    check("the stroke shows as a guess", guesses() > 0)
    playFrames(server, 6, idle)
    local changed = 0
    for key, mesh in b.Client.terrain.chunks do
        changed += if old[key] and old[key] ~= mesh then 1 else 0
    end
    check("the answer was lost", server.loseTerraform == false)
    check("a lost answer still brings the ground to everyone", changed > 0, changed)
    local same, why = sameGround(a, b)
    check("and both see the same", same, why)

    -- The request never reaches Lumina.
    server.httpBroken = true
    old = table.clone(a.Client.terrain.chunks)
    a.world:requestTerraform(eye + v.camRot.RightVector * 5, -up, true, 2)
    check("a second guess", guesses() > 0)
    playFrames(server, 0.4, idle)
    server.httpBroken = false
    playFrames(server, 7, idle)
    check("a stroke that never happened is taken back", guesses() == 0, guesses())
    local back = true
    for key, mesh in a.Client.terrain.chunks do
        for i, c in mesh.verts or {} do
            local was = old[key]
            back = back and (not was or was.lod ~= mesh.lod or (was.verts and was.verts[i] == c))
        end
    end
    check("to the ground as it was", back)
    same, why = sameGround(a, b)
    check("on both screens", same, why)
    print("-- lost terraform answer and lost request: both screens agree again")
end

-- ── A full server where everyone presses keys all the time ──────────────────

do
    local server, clients = session({ rtt = 0.08, jitter = 0.02, loss = 0.01 }, 10)
    local bots, times = {}, {}
    for i, c in clients do
        bots[c] = bot(i * 7, true)
    end
    for _, c in clients do
        c.bytes = {}
    end
    local real = LUMINA.frame
    LUMINA.frame = function(...)
        table.insert(times, clock)
        return real(...)
    end
    playFrames(server, 5, idle)
    playFrames(server, 130, function(c)
        return bots[c]()
    end)
    LUMINA.frame = real
    local gap, most, first = 0, 0, 1
    for i = 2, #times do
        gap = math.max(gap, times[i] - times[i - 1])
        while times[i] - times[first] > 60 do
            first += 1
        end
        most = math.max(most, i - first + 1)
    end
    local stalls = 0
    for _, c in clients do
        stalls += c.Client.prediction.stats.stalls
    end
    print(
        string.format(
            "-- 10 busy players for 130 s: at most %d posts in a minute, longest wait between two %.0f ms, %d stalls",
            most,
            gap * 1000,
            stalls
        )
    )
    local peers = clients[1].bytes.Peers
    print(
        string.format(
            "   other players' poses: %.1f KB/s and %.1f packets/s for each player",
            peers.down / 135000,
            peers.packets / 135
        )
    )
    if new then
        check("a full server tells less often", peers.packets / 135 < 40, peers.packets / 135)
        check("the request budget holds", most <= 480, most)
        check("no gap in the posts", gap < 0.4, gap)
        check("nobody is locked", stalls == 0, stalls)
    end
end
