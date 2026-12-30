-- LensPredict against Lumina's recorded runs (examples/predict_fixtures.rs): the same inputs give
-- the same state, step after step, and the same ground. Tolerances are far below what the wire
-- can even express (1/1024 m), so a confirmed guess never differs for a reason of its own.
local Motion, Field = lens("LensPredict/Motion"), lens("LensPredict/Field")
local Sim = lens("LensStream/Sim")

local TOLERANCE = 1e-6 -- metres, m/s, radians
local fixture = FIXTURES["predict.json"]()

-- Lumina `AnalyticTerrain`: a closed-form planet without noise.
local function analytic()
    local R = 420
    local function height(x, y, z)
        local r = math.max(math.sqrt(x * x + y * y + z * z), 1e-3)
        local nx, ny, nz = x / r, y / r, z / r
        return 6 * math.sin(3 * nx + 0.4) * math.cos(2 * nz)
            + 3 * math.sin(5 * ny + 1)
            + 2 * math.cos(4 * nx * nz)
    end
    local function crust(x, y, z)
        return (R + height(x, y, z) - math.sqrt(x * x + y * y + z * z)) * 0.25 + 0.5
    end
    return {
        radius = R,
        gravity = 20,
        gen = 0,
        surfaceHeight = height,
        crustDensity = crust,
        density = function(x, y, z)
            local d = crust(x, y, z)
            local h = math.sqrt(x * x + y * y + z * z) - R - height(x, y, z)
            if math.abs(x) < 6 and z > 20 and z < 30 and h > 3.6 and h < 5.2 then
                return math.max(d, 1)
            end
            return d
        end,
    }
end

-- Recorded field -> LensPredict state fields.
local NAMES = {
    time = "time",
    pos = { "px", "py", "pz" },
    vel = { "vx", "vy", "vz" },
    grounded = "grounded",
    air_t = "airT",
    miss_deck = "missDeck",
    tick = "tick",
    squash = "squash",
    face = { "faceX", "faceY", "faceZ" },
    ["frame.up"] = { "upX", "upY", "upZ" },
    ["frame.up_locked"] = "upLocked",
    ["frame.detach"] = "detach",
    gravity = "gravity",
    escape_velocity = "escapeVelocity",
    speed = "speed",
    escape_state = "escape",
    basis_fwd = { "basisX", "basisY", "basisZ" },
    cam_pitch = "camPitch",
    cam_dist = "camDist",
    speed_fx = "speedFx",
    ["cube.angle"] = "cubeAngle",
    ["ball.pos"] = { "ballX", "ballY", "ballZ" },
    ["ball.vel"] = { "ballVx", "ballVy", "ballVz" },
    ["ship.pos"] = { "shipX", "shipY", "shipZ" },
    ["ship.vel"] = { "shipVx", "shipVy", "shipVz" },
    ["ship.fwd"] = { "shipFx", "shipFy", "shipFz" },
    ["ship.frame.up"] = { "shipUpX", "shipUpY", "shipUpZ" },
    ["ship.bank"] = "bank",
    ["ship.roll"] = "roll",
    ["ship.roll_rate"] = "rollRate",
    ["ship.roll_hold"] = "rollHold",
    ["ship.pitch"] = "pitch",
    ["ship.climb"] = "climb",
    ["ship.thrust"] = "thrust",
    ["ship.gear"] = "gear",
    ["ship.piloted"] = "piloted",
    ["ship.resting"] = "resting",
    ["ship.boosting"] = "boosting",
}

local worst = 0
local function compare(name, step, s, fields, want)
    for k, field in fields do
        local to = NAMES[field]
        if to then
            local list = if type(to) == "table" then to else { to }
            local values = if type(to) == "table" then want[k] else { want[k] }
            for i, key in list do
                local v, w = s[key], values[i]
                if type(v) == "boolean" then
                    check(`{name} step {step} {field}`, v == w, `{v} want {w}`)
                else
                    local off = math.abs(v - w)
                    worst = math.max(worst, off)
                    check(`{name} step {step} {field}`, off <= TOLERANCE, `{v} want {w}`)
                end
            end
        end
    end
end

