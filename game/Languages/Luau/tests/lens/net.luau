-- The real relay and the real clients against Lumina's real tick server and planet routes, over a
-- simulated late, uneven and lossy link (engine.luau, lumina/). Every claim about how it feels is
-- measured here.

local A, B = 823489021, 823489021 + 2 ^ 32 -- the same number once cut to 32 bits
local HOME = { rtt = 0.05, jitter = 0.01, loss = 0 }

-- Where each player's own screen had them during the last second, for comparing others with.
local trails = {}

local function still() end

local function play(server, seconds, control, each)
    playFrames(server, seconds, control, function()
        for _, client in server.clients do
            local v, trail = client.world:frame(), trails[client] or {}
            trails[client] = trail
            if v then
                table.insert(trail, { x = v.x, y = v.y, z = v.z, at = clock })
                if #trail > 90 then
                    table.remove(trail, 1)
                end
            end
        end
        if each then
            each()
        end
    end)
end

-- Whether both sides agree: within 5 s, three answers in a row are what the screen had already
-- shown. (Not simply the last one: who stops on a slope goes on sliding, and is corrected now and
-- then. A lasting mismatch is corrected every time and never gets there.)
local function settled(server, client)
    local stats, row = client.Client.prediction.p.stats, 0
    local confirms, corrections = stats.confirms, stats.corrections
    play(server, 5, still, function()
        if stats.corrections > corrections then
            row = if row >= 3 then row else 0
        elseif stats.confirms > confirms then
            row += stats.confirms - confirms
        end
        confirms, corrections = stats.confirms, stats.corrections
    end)
    return row >= 3 and not client.Client.stalled()
end

local function drawn(client)
    return (client.world:frame())
end

local function distance(v, p)
    return math.sqrt((v.x - p.x) ^ 2 + (v.y - p.y) ^ 2 + (v.z - p.z) ^ 2)
end

-- How far what `client` draws of itself is from Lumina's state (for a player who stands).
local function off(client)
    return distance(drawn(client), LUMINA.player(client.player.UserId))
end

-- How `client` draws another player: its LensRenderer props are what ends up on screen.
local function peer(client, other)
    local id = 64 + other.player:GetAttribute("LensSlot") * 2
    for _, pose in client.world:propPoses() do
        if pose.id == id or pose.id == id + 1 then
            return pose
        end
    end
    return nil
end

-- How far `client` draws another player from the path that player's own screen showed, and how
-- long ago they were there.
local function peerOff(client, other)
    local pose, trail = peer(client, other), trails[other]
    if not pose then
        return math.huge, 0
    end
    local at, best, bestAt = pose.cf.Position, math.huge, 0
    for i = 2, #trail do
        local p, q = trail[i - 1], trail[i]
        local dx, dy, dz = q.x - p.x, q.y - p.y, q.z - p.z
        local len = dx * dx + dy * dy + dz * dz
        local f = if len > 0
            then math.clamp(((at.X - p.x) * dx + (at.Y - p.y) * dy + (at.Z - p.z) * dz) / len, 0, 1)
            else 1
        local d = distance(
            { x = p.x + dx * f, y = p.y + dy * f, z = p.z + dz * f },
            { x = at.X, y = at.Y, z = at.Z }
        )
        if d <= best then
            best, bestAt = d, p.at + (q.at - p.at) * f
        end
    end
    return best, clock - bestAt
end

local function session(opts, links)
    LUMINA.restart()
    local server = newServer(opts)
    server.start()
    advance(clock + 0.5)
    table.clear(trails)
    local clients = {}
    for i, link in links do
        clients[i] = server.join(if i == 1 then A elseif i == 2 then B else B + i, link)
    end
    play(server, 3, still)
    return server, table.unpack(clients)
end

