-- What shows before Lumina has answered: the terraform guess (LensPredict.Dent) against the ground the
-- same stroke makes, other players between two messages (LensStream.Peers), and the band pool, which
-- has to hand a picture over the moment it is complete (LensHud.LensBands).

local Dent, Field = lens("LensPredict/Dent"), lens("LensPredict/Field")

-- ── Terraform ───────────────────────────────────────────────────────────────

do
    local field = Field.new({ planet_radius = 420, seed = 7, cave_enabled = false })
    -- The top of the planet as a chunk mesh would have it: a vertex every 2 m, on the surface.
    local function surface(x, z)
        local low, high = 300, 540
        for _ = 1, 50 do
            local mid = (low + high) / 2
            if field.density(x, mid, z) >= Field.SURFACE then
                low = mid
            else
                high = mid
            end
        end
        return low
    end
    local mesh = { verts = {}, tris = { 0, 1, 2 }, mats = { 1 }, vertCount = 81, triCount = 1, clusters = {} }
    local low, high = math.huge, -math.huge
    for ix = -4, 4 do
        for iz = -4, 4 do
            local y = surface(ix * 2, iz * 2)
            low, high = math.min(low, y), math.max(high, y)
            for _, c in { ix * 2, y, iz * 2 } do
                table.insert(mesh.verts, c)
            end
        end
    end
    mesh.centerX, mesh.centerY, mesh.centerZ = 0, (low + high) / 2, 0
    mesh.boundRadius = 12 + high - low
    local before = table.clone(mesh.verts)
    local top = surface(0, 0)

    for id, add in { false, true } do
        local stroke = Dent.stroke(field, 0, top, 0, add, 2)
        local out = Dent.apply(mesh, stroke)
        check("the guess is a new mesh", out ~= mesh and out.guess and out.tris == mesh.tris)
        check("the renderer sorts it anew", out.clusters == nil and mesh.clusters ~= nil)
        field.guessBrush(id, 0, top, 0, add, 2)
        local moved, worst = 0, 0
        for i = 1, #before, 3 do
            check("Lumina's mesh stays as it was", mesh.verts[i + 1] == before[i + 1])
            local x, y, z = out.verts[i], out.verts[i + 1], out.verts[i + 2]
            if y ~= before[i + 1] then
                moved += 1
                -- How far along the normal the new ground's surface is.
                local best = math.huge
                for step = -40, 40 do
                    local d = step * 0.1
                    local function solid(e)
                        return field.density(
                            x + stroke.nx * e,
                            y + stroke.ny * e,
                            z + stroke.nz * e
                        ) >= Field.SURFACE
                    end
                    if solid(d) ~= solid(d + 0.1) then
                        best = math.min(best, math.abs(d))
                    end
                end
                worst = math.max(worst, best)
            end
        end
        field.settle(id)
        check("only the brush's place changes", moved >= 3 and moved <= 12, moved)
        check("the guess lies on the ground it makes", worst <= 1.1, worst)
        local again = Dent.apply(out, stroke)
        local shift = 0
        for i = 1, #before do
            shift = math.max(shift, math.abs(again.verts[i] - out.verts[i]))
        end
        check("a stroke already in the mesh changes nothing", shift < 1e-6, shift)
        print(string.format("terraform guess: %d vertices moved, at most %.2f m off", moved, worst))
    end

    local stroke = Dent.stroke(field, 0, top, 0, false, 2)
    local far = table.clone(mesh)
    far.centerX = 200
    check("other chunks are left alone", Dent.apply(far, stroke) == far)
    check("empty ones too", Dent.apply({ triCount = 0 }, stroke).triCount == 0)
    -- A click looks at every chunk a player holds (up to about 370); few are near.
    local from = os.clock()
    for _ = 1, 100 do
        for _ = 1, 362 do
            Dent.apply(far, stroke)
        end
        for _ = 1, 8 do
            Dent.apply(mesh, stroke)
        end
    end
    print(string.format("one click on 370 chunks: %.0f us", (os.clock() - from) * 1e4))