local steps, seconds = 0, 0
for _, run in fixture.runs do
    local name = `{run.name}.{run.planet and run.planet.planet_radius or "analytic"}`
    local t = if run.terrain == "analytic" then analytic() else Field.new(run.planet)
    local s = Motion.spawn(t)
    compare(name, 0, s, run.state_fields, run.start)
    local motion, raw = {}, Sim.input()
    local t0 = os.clock()
    for n, step in run.steps do
        local i = step[1]
        local buttons = i[9]
        raw.moveX, raw.moveZ, raw.ascend, raw.roll = i[4], i[5], i[6], i[7]
        raw.rollSens, raw.gear, raw.zoom = i[10], bit32.extract(buttons, 4, 2) + 1, i[8]
        raw.jump, raw.interact = bit32.btest(buttons, 1), bit32.btest(buttons, 2)
        raw.boost, raw.shiftLock = bit32.btest(buttons, 4), bit32.btest(buttons, 8)
        raw.yaw, raw.pitch = i[2], i[3]
        Motion.step(s, t, Motion.input(raw, motion), Motion.TICK)
        steps += 1
        if step[2] then
            seconds += os.clock() - t0
            compare(name, n, s, run.state_fields, step[2])
            t0 = os.clock()
        end
    end
    seconds += os.clock() - t0
end
print(`{#fixture.runs} runs, {steps} steps, largest difference {worst}`)
print(string.format("%.1f us per step", seconds / steps * 1e6))

local largest = 0
for _, set in fixture.samples do
    local t = Field.new(set.planet)
    local cells = {}
    for _, e in set.edits do
        for _, v in if type(e[1]) == "table" then { e[1][1], e[1][2], e[1][3], e[2] } else e do
            table.insert(cells, v)
        end
    end
    t.confirmCells(cells, true)
    for _, p in set.samples do
        for i, f in { "density", "crustDensity", "surfaceHeight" } do
            local v = t[f](p[1], p[2], p[3])
            largest = math.max(largest, math.abs(v - p[3 + i]))
            check(`{set.name} {f}`, math.abs(v - p[3 + i]) <= 1e-9, `{v} want {p[3 + i]}`)
        end
    end
end
print(`terrain samples, largest difference {largest}`)

-- Falls at any speed onto natural, built and dug ground, then two seconds of walking with a jump:
-- the same tick of landing and the same end as Lumina, and never inside the ground.
local falls, apart, inside = 0, 0, 0
for _, set in fixture.drops do
    local t = Field.new(set.planet)
    t.props = false
    local cells = {}
    for _, e in set.edits do
        for _, v in e do
            table.insert(cells, v)
        end
    end
    t.confirmCells(cells, true)
    local name = `drops.{set.planet.planet_radius}`
    for n, drop in set.drops do
        local pos, vel, steer, ticks, endPos, endVel, stands = table.unpack(drop)
        local s = Motion.spawn(t)
        s.px, s.py, s.pz = pos[1], pos[2], pos[3]
        s.vx, s.vy, s.vz = vel[1], vel[2], vel[3]
        local r = math.sqrt(s.px * s.px + s.py * s.py + s.pz * s.pz)
        s.upX, s.upY, s.upZ = s.px / r, s.py / r, s.pz / r
        s.radX, s.radY, s.radZ = s.upX, s.upY, s.upZ
        s.upLocked, s.grounded, s.standR = true, false, 0
        local i = Motion.input(Sim.input(), {})
        local fell = 0
        local function step(moveZ, jump)
            i.moveZ, i.jump = moveZ, jump
            Motion.step(s, t, i, Motion.TICK)
            if t.density(s.px, s.py, s.pz) >= Field.SURFACE then
                inside += 1
            end
        end
        while not s.grounded and fell < 600 do
            step(steer, false)
            fell += 1
        end
        check(`{name} {n} lands`, fell == ticks, `after {fell} ticks, want {ticks}`)
        if set.planet.planet_radius == 100000 and set.planet.seed == 7 and steer == 0 then
            -- The lips of seed 7 that used to hold players in the air.
            check(`{name} {n} gets off the lip`, s.grounded, `after {fell} ticks`)
        end
        for k = 0, 59 do
            step(1, k == 30)
        end
        local off = 0
        for k, v in { s.px, s.py, s.pz, s.vx, s.vy, s.vz } do
            off = math.max(off, math.abs(v - (if k > 3 then endVel[k - 3] else endPos[k])))
        end
        apart = math.max(apart, off)
        falls += 1
        check(`{name} {n} ends`, off <= TOLERANCE and s.grounded == stands, `{off} away`)
    end
end
check("nobody is ever inside the ground", inside == 0, `{inside} ticks`)
print(`{falls} falls, largest difference {apart}, ticks inside the ground {inside}`)