local function quiet(name, server)
    check(name .. ": no warnings", #server.warnings == 0, server.warnings[1])
    check(name .. ": every unreliable packet fits", server.oversized == 0, server.oversized)
end

local function clone(v, seen)
    if type(v) ~= "table" or getmetatable(v) then
        return v
    end
    seen = seen or {}
    if not seen[v] then
        local out = {}
        seen[v] = out
        for k, x in v do
            out[k] = if k == "field" or k == "terrain" then x else clone(x, seen)
        end
    end
    return seen[v]
end

-- ── A key shows in the frame it is pressed in ───────────────────────────────

-- The same frame twice from the same state, with and without the key: is there a difference?
-- `held`: keys that are down both times, for one that only changes what another does.
local function answers(client, keys, held)
    local Prediction = client.lens("LensStream/Prediction")
    local views = {}
    for i, change in { {}, keys } do
        local c = clone(client.Client.prediction)
        local raw = idle()
        for _, down in { held or {}, change } do
            for k, v in down do
                raw[k] = v
            end
        end
        raw.yawAbs, raw.pitchAbs =
            c.live.yaw + (raw.turn or 0), c.live.pitch / 8192 + (raw.tilt or 0)
        Prediction.input(c, raw)
        Prediction.advance(c, clock + FRAME, FRAME, function() end)
        views[i] = clone(Prediction.frame(c, FRAME))
    end
    local a, b = views[1], views[2]
    local change = distance(a, b)
        + (a.vel - b.vel).Magnitude
        + math.abs(a.camDist - b.camDist)
        + math.abs(a.squash - b.squash)
        + (a.rot.LookVector - b.rot.LookVector).Magnitude
        + (a.ship.pos - b.ship.pos).Magnitude
        + (a.ship.rot.UpVector - b.ship.rot.UpVector).Magnitude
        + (a.ship.rot.LookVector - b.ship.rot.LookVector).Magnitude
        + math.abs(a.camPitch - b.camPitch)
        + (a.camRot.LookVector - b.camRot.LookVector).Magnitude
        + (if a.flags ~= b.flags then 1 else 0)
        + math.abs(a.gear - b.gear)
    return change
end

-- Every action must show in the very next frame: in a frame with a tick and in one between ticks,
-- so four frames in a row are tried, with `keep` going on in between.
local function allAnswer(server, client, actions, keep, link)
    local least = {}
    for _ = 1, 4 do
        play(server, FRAME, keep)
        for name, action in actions do
            local change = answers(client, action[1], action[2])
            least[name] = math.min(least[name] or math.huge, change)
        end
    end
    for name, change in least do
        check(`{link}: shows in the next frame: {name}`, change > 1e-5, change)
    end
end

for _, l in
    {
        { name = " 50 ms", rtt = 0.05, jitter = 0.01, loss = 0 },
        { name = "150 ms", rtt = 0.15, jitter = 0.03, loss = 0 },
        { name = "300 ms", rtt = 0.3, jitter = 0.05, loss = 0 },
    }
do
    print(`-- first frame after a key, {l.name} round trip`)
    local server, a = session({}, { l })
    local walkToShip = function()
        local v = drawn(a)
        local to = v.ship.pos - v.pos
        local look, right = v.camRot.LookVector, v.camRot.RightVector
        if to.Magnitude < 5 then
            return idle()
        end
        local keys = idle()
        keys.moveZ = math.clamp(to:Dot(look) / to.Magnitude, -1, 1)
        keys.moveX = math.clamp(to:Dot(right) / to.Magnitude, -1, 1)
        return keys
    end
    play(server, 12, walkToShip)
    play(server, 1, still)
    check(l.name .. ": near the ship", bit32.btest(drawn(a).flags, 256))
    allAnswer(server, a, {
        walk = { { moveZ = 1 } },
        ["walk back"] = { { moveZ = -1 } },
        ["walk sideways"] = { { moveX = 1 } },
        jump = { { jump = true } },
        ["shift lock"] = { { shiftLock = true } },
        ["shift lock strafe"] = { { moveX = 1 }, { shiftLock = true } },
        ["zoom in"] = { { zoom = -1 } },
        ["zoom out"] = { { zoom = 1 } },
        ["look around"] = { { turn = 500 } },
        ["look up"] = { { tilt = 0.05 } },
        ["board ship"] = { { interact = true } },
    }, still, l.name)
    local pressed = false
    local seconds = 0
    play(server, 2, function()
        local k = idle()
        k.interact = not pressed
        pressed = true
        return k
    end, function()
        if not LUMINA.player(A).piloted then
            seconds += FRAME
        end
    end)
    check(l.name .. ": Lumina agrees that the player flies", LUMINA.player(A).piloted)
    print(string.format("Lumina itself knew %.0f ms after the key", seconds * 1000))
    local function fly()
        local k = idle()
        k.moveZ, k.ascend = 1, 1
        return k
    end
    -- Longer than the wire can count (4.2 s).
    local stats = a.Client.prediction.p.stats
    local corrections = stats.corrections
    play(server, 10, function()
        local k = idle()
        k.roll, k.rollSensitivity, k.ascend = 1, 3, 1
        return k
    end)
    corrections = stats.corrections - corrections
    check("holding a roll for long is no difference", corrections <= 2, corrections)
    play(server, 3, fly)
    allAnswer(server, a, {
        thrust = { { moveZ = 1 } },
        reverse = { { moveZ = -1 } },
        strafe = { { moveX = 1 } },
        boost = { { boost = true }, { moveZ = 1 } },
        climb = { { ascend = 1 } },
        dive = { { ascend = -1 } },
        ["roll left"] = { { roll = -1, rollSensitivity = 3 } },
        ["roll right"] = { { roll = 1, rollSensitivity = 3 } },
        gear = { { gear = 4 }, { moveZ = 1 } },
        ["gear while boosting"] = { { gear = 4 }, { moveZ = 1, boost = true } },
        steer = { { turn = 800 } },
        ["look up in the ship"] = { { tilt = 0.05 } },
        ["zoom in the ship"] = { { zoom = 1 } },
        ["leave the ship"] = { { interact = true } },
    }, fly, l.name)
    quiet(l.name .. " first frame", server)
end

-- ── Corrections, traffic and smoothness over real links ─────────────────────

print("-- two players for 60 s, one with the ship, one on foot")
for _, l in
    {
        { name = " 50 ms, 10 ms jitter, 1% loss", rtt = 0.05, jitter = 0.01, loss = 0.01 },
        { name = "150 ms, 30 ms jitter, 2% loss", rtt = 0.15, jitter = 0.03, loss = 0.02 },
        { name = "300 ms, 80 ms jitter, 5% loss", rtt = 0.3, jitter = 0.08, loss = 0.05 },
    }
do
    local server, a, b = session({}, { l, l })
    local before = {}
    for i, c in { a, b } do
        before[i] = table.clone(c.Client.prediction.p.stats)
        before[i].stalls = c.Client.prediction.stats.stalls
        c.bytes = {}
    end
    local start, posts = clock, server.posts
    local bots = { [a] = bot(11), [b] = bot(23, true) }
    local last, worst, lag, lags, sizes = {}, { 0, 0 }, 0, 0, {}
    local seen = 0
    play(server, 60, function(c)
        return bots[c]()
    end, function()
        for i, c in { a, b } do
            local v = drawn(c)
            if last[i] then
                local far = distance(v, last[i]) - math.max(v.vel.Magnitude, last[i].speed) * FRAME
                worst[i] = math.max(worst[i], far)
            end
            last[i] = { x = v.x, y = v.y, z = v.z, speed = v.vel.Magnitude }
        end
        local s = b.Client.prediction.p.stats
        if s.corrections > seen then
            seen = s.corrections
            table.insert(sizes, s.lastError)
        end
        local d, ago = peerOff(a, b)
        if drawn(b).vel.Magnitude > 4 and d < 0.5 then
            lag += ago
            lags += 1
        end
    end)
    table.sort(sizes)
    print(l.name)
    for i, c in { a, b } do
        local s, was = c.Client.prediction.p.stats, before[i]
        local confirms, corrections = s.confirms - was.confirms, s.corrections - was.corrections
        local function kb(name, way)
            return (if c.bytes[name] then c.bytes[name][way] else 0) / 60000
        end
        print(
            string.format(
                "  player %d: %d of %d answers corrected (%.1f%%), %d jumps, largest unexplained step %.2f m; KB/s: inputs %.2f, snapshots %.2f, others %.2f, terrain and definitions %.2f",
                i,
                corrections,
                confirms,
                corrections / confirms * 100,
                s.snaps - was.snaps,
                worst[i],
                kb("Input", "up"),
                kb("Snapshot", "down"),
                kb("Peers", "down"),
                kb("Mesh", "down")
            )
        )
        check(
            l.name .. ": corrections stay the exception",
            corrections / confirms < 0.1,
            corrections
        )
        check(l.name .. ": no stall", c.Client.prediction.stats.stalls == was.stalls)
    end
    local s = LUMINA.stats()
    print(
        string.format(
            "  Lumina: %d inputs applied, %d ticks ran without one, %d repeats reached it; half of the corrections below %.2f m; other player drawn %.0f ms behind; %.1f posts/s",
            s.applied,
            s.missed,
            s.old,
            sizes[(#sizes + 1) // 2] or 0,
            lag / math.max(lags, 1) * 1000,
            (server.posts - posts) / (clock - start)
        )
    )
    check(l.name .. ": the relay drops repeats", s.old == 0, s.old)
    play(server, 3, still)
    check(
        l.name .. ": both screens end on Lumina's state",
        settled(server, a) and settled(server, b)
    )
    check(
        l.name .. ": others too",
        peerOff(a, b) < 0.15 and peerOff(b, a) < 0.15,
        `{peerOff(a, b)} {peerOff(b, a)}`
    )
    quiet(l.name, server)
end

-- ── Values only: no names, no JSON while people just play ───────────────────

do
    local link = { rtt = 0.1, jitter = 0.02, loss = 0 }
    local server, a, b = session({}, { link, link })
    local Wire, Frame = a.lens("LensStream/Wire"), a.lens("LensStream/Frame")
    local bots = { [a] = bot(11), [b] = bot(23, true) }
    local function control(c)
        return bots[c]()
    end
    play(server, 30, control) -- the ground around them has arrived

    -- Every name version 1 sent or the layout's fixtures use. Shorter ones turn up by chance.
    local names = {}
    for _, k in
        { "settings", "world", "planet_radius", "block_size", "renderer", "max_bytes", "light" }
    do
        names[k] = true
    end
    local function collect(v)
        if type(v) == "table" then
            for k, x in v do
                if type(k) == "string" and #k >= 5 then
                    names[k] = true
                end
                collect(x)
            end
        end
    end
    for _, c in FIXTURES["wire-v2.json"]().cases do
        collect(c.decoded)
    end

    local found, json, messages, bytes, kinds = nil, 0, 0, 0, {}
    local function look(where, m, o, stop)
        local s = buffer.readstring(m, o, stop - o)
        messages += 1
        bytes += #s
        for k in names do
            if string.find(s, k, 1, true) then
                found = `{k} in {where}`
            end
        end
    end
    -- 0x46 against the JSON version 1 sent for the same request.
    local asks = { n = 0, held = 0, binary = 0, json = 0, least = math.huge, most = 0 }
    local function ask(m, o, stop)
        local u8, f32 = buffer.readu8, buffer.readf32
        local body = { world = "6f1d2c1e-0000-4000-8000-000000000001", settings = { seed = 7 } }
        body.epi, body.max_bytes, body.light = "siper-studios-exp-1", buffer.readu16(m, o + 9), true
        body.pos = { f32(m, o + 11), f32(m, o + 15), f32(m, o + 19) }
        local x, y, z = Wire.oct(u8(m, o + 23), u8(m, o + 24), 255)
        body.look = { x, y, z }
        local n, have = buffer.readu16(m, o + 25), {}
        local centre = {}
        for i = 1, 3 do
            centre[i] = if n > 0 then buffer.readi32(m, o + 23 + i * 4) else 0
        end
        local p = (o + 39) * 8
        for i = 1, n do
            local c = {}
            for k = 1, 3 do
                local v
                v, p = Wire.eg(m, p, 1)
                c[k] = centre[k] + Wire.unzigzag(v)
            end
            c[4] = buffer.readbits(m, p, 3) - 1
            p += 3
            have[i] = c
        end
        body.have = have
        check("a terrain request ends where it says", n == 0 or (p + 7) // 8 == stop)
        local text = #encodeJson(body)
        asks.n += 1
        asks.held += n
        asks.binary += stop - o
        asks.json += text
        asks.least, asks.most = math.min(asks.least, n), math.max(asks.most, n)
    end
    local function frame(where, m)
        local f = Frame.decode(m)
        check(where .. " is a frame", f ~= nil)
        Frame.each(f, function(id, body, o, stop)
            kinds[id] = (kinds[id] or 0) + 1
            if id == 0x08 then
                local first = buffer.readu8(body, o + 5)
                json += if first == 0x46 or first == 0x47 then 0 else 1
                if first == 0x46 then
                    ask(body, o + 5, stop)
                end
            elseif id == 0x09 then
                json += if select(3, Frame.subResponse(body, o)) then 1 else 0
            end
            look(string.format("%s, message 0x%02x", where, id), body, o, stop)
        end)
    end
    local real = LUMINA.frame
    LUMINA.frame = function(body, now)
        frame("a post to Lumina", Wire.base64Decode(body))
        local answer = real(body, now)
        frame("Lumina's answer", Wire.base64Decode(answer))
        return answer
    end
    server.tap = function(name, m)
        look(name, m, 0, buffer.len(m))
    end
    play(server, 30, control)
    LUMINA.frame, server.tap = real, nil
    print(
        string.format(
            "-- 30 s of play: %d messages, %.0f KB, %d with JSON, name found: %s",
            messages,
            bytes / 1000,
            json,
            tostring(found)
        )
    )
    check("no field name in any message", found == nil, found)
    check("no JSON while people just play", json == 0, json)
    check("inputs, state and terrain were among them", kinds[0x70] and kinds[0x03] and kinds[0x09])
    print(
        string.format(
            "-- terrain request, %.0f chunks held (%d to %d): %.0f bytes, as version 1 JSON %.0f; as base64 in the post %.0f",
            asks.held / asks.n,
            asks.least,
            asks.most,
            asks.binary / asks.n,
            asks.json / asks.n,
            asks.binary / asks.n * 4 / 3
        )
    )
    check("terrain requests are short", asks.n > 20 and asks.binary * 5 < asks.json, asks.binary)
    quiet("values only", server)
end

-- ── A wrong guess is taken back, for the player and for the others ──────────

do
    print("-- Lumina moves a walking player 3 m aside, 150 ms round trip")
    local link = { rtt = 0.15, jitter = 0.02, loss = 0 }
    local server, a, b = session({}, { link, link })
    local walk = idle()
    walk.moveZ = 1
    local function keys(c)
        return if c == a then walk else idle()
    end
    play(server, 2, keys)
    local right = drawn(a).camRot.RightVector * 3
    local corrections = a.Client.prediction.p.stats.corrections
    LUMINA.shove(A, right.X, right.Y, right.Z)
    local at = clock
    local pushed = LUMINA.player(A)
    local side = right.Unit
    local function aside(x, y, z)
        return (x - pushed.x) * side.X + (y - pushed.y) * side.Y + (z - pushed.z) * side.Z
    end
    local own, others = nil, nil
    play(server, 2, keys, function()
        local v = drawn(a)
        if not own and math.abs(aside(v.x, v.y, v.z)) < 0.3 then
            own = clock - at
        end
        local p = peer(b, a).cf.Position
        if not others and math.abs(aside(p.X, p.Y, p.Z)) < 0.3 then
            others = clock - at
        end
    end)
    check("the player's screen follows Lumina", own ~= nil)
    check("the other screen follows Lumina", others ~= nil)
    print(
        string.format(
            "back on Lumina's track after %.0f ms on the player's screen, %.0f ms on the other's, %d corrections",
            (own or 0) * 1000,
            (others or 0) * 1000,
            a.Client.prediction.p.stats.corrections - corrections
        )
    )
    play(server, 2, still)
    check("both agree in the end", off(a) < 0.05 and peerOff(b, a) < 0.15, peerOff(b, a))
    quiet("wrong guess", server)
end

-- ── Whom a thin ledge catches in the air gets free ──────────────────────────

do
    print("-- Lumina puts a falling player on a thin ledge, 50 ms round trip")
    local link = { rtt = 0.05, jitter = 0.01, loss = 0.01 }
    local server, a, b = session({}, { link, link })
    play(server, FRAME, function(c)
        local k = idle()
        k.jump = c == b
        return k
    end)
    play(server, 1.6, still) -- on the way down again
    -- The ledge is between the middle of the body and the head. Lumina used to hold players there
    -- for ever, with a growing speed.
    local ledge = { x = 14.765126311645686, y = 100169.06108881562, z = -26.13402735627889 }
    local p = LUMINA.player(B)
    LUMINA.shove(B, ledge.x - p.x, ledge.y - p.y, ledge.z - p.z)
    local at, landed = clock, nil
    play(server, 4, still, function()
        if not landed and LUMINA.player(B).grounded then
            landed = clock - at
        end
    end)
    local worst = 0
    play(server, 2, still, function()
        worst = math.max(worst, (peerOff(a, b)))
    end)
    local lower = ledge.y - LUMINA.player(B).y
    print(
        string.format(
            "landed after %.2f s, %.1f m below the ledge; the other screen shows them at most %.2f m off",
            landed or 0,
            lower,
            worst
        )
    )
    check("the ledge lets them go and they land below it", landed ~= nil and landed < 3 and lower > 2, lower)
    check("they stand still", drawn(b).vel.Magnitude < 0.01 and off(b) < 0.05, off(b))
    check("the other screen shows them where they are", worst < 0.15, worst)
    quiet("ledge", server)
end

-- ── A lost connection: locked, and nothing done meanwhile ever happens ──────

local function offline(name, cut, mend, opts)
    local server, a, b = session(opts or {}, { table.clone(HOME), table.clone(HOME) })
    local walk = idle()
    walk.moveZ = 1
    play(server, 1, function(c)
        return if c == a then walk else idle()
    end)
    play(server, 1, still)
    local epoch = LUMINA.player(A).epoch
    cut(server, a)
    local from, lockedAt, toldAt = clock, nil, nil
    local shown = nil
    local moved = 0
    play(server, 5, function(c)
        if c ~= a then
            return idle()
        end
        -- Everything a player might try meanwhile.
        local k = idle()
        k.moveX, k.jump, k.interact, k.boost = 1, clock % 0.5 < 0.1, clock % 1 < 0.1, true
        k.yaw = 0.02
        return k
    end, function()
        if a.Client.lost() then
            toldAt = toldAt or clock
        end
        if a.Client.stalled() then
            lockedAt = lockedAt or clock
            local v = drawn(a)
            if shown then
                moved = math.max(moved, distance(v, shown))
            end
            shown = { x = v.x, y = v.y, z = v.z }
            a.world:requestTerraform(v.pos, -v.pos.Unit, false, 3)
        end
    end)
    check(name .. ": the controls lock", lockedAt ~= nil and lockedAt - from < 1.3, lockedAt)
    check(name .. ": the picture stands still", moved == 0, moved)
    check(name .. ": the player is told at once", toldAt == lockedAt, toldAt)
    local cutState = LUMINA.player(A)
    mend(server, a)
    mend = clock
    local back = nil
    local far = 0
    play(server, 4, still, function()
        if not a.Client.stalled() then
            back = back or clock
            far = math.max(far, off(a))
        end
        -- Nothing that was pressed may move the player now.
        local p = LUMINA.player(A)
        far = math.max(far, distance(p, cutState))
    end)
    check(name .. ": the session goes on", back ~= nil)
    check(name .. ": nothing pressed meanwhile happens", far < 0.3, far)
    check(name .. ": never on the ship", not LUMINA.player(A).piloted)
    check(name .. ": a new epoch", LUMINA.player(A).epoch ~= epoch)
    check(name .. ": screens agree again", off(a) < 0.05 and peerOff(b, a) < 0.15, peerOff(b, a))
    play(server, 2, function(c)
        return if c == a then walk else idle()
    end)
    check(name .. ": walking works again", distance(LUMINA.player(A), cutState) > 5)
    print(
        string.format(
            "%s: locked after %.0f ms, back %.0f ms after the link, Lumina refused %d inputs from the gap, largest move %.2f m",
            name,
            (lockedAt - from) * 1000,
            ((back or 0) - mend) * 1000,
            LUMINA.stats().in_range,
            far
        )
    )
    return server
end

print("-- 5 s without a connection while the player presses everything")
offline("player's link lost", function(_, a)
    a.link.down = true
end, function(_, a)
    a.link.down = false
end)
offline("Lumina unreachable", function(server)
    server.httpBroken = true
end, function(server)
    server.httpBroken = false
end)

-- ── A long frame of the client is no lost connection ────────────────────────

-- The client stands still for `seconds` while the server and Lumina go on. With `hold` what
-- arrives meanwhile is read after its next frame.
local function hitch(server, client, seconds, hold)
    local held, inboxes = {}, {}
    if hold then
        for _, r in server.storage.children[1].children do
            local inbox = r.view(client).OnClientEvent
            local fire = inbox.fire
            inboxes[inbox] = fire
            inbox.fire = function(...)
                table.insert(held, { fire = fire, args = table.pack(...) })
            end
        end
    end
    advance(clock + seconds)
    client.world:sendInput(idle(), FRAME)
    for inbox, fire in inboxes do
        inbox.fire = fire
    end
    for _, m in held do
        m.fire(table.unpack(m.args, 1, m.args.n))
    end
end

do
    print("-- long client frames")
    for _, socket in { false, true } do
        for _, hold in { false, true } do
            local server, a = session({ socket = socket }, { table.clone(HOME) })
            local name = `hitches{if socket then " on the socket" else ""}{if hold
                then ", answers read late"
                else ""}`
            local c = a.Client.prediction
            local owed, burst, told, stuck, early = 0, 0, nil, nil, 0
            for _, seconds in { 0.6, 0.9, 0.95, 1, 1.15, 10, 60 } do
                local stalls = c.stats.stalls
                hitch(server, a, seconds, hold)
                owed = math.max(owed, c.carry)
                told = told or (if a.Client.lost() then seconds else nil)
                local last = c.p.tick
                play(server, 1.5, still, function()
                    told = told or (if a.Client.lost() then seconds else nil)
                    owed = math.max(owed, c.carry)
                    if not c.locked then
                        burst = math.max(burst, c.p.tick - last)
                    end
                    last = c.p.tick
                end)
                if a.Client.stalled() or off(a) >= 0.05 then
                    stuck = stuck or seconds
                end
                if seconds <= 0.9 and not socket then
                    early += c.stats.stalls - stalls
                end
            end
            check(name .. ": no ticks owed to later frames", owed < 1.01, owed)
            check(name .. ": no burst afterwards", burst <= 3, burst)
            check(name .. ": nobody is told the connection is lost", not told, told)
            check(name .. ": the player plays on", not stuck, stuck)
            check(name .. ": short ones never lock", early == 0, early)
            local walk = idle()
            walk.moveZ = 1
            local from = LUMINA.player(A)
            play(server, 1, function()
                return walk
            end)
            check("walking works after the hitches", distance(from, LUMINA.player(A)) > 5)
            quiet("hitches", server)
        end
    end

    -- The link dies in the same moment: the controls lock and the player hears of it.
    local server, a = session({}, { table.clone(HOME) })
    local c = a.Client.prediction
    a.link.down = true
    hitch(server, a, 1, false)
    local from, lockedAt, toldAt = clock, nil, nil
    play(server, 3, still, function()
        lockedAt = lockedAt or (if a.Client.stalled() then clock else nil)
        toldAt = toldAt or (if a.Client.lost() then clock else nil)
    end)
    check("a hitch in an outage locks", lockedAt and lockedAt - from < 0.7, lockedAt)
    check("and is told", toldAt and toldAt - from < 1.5, toldAt)
    a.link.down = false
    play(server, 2, still)
    check("and ends with the outage", not a.Client.stalled() and not a.Client.lost())

    -- Hitches one after the other cannot put the lock off for ever.
    a.link.down = true
    from, lockedAt = clock, nil
    while clock - from < 4 and not lockedAt do
        hitch(server, a, 0.55, false)
        lockedAt = if c.locked then clock else nil
    end
    check("repeated hitches in an outage lock", lockedAt and lockedAt - from < 1.8, lockedAt)
    a.link.down = false
    play(server, 2, still)
    check("and end with it too", not a.Client.stalled())
    quiet("hitches in an outage", server)
end

-- ── Terraform under and near the feet ───────────────────────────────────────

do
    print("-- terraform, 150 ms round trip")
    local link = { rtt = 0.15, jitter = 0.02, loss = 0 }
    local server, a, b = session({}, { link, link })
    local v = drawn(a)
    local look = (v.camRot.LookVector * 5 - v.pos.Unit * 3).Unit
    local eye = v.pos + v.pos.Unit * 2
    local function ground(client)
        local p = eye + look * 9
        return client.Client.prediction.field.density(p.X, p.Y, p.Z)
    end
    local before = ground(a)
    a.world:requestTerraform(eye, look, false, 6)
    check("the own ground changes at once", ground(a) ~= before and ground(b) == before, before)
    local walk = idle()
    walk.moveZ = 1
    local start, deepest = v.pos.Magnitude, 0
    play(server, 3, function(c)
        return if c == a then walk else idle()
    end, function()
        deepest = math.max(deepest, start - drawn(a).pos.Magnitude)
    end)
    local s = a.Client.prediction.p.stats
    print(
        string.format(
            "walked into the hole, %.2f m deep; %d corrections in all",
            deepest,
            s.corrections
        )
    )
    play(server, 3, still)
    check("they fell into it", deepest > 1, deepest)
    check("Lumina agrees", settled(server, a) and off(a) < 0.05, off(a))
    check("the other player sees it", peerOff(b, a) < 0.15, peerOff(b, a))
    local own, other = a.Client.prediction.field, b.Client.prediction.field
    local same = true
    for i = -6, 6 do
        local p = v.pos + v.pos.Unit * (i * 0.5) + v.camRot.RightVector * (i * 0.3)
        same = same and own.density(p.X, p.Y, p.Z) == other.density(p.X, p.Y, p.Z)
    end
    check("both predictors stand on the same ground", same)
    quiet("terraform", server)
end

-- ── Lumina restarts, HTTP fails, Studio's stream socket, wrong layout ───────

do
    local server, a = session({}, { table.clone(HOME) })
    LUMINA.restart()
    play(server, 5, still)
    local walk = idle()
    walk.moveZ = 1
    local from = LUMINA.player(A)
    play(server, 2, function()
        return walk
    end)
    play(server, 1, still)
    check(
        "goes on after a Lumina restart",
        distance(from, LUMINA.player(A)) > 5 and off(a) < 0.05,
        off(a)
    )
end

do
    -- Several runs: how many posts fail, and whether two do in a row, is chance.
    local failed, missed, confirms, corrections = 0, 0, 0, 0
    for seed = 1, 6 do
        local server, a = session(
            { http = { rtt = 0.04, jitter = 0.02, loss = 0.05 } },
            { table.clone(HOME) }
        )
        local posts, before = server.failedPosts, LUMINA.stats().missed
        play(server, 40, bot(seed, true))
        local s = a.Client.prediction.p.stats
        failed += server.failedPosts - posts
        missed += LUMINA.stats().missed - before
        confirms += s.confirms
        corrections += s.corrections
        check(`failed posts, run {seed}: both agree again`, settled(server, a))
    end
    print(
        string.format(
            "-- 5%% failed posts: %d failed, %d ticks ran without an input, %.1f%% of answers corrected",
            failed,
            missed,
            corrections / confirms * 100
        )
    )
    -- Slowing down after a single failure cost 6.5 ticks each.
    check("a failed post is made good at once", missed < failed * 3, missed / failed)
end

do
    local link = { rtt = 0.1, jitter = 0.02, loss = 0.01 }
    local server, a, b = session({ socket = true }, { link, link })
    local bots = { [a] = bot(11), [b] = bot(23, true) }
    local s = a.Client.prediction.p.stats
    local confirms, corrections = s.confirms, s.corrections
    play(server, 20, function(c)
        return bots[c]()
    end)
    s = a.Client.prediction.p.stats
    print(
        string.format(
            "-- stream socket: %d of %d answers corrected",
            s.corrections - corrections,
            s.confirms - confirms
        )
    )
    play(server, 3, still)
    check(
        "the stream socket path works",
        settled(server, a) and peerOff(a, b) < 0.15,
        peerOff(a, b)
    )
    quiet("socket", server)
end

do
    -- A socket that goes silent without closing: the POSTs take over before anyone is locked.
    local server, a = session({ socket = true }, { table.clone(HOME) })
    local stalls = a.Client.prediction.stats.stalls
    server.socketStuck = true
    local from = clock
    local droppedAt = nil
    play(server, 3, still, function()
        if #server.warnings > 0 then
            droppedAt = droppedAt or clock - from
        end
    end)
    check("a silent socket is given up early", droppedAt and droppedAt < 0.7, droppedAt)
    check("and nobody is locked meanwhile", a.Client.prediction.stats.stalls == stalls)
    local walk = idle()
    walk.moveZ = 1
    local start = LUMINA.player(A)
    play(server, 1, function()
        return walk
    end)
    check("the POSTs carry on", distance(start, LUMINA.player(A)) > 5)
    print(string.format("-- silent socket given up after %.0f ms", (droppedAt or 0) * 1000))
end

do
    LUMINA.restart()
    local server = newServer({ schema = "0000000000000000" })
    server.start()
    local a = server.join(A, table.clone(HOME))
    play(server, 5, still)
    check("another wire layout is refused", server.posts == 0 and drawn(a) == nil, server.posts)
    check(
        "and said once",
        #server.warnings == 1 and string.find(server.warnings[1], "refused", 1, true) ~= nil,
        #server.warnings
    )
    print("-- " .. server.warnings[1])
end

-- ── Players come and go, and memory stays where it is ───────────────────────

do
    local minutes = 40
    local link = { rtt = 0.1, jitter = 0.03, loss = 0.02 }
    local server, a, b = session({}, { link, link })
    local bots = { [a] = bot(31, true), [b] = bot(41, true) }
    local function control(c)
        return (bots[c] or idle)()
    end
    local marks = {}
    for m = 1, minutes do
        play(server, 60, control)
        if m % 2 == 0 then
            table.insert(marks, LUMINA.memory() / 1048576)
        end
    end
    local text = {}
    for _, m in marks do
        table.insert(text, string.format("%.2f", m))
    end
    print(`-- memory of the relay and two clients every 2 min, MB: {table.concat(text, " ")}`)
    -- It moves with the terrain that is loaded, so parts of the run are compared, not two moments.
    local function mean(from, to)
        local sum = 0
        for i = from, to do
            sum += marks[i]
        end
        return sum / (to - from + 1)
    end
    local middle, last = mean(7, 13), mean(14, 20)
    print(
        string.format("-- mean of minutes 14-26: %.2f MB, of minutes 28-40: %.2f MB", middle, last)
    )
    check("memory stays flat", last < middle * 1.03, last - middle)
    server.leave(b)
    play(server, 5, control)
    check("a player who left is not drawn", peer(a, b) == nil)
    check("Lumina forgets them", LUMINA.player(B) == nil)
    quiet("long run", server)
end