end

-- ── The band pool ───────────────────────────────────────────────────────────

do
    local handler
    local running = {} -- actor messages of this render step
    local function object(class)
        local o = { ClassName = class, attributes = {} }
        function o.SetAttribute(_, k, v)
            o.attributes[k] = v
        end
        function o.SendMessage(_, _, id)
            table.insert(running, { index = o.attributes.Index, id = id })
        end
        function o.Destroy() end
        o.Event = {
            Connect = function(_, fn)
                handler = fn
            end,
        }
        return o
    end
    local template = {
        IsA = function()
            return true
        end,
        Clone = function()
            return {}
        end,
    }
    local folder = {
        FindFirstChild = function()
            return template
        end,
    }
    folder.Parent = {
        WaitForChild = function(self, name)
            return if name == "Libs" then self else name
        end,
    }
    local quiet = { emit = function() end, warn = function() end }
    local modules = {
        ChannelLog = {
            scope = function()
                return quiet
            end,
        },
        LensRenderer = {
            PlanetBands = {
                split = function(height, count)
                    local out = {}
                    for i = 1, count do
                        out[i] = { y0 = (i - 1) * height // count, y1 = i * height // count }
                    end
                    return out
                end,
                pack = function()
                    return buffer.create(1)
                end,
            },
        },
    }
    local LensBands = MODULES["ReplicatedStorage/Shared/LensHud/LensBands"](
        { Parent = folder },
        function(name)
            return modules[name]
        end,
        nil,
        nil,
        nil,
        os,
        print,
        { new = object }
    )
    local session = {
        bandFrameFor = function()
            return {}, {}
        end,
    }
    local pool = LensBands.start(session, 4, 4, 2, {})
    handler("ready", 1)
    handler("ready", 2)
    check("the pool starts", pool.isReady())

    -- The actors run after the render step's scripts, before the picture is drawn.
    local function finishBands()
        local list = running
        running = {}
        for _, m in list do
            local rows = buffer.create(32)
            buffer.fill(rows, 0, m.id)
            handler("band", m.index, m.id, rows, 1, 1, 1, 1, 1, 0, 1)
        end
    end
    local shown = {}
    local function write(frame, info)
        table.insert(shown, info.frameId)
        check("the picture is whole", buffer.readu8(frame, 0) == buffer.readu8(frame, 63))
        check("and the one it says", buffer.readu8(frame, 0) == info.frameId)
    end
    -- Without `present`: a step late, as a pool that is still warming up is used.
    for step = 1, 3 do
        local frame, info = pool.tick()
        if frame then
            write(frame, info)
        end
        finishBands()
        check("handed over by the next tick", (shown[#shown] or 0) == step - 1, shown[#shown])
    end
    pool.present = write
    local frame = pool.tick()
    check("nothing is lost when the pool goes live", frame ~= nil)
    finishBands()
    for step = 5, 8 do
        check("nothing left for the tick", pool.tick() == nil)
        finishBands()
        check("shown in the step it was made for", shown[#shown] == step, shown[#shown])
    end
    -- Bands slower than the frame: shown when done, and only then replaced.
    pool.tick()
    pool.tick()
    check("one picture at a time", #running == 2, #running)
    finishBands()
    check("a late picture shows when it is done", shown[#shown] == 9, shown[#shown])
end

-- ── The speed other players are shown moving on at ──────────────────────────

do
    local Predictor = lens("LensPredict/Predictor")
    -- A round planet with the ground `above(h, z)` says on top of it (`h`: height over its surface,
    -- density as in Lumina: rock from Field.SURFACE on). The player starts `up` over it.
    local function player(above, up)
        local planet = Field.new({ planet_radius = 420, seed = 7, cave_enabled = false })
        local terrain = setmetatable({
            density = function(x, y, z)
                local h = math.sqrt(x * x + y * y + z * z) - 420
                return if h < 0 then 1 else above(h, z)
            end,
        }, { __index = planet })
        local p = Predictor.new(terrain)
        local s = p.state
        s.px, s.py, s.pz = 0, 420 + up, 0
        s.shipX, s.cubeX, s.ballX = 200, 200, 200
        return p
    end
    local function run(p, ticks, keys)
        local out, input = Predictor.newPose(), lens("LensPredict/Ring").blankInput()
        for k, v in keys or {} do
            input[k] = v
        end
        local x, y, z
        for _ = 1, ticks do
            x, y, z = p.state.px, p.state.py, p.state.pz
            Predictor.step(p, p.tick + 1, input)
            Predictor.pose(p, out)
        end
        local s = p.state
        local moved = math.sqrt((s.px - x) ^ 2 + (s.py - y) ^ 2 + (s.pz - z) ^ 2) * 30
        return out.vel.Magnitude, math.sqrt(s.vx ^ 2 + s.vy ^ 2 + s.vz ^ 2), moved
    end
    local function open()
        return -1
    end
    local told, own, moved = run(player(open, 30), 10)
    check("a fall is told as it is", own > 5 and math.abs(told - own) < 1e-3, told - own)
    told, own = run(player(open, 1.15), 30, { moveZ = 127 })
    check("a run too", own > 17 and math.abs(told - own) < 0.05, `{told} {own}`)
    -- The first tick of a run already: nothing shows later than before.
    local start = player(open, 1.15)
    run(start, 5)
    told, own = run(start, 1, { moveZ = 127 })
    check("and its first tick", own > 5 and math.abs(told - own) < 0.05, `{told} {own}`)
    -- A thin ledge between the middle of the body and the head. Without an edge to slip off the
    -- player stands there; with one they slip off and land below.
    local function ledge(h)
        return if h > 30.6 and h < 31.02 then 1 elseif h < 31 then -4 else -1
    end
    local perched = player(ledge, 30)
    told, own, moved = run(perched, 60)
    check(
        "a player held by a ledge without an edge stands there",
        perched.state.grounded and moved == 0 and own == 0 and math.abs(perched.state.py - 450) < 0.1,
        `{moved} {own} {perched.state.py - 420}`
    )
    check("and is not told to fall", told == 0, told)
    local freed = player(function(h, z)
        return if z > -0.5 then ledge(h) else -1
    end, 30)
    run(freed, 90)
    check(
        "a player held by a ledge with an edge lands below it",
        freed.state.grounded and freed.state.py < 422,
        freed.state.py - 420
    )
    -- Whatever else keeps a falling player in place, others are not told they fall.
    local kept = player(open, 30)
    run(kept, 10)
    local s = kept.state
    s.vx, s.vy, s.vz = 0, -200, 0
    local out = Predictor.newPose()
    Predictor.pose(kept, out)
    check("a speed the player does not move at is not told", out.vel.Magnitude < 10, out.vel.Magnitude)
    local wall = player(function(_, z)
        return if z > 5 then 1 else -1
    end, 1.15)
    told, own = run(wall, 60, { moveZ = 127 })
    check(
        "a player at a wall gets no further",
        wall.state.pz > 4 and wall.state.pz < 5 and own > 10,
        `{wall.state.pz} {own}`
    )
    check("and is not told to run into it", told < 0.01, told)
end

-- ── Other players ───────────────────────────────────────────────────────────

do
    local Peers, Sim = lens("LensStream/Peers"), lens("LensStream/Sim")
    local FRAME = 1 / 60
    local scratch = buffer.create(256)
    local function pose(x, vx, tick)
        local entry = {
            slot = 2,
            tick = tick,
            withShip = false,
            view = {
                x = x,
                y = 0,
                z = 0,
                vel = Vector3.new(vx, 0, 0),
                rot = CFrame.identity,
                squash = 0,
                flags = Sim.GROUNDED,
                ship = { thrust = 0, rot = CFrame.identity },
            },
        }
        local out
        Peers.encode(scratch, { entry }, 1, 900, function(b)
            out = b
        end)
        return out
    end
    -- Walks at 9 m/s and stops at tick 90; every message arrives 0.1 s after its tick.
    local peers, last, highest, back, lag = Peers.new(), nil, 0, 0, 0
    local at = 1
    for i = 1, 60 * 6 do
        local now = i * FRAME
        while at <= 180 and at / 30 + 0.1 <= now do
            Peers.receive(peers, pose(math.min(at, 90) * 0.3, if at < 90 then 9 else 0, at), 1, now)
            at += 1
        end
        Peers.each(peers, now, function(_, p)
            local x = p.pos.X
            highest = math.max(highest, x)
            if last then
                back = math.max(back, last - x)
            end
            if i == 150 then
                lag = now - x / 9
            end
            last = x
        end)
    end
    check("close behind the newest message", lag > 0 and lag < 0.16, lag)
    check("a stop overshoots by centimetres", highest - 27 < 0.4, highest - 27)
    check("and is taken back smoothly", back < 0.12, back)
    check("the end is exact", math.abs((last or 0) - 27) < 0.01, last)
    -- A respawn is a jump, not a slide.
    local now = 60 * 6 * FRAME
    Peers.receive(peers, pose(500, 0, 181), 1, now)
    local slid = false
    for i = 1, 60 do
        Peers.each(peers, now + i * FRAME, function(_, p)
            slid = slid or (p.pos.X > 28 and p.pos.X < 499)
            last = p.pos.X
        end)
    end
    check("a jump is not blended", not slid and math.abs((last or 0) - 500) < 0.01, last)
    print(
        string.format(
            "another player: %.0f ms behind with messages 100 ms old, stops %.2f m late",
            lag * 1000,
            highest - 27
        )
    )
end

-- ── Worlds with and without the cube, ball and ship ─────────────────────────

do
    local Predictor, Sim = lens("LensPredict/Predictor"), lens("LensStream/Sim")
    local Ring = lens("LensPredict/Ring")
    local a = Sim.snapshot()
    for _, c in FIXTURES["wire-v2.json"]().cases do
        if c.name == "snapshot_walking" then
            Sim.readSnapshot(unhex(c.hex), 0, a)
        end
    end
    check("the recorded world has a ship", bit32.btest(a.flags, Sim.HAS_SHIP))
    local p = Predictor.new(Field.new({ planet_radius = 420, seed = 7, cave_enabled = false }))
    local s = p.state
    a.x, a.y, a.z, a.vx, a.vy, a.vz = s.px, s.py, s.pz, 0, 0, 0
    a.fx, a.fy, a.fz, a.ux, a.uy, a.uz = s.basisX, s.basisY, s.basisZ, s.upX, s.upY, s.upZ
    a.shipSent = false
    local out, input = Predictor.newPose(), Ring.blankInput()
    local function board()
        input.interact = true
        Predictor.step(p, p.tick + 1, input)
        return Predictor.pose(p, out).flags
    end

    a.flags = bit32.band(a.flags, bit32.bnot(Sim.HAS_SHIP + Sim.NEAR_SHIP))
    Predictor.reset(p, a, a.tick)
    Predictor.pose(p, out)
    check(
        "no ship is guessed without Lumina's", not bit32.btest(out.flags, Sim.HAS_SHIP), out.flags
    )
    check("nor offered for boarding", not bit32.btest(out.flags, Sim.NEAR_SHIP), out.flags)
    check("nor boarded", not bit32.btest(board(), Sim.ON_SHIP), out.flags)

    a.flags += Sim.HAS_SHIP
    a.tick, a.ackInput = a.tick + 1, p.tick
    Predictor.confirm(p, a)
    Predictor.pose(p, out)
    check("a ship Lumina has is guessed", bit32.btest(out.flags, Sim.HAS_SHIP), out.flags)
    check("and offered for boarding", bit32.btest(out.flags, Sim.NEAR_SHIP), out.flags)
    check("and boarded", bit32.btest(board(), Sim.ON_SHIP), out.flags)
end
