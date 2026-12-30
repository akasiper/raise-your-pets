-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Motion.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Motion: one simulation step of a player and their ship, a port of Lumina's
-- `PlanetSim::step` (Rust src/sim/planet_world.rs) used to guess the next state while Lumina's
-- answer travels. It never decides an outcome: every state it makes is replaced by Lumina's when
-- they differ (Predictor). Keep it in step with the Rust file; tests/lens replays Lumina's
-- recorded runs through it. State is a flat table of f64 numbers and booleans (`FIELDS`,
-- `FLAGS`), so rings can store it in one buffer.

local Field = require(script.Parent.Field)
local Ground = require(script.Parent.Ground)

local abs, acos, atan2, cos, exp, floor =
    math.abs, math.acos, math.atan2, math.cos, math.exp, math.floor
local max, min, pi, sign, sin, sqrt, clamp =
    math.max, math.min, math.pi, math.sign, math.sin, math.sqrt, math.clamp
local SURFACE = Field.SURFACE

local Motion = {}

local TAU = 2 * pi
local GRAVITY_CUTOFF, GRAVITY_FADE = 8, 6
local HOVER, HALF_H, BODY_RAD = 1.15, 1.05, 0.65
-- Where rock stops a player besides the centre and the head: 0.15 above the feet. And the most
-- ground a walking player climbs in one tick.
local KNEE, STEP_UP = 0.15 - 1.05, 1.2
local PITCH_MIN, PITCH_MAX = -1.2, 1.35
local ZOOM_MIN, ZOOM_MAX = 3, 55
local SHIP_BOARD, SHIP_SPEED, SHIP_CLIMB, SHIP_BOOST = 8.5, 46, 26, 3.2
local SHIP_GEARS = { 1, 1.4, 1.8, 2.2 }
local SHIP_BELLY, SHIP_TURN, SHIP_REST, SHIP_HALF_WIDTH = 0.8, 1.8, 0.95, 3.4
local ROLL_RATE = { 3.0, 3.4, 4.0, 4.8, 6.5 }
local ROLL_SPIN = { 1.1, 1.5, 2.0, 3.0, 5.0 }
local ROLL_RAMP = { 2.4, 1.7, 1.1, 0.6, 0.35 }
local ROLL_RESIST = { 2.2, 1.6, 1.0, 0.5, 0.3 }
local ROLL_RESIST_SPAN, ROLL_EASE_FLOOR = 0.6, 0.3
local LEVEL_GAIN, LEVEL_RATE, LEVEL_EASE = 1.25, 2.6, 3.2
local ROLL_TURN, CLIMB_EASE, FACE_TURN, CAM_LEVEL = 1.1, 3.5, 12, 0.3
local CLIMB_MAX = 83 * (pi / 180)
local LINES_FROM, LINES_EASE = 58, 3
local LINES_GEAR = { 0.85, 0.95, 1.08, 1.2 }
local LINES_TOP = SHIP_SPEED * SHIP_BOOST * SHIP_GEARS[4]
local RAMP_LO, GATE_LO, GATE_HI = 0.85, 0.15, 0.45
local ALIGN_DAMP, ALIGN_MAX, ALIGN_RATE = 1.5, 35 * (pi / 180), 0.08
-- This close (rad) to turning exactly around, the avatar turns left (Lumina `TURN_TIE`).
local TURN_TIE = 0.01
local JUMP_GRACE, JUMP_POWER, WALK_SPEED = 0.15, 22, 18
local CUBE_HALF, BALL_RADIUS, SHIP_BUMPER = 1.5, 1.1, 2.4
local SKY_TOP, SKY_FADE = 600 / 420, 0.9
local NEVER = -1e30

Motion.TICK = 1 / 30
Motion.SHIP_BOARD = SHIP_BOARD
Motion.BOUND, Motion.ESCAPING, Motion.ESCAPED = 0, 1, 2
Motion.EYE_UP = 1.4

-- Every number a state holds. `standR` 0 = not standing, `walkCam` 0 = never boarded.
Motion.FIELDS = {
    "time",
    "tick",
    "px",
    "py",
    "pz",
    "vx",
    "vy",
    "vz",
    "standR",
    "airT",
    "missDeck",
    "squash",
    "faceX",
    "faceY",
    "faceZ",
    "upX",
    "upY",
    "upZ",
    "radX",
    "radY",
    "radZ",
    "detach",
    "groundedAt",
    "gravity",
    "escapeVelocity",
    "speed",
    "escape",
    "basisX",
    "basisY",
    "basisZ",
    "camPitch",
    "camDist",
    "walkCam",
    "yaw",
    "speedFx",
    "shipX",
    "shipY",
    "shipZ",
    "shipVx",
    "shipVy",
    "shipVz",
    "shipFx",
    "shipFy",
    "shipFz",
    "shipUpX",
    "shipUpY",
    "shipUpZ",
    "shipRadX",
    "shipRadY",
    "shipRadZ",
    "shipDetach",
    "bank",
    "roll",
    "rollRate",
    "rollHold",
    "pitch",
    "climb",
    "thrust",
    "gear",
    "restGen",
    "cubeX",
    "cubeY",
    "cubeZ",
    "cubeAngle",
    "ballX",
    "ballY",
    "ballZ",
    "ballVx",
    "ballVy",
    "ballVz",
}
Motion.FLAGS =
    { "grounded", "upLocked", "shipUpLocked", "piloted", "resting", "boosting", "shiftLock" }

export type State = { [string]: any }
export type Input = {
    moveX: number,
    moveZ: number,
    ascend: number,
    roll: number,
    rollSens: number,
    gear: number,
    zoom: number,
    jump: boolean,
    interact: boolean,
    boost: boolean,
    shiftLock: boolean,
    -- Absolute look: `yawAbs` in 1/65536 turns, `lookPitch` in rad. Without `yawAbs`, `yaw` is a
    -- turn in rad for this step and `pitch` a pitch change.
    yawAbs: number?,
    yaw: number?,
    pitch: number?,
    lookPitch: number?,
}

-- An input in wire units (LensPredict.Ring) as `step` takes it.
function Motion.input(i: any, out: any): Input
    out.moveX, out.moveZ, out.ascend, out.roll =
        i.moveX / 127, i.moveZ / 127, i.ascend / 127, i.roll / 127
    out.rollSens, out.gear, out.zoom = i.rollSens, i.gear, i.zoom / 8
    out.jump, out.interact, out.boost, out.shiftLock = i.jump, i.interact, i.boost, i.shiftLock
    out.yawAbs, out.lookPitch = i.yaw, i.pitch / 8192
    return out
end

local function length(x: number, y: number, z: number): number
    return sqrt(x * x + y * y + z * z)
end

local function unit(x: number, y: number, z: number): (number, number, number)
    local m = sqrt(x * x + y * y + z * z)
    return x / m, y / m, z / m
end

local function cross(
    ax: number,
    ay: number,
    az: number,
    bx: number,
    by: number,
    bz: number
): (number, number, number)
    return ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
end

local function tangent(
    x: number,
    y: number,
    z: number,
    ux: number,
    uy: number,
    uz: number
): (number, number, number)
    local d = x * ux + y * uy + z * uz
    return x - ux * d, y - uy * d, z - uz * d
end

-- `f` laid flat on the plane across `u`, as a unit vector (Lumina `transport_forward`).
local function transport(
    fx: number,
    fy: number,
    fz: number,
    ux: number,
    uy: number,
    uz: number
): (number, number, number)
    local x, y, z = tangent(fx, fy, fz, ux, uy, uz)
    if length(x, y, z) < 1e-4 then
        x, y, z = tangent(0, 0, 1, ux, uy, uz)
        if length(x, y, z) < 1e-4 then
            x, y, z = tangent(1, 0, 0, ux, uy, uz)
        end
    end
    return unit(x, y, z)
end
Motion.transport = transport

local function rotate(
    x: number,
    y: number,
    z: number,
    ax: number,
    ay: number,
    az: number,
    angle: number
): (number, number, number)
    local c, s = cos(angle), sin(angle)
    local d = ax * x + ay * y + az * z
    local cx, cy, cz = cross(ax, ay, az, x, y, z)
    local k = 1 - c
    return x * c + cx * s + ax * d * k, y * c + cy * s + ay * d * k, z * c + cz * s + az * d * k
end

local function smooth01(t: number): number
    t = clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

local function gravityAt(r: number, radius: number, g0: number): number
    local x = r / radius
    if x >= GRAVITY_CUTOFF then
        return 0
    end
    local g = g0 / max(x * x, 1e-6)
    if x > GRAVITY_FADE then
        local t = (GRAVITY_CUTOFF - x) / (GRAVITY_CUTOFF - GRAVITY_FADE)
        g *= t * t * (3 - 2 * t)
    end
    return g
end

local function escapeSpeed(r: number, radius: number, g0: number): number
    return sqrt(2 * g0 * radius * radius / max(r, 1))
end

local function escapeGate(t: any, x: number, y: number, z: number): number
    local radius = t.radius
    local ground = radius + t.surfaceHeight(x, y, z)
    return smooth01(((length(x, y, z) - ground) / radius - GATE_LO) / (GATE_HI - GATE_LO))
end

local function detachAt(t: any, x: number, y: number, z: number, speed: number): number
    local radius = t.radius
    local r = length(x, y, z)
    local far = smooth01((r / radius - GRAVITY_FADE) / (GRAVITY_CUTOFF - GRAVITY_FADE))
    if far >= 1 then
        return 1
    end
    local fast = smooth01((speed / escapeSpeed(r, radius, t.gravity) - RAMP_LO) / (1 - RAMP_LO))
    if fast <= 0 then
        return far
    end
    return max(fast * escapeGate(t, x, y, z), far)
end

-- Lumina `advance_up`: up vector, whether it is locked to the radial `r`, from the last ones.
local function advanceUp(
    ux: number,
    uy: number,
    uz: number,
    locked: boolean,
    lx: number,
    ly: number,
    lz: number,
    rx: number,
    ry: number,
    rz: number,
    detach: number,
    h: number
): (number, number, number, boolean)
    if locked and detach <= 0 then
        return rx, ry, rz, true
    end
    local follow = 1 - detach
    if follow <= 0 then
        return ux, uy, uz, false
    end
    local curve = acos(clamp(lx * rx + ly * ry + lz * rz, -1, 1)) * follow
    local ax, ay, az = cross(lx, ly, lz, rx, ry, rz)
    if curve > 1e-9 and length(ax, ay, az) > 1e-12 then
        ax, ay, az = unit(ax, ay, az)
        ux, uy, uz = unit(rotate(ux, uy, uz, ax, ay, az, curve))
    end
    local err = acos(clamp(ux * rx + uy * ry + uz * rz, -1, 1))
    local ease = min(err * (1 - exp(-ALIGN_DAMP * h)), ALIGN_MAX * h)
    local fix = (ease + ALIGN_RATE * h) * follow
    if fix >= err then
        return rx, ry, rz, true
    end
    ax, ay, az = cross(ux, uy, uz, rx, ry, rz)
    if length(ax, ay, az) < 1e-9 then
        ax, ay, az = cross(ux, uy, uz, 1, 0, 0)
        if length(ax, ay, az) < 1e-6 then
            ax, ay, az = cross(ux, uy, uz, 0, 0, 1)
        end
    end
    ax, ay, az = unit(ax, ay, az)
    ux, uy, uz = unit(rotate(ux, uy, uz, ax, ay, az, fix))
    return ux, uy, uz, false
end

-- Weighted roll (Lumina `step_roll`).
local function stepRoll(s: State, input: number, sensitivity: number, h: number)
    local level = if sensitivity == 0 then 1 else min(sensitivity, 5)
    local r, rate = s.roll, s.rollRate
    if input ~= 0 then
        local hold = s.rollHold
        if hold * input < 0 then
            hold = 0
        end
        hold += sign(input) * h
        s.rollHold = hold
        local t = clamp(abs(hold) / ROLL_RAMP[level], 0, 1)
        local ease = ROLL_EASE_FLOOR + (1 - ROLL_EASE_FLOOR) * t * t * (3 - 2 * t)
        local span = r / ROLL_RESIST_SPAN
        local resist = ROLL_RESIST[level] * r * exp(-span * span)
        rate += ((input * ROLL_RATE[level] - rate) * ROLL_SPIN[level] * ease - resist) * h
    else
        s.rollHold = 0
        local err = -r
        if abs(r) > pi / 2 and abs(rate) > 0.5 then
            local dir = sign(rate)
            err = dir * ((-r * dir) % TAU)
        end
        local want = clamp(err * LEVEL_GAIN, -LEVEL_RATE, LEVEL_RATE)
        rate += (want - rate) * clamp(h * LEVEL_EASE, 0, 1)
    end
    s.rollRate = rate
    s.roll = (r + rate * h + pi) % TAU - pi
end

local function stepShip(
    s: State,
    t: any,
    i: Input,
    h: number,
    ix: number,
    iy: number,
    iz: number,
    strafe: number,
    aimX: number
)
    local density = t.density
    local ux, uy, uz = s.upX, s.upY, s.upZ
    local x, y, z, vx, vy, vz = s.px, s.py, s.pz, s.vx, s.vy, s.vz
    local ascend = clamp(i.ascend, -1, 1)
    local gear = clamp(floor(i.gear), 1, 4)
    local gearMult = SHIP_GEARS[gear]
    local boost = if i.boost then SHIP_BOOST * gearMult else 1
    s.gear = gear
    s.boosting = i.boost
    local k = clamp(h * (if i.boost then 1.6 else 2.2), 0, 1)
    local lift = ascend
    vx += ((ix * SHIP_SPEED + ux * lift * SHIP_CLIMB) * boost - vx) * k
    vy += ((iy * SHIP_SPEED + uy * lift * SHIP_CLIMB) * boost - vy) * k
    vz += ((iz * SHIP_SPEED + uz * lift * SHIP_CLIMB) * boost - vz) * k
    if Ground.blocked(t, -SHIP_BELLY, nil, x, y, z) then
        local rx, ry, rz = unit(x, y, z)
        rx, ry, rz = transport(s.basisX, s.basisY, s.basisZ, rx, ry, rz)
        x, y, z = Ground.escape(t, -SHIP_BELLY, nil, x, y, z, rx, ry, rz, SHIP_REST)
    end
    x, y, z, vx, vy, vz = Ground.travel(t, -SHIP_BELLY, nil, x, y, z, vx, vy, vz, h, nil)
    local sx, sy, sz = ux, uy, uz
    if s.upLocked then
        sx, sy, sz = unit(x, y, z)
    end
    k = clamp(h * 5, 0, 1)
    local bx, by, bz = transport(s.basisX, s.basisY, s.basisZ, sx, sy, sz)
    local fx, fy, fz = s.shipFx, s.shipFy, s.shipFz
    fx, fy, fz = transport(fx + (bx - fx) * k, fy + (by - fy) * k, fz + (bz - fz) * k, sx, sy, sz)
    s.shipFx, s.shipFy, s.shipFz = fx, fy, fz
    s.bank += (-(strafe + aimX * 0.8) * 0.5 - s.bank) * k
    stepRoll(s, clamp(i.roll, -1, 1), i.rollSens, h)
    s.pitch += (s.climb + ascend * 0.25 - i.moveZ * 0.06 - s.pitch) * k
    local thrust = max(0.3, abs(i.moveZ), abs(i.moveX) * 0.7, abs(ascend) * 0.8)
    if i.boost then
        thrust = 2.6 + (gearMult - 1)
    end
    s.thrust += (thrust - s.thrust) * clamp(h * 6, 0, 1)
    s.px, s.py, s.pz, s.vx, s.vy, s.vz = x, y, z, vx, vy, vz
    s.shipX, s.shipY, s.shipZ, s.shipVx, s.shipVy, s.shipVz = x, y, z, vx, vy, vz
    s.grounded = false
    s.standR = 0
    s.airT = 0
end

local function stepOnFoot(
    s: State,
    t: any,
    i: Input,
    h: number,
    ux: number,
    uy: number,
    uz: number,
    ix: number,
    iy: number,
    iz: number,
    gravity: number
)
    local density = t.density
    local x, y, z, vx, vy, vz = s.px, s.py, s.pz, s.vx, s.vy, s.vz
    local fux, fuy, fuz = s.upX, s.upY, s.upZ
    local bx, by, bz = s.basisX, s.basisY, s.basisZ
    local time = s.time
    local grounded, standR, airT = s.grounded, s.standR, s.airT
    local wasGrounded = grounded
    if wasGrounded then
        s.groundedAt = time
    end
    if i.jump and (wasGrounded or time - s.groundedAt < JUMP_GRACE) then
        grounded = false
        standR = 0
        airT = 0.55
        local vn = vx * ux + vy * uy + vz * uz
        if vn < 0 then
            vx -= ux * vn
            vy -= uy * vn
            vz -= uz * vn
        end
        vx += ux * JUMP_POWER
        vy += uy * JUMP_POWER
        vz += uz * JUMP_POWER
        s.squash = -0.28
    end
    if airT > 0 then
        airT -= h
    end

    local along = vx * fux + vy * fuy + vz * fuz
    local rvx, rvy, rvz = fux * along, fuy * along, fuz * along
    local tx, ty, tz = vx - rvx, vy - rvy, vz - rvz
    local intent = length(ix, iy, iz)
    if intent > 0.05 then
        local gx, gy, gz = tangent(ix, iy, iz, fux, fuy, fuz)
        if length(gx, gy, gz) > 1e-4 then
            gx, gy, gz = unit(gx, gy, gz)
            local steer = if grounded then 18 else 14
            local pace = if grounded then 1 else 0.95
            local k = clamp(h * steer, 0, 1)
            tx += (gx * WALK_SPEED * pace - tx) * k
            ty += (gy * WALK_SPEED * pace - ty) * k
            tz += (gz * WALK_SPEED * pace - tz) * k
        end
    else
        local brake = if grounded then 28 else 8
        local k = max(1 - h * brake, 0)
        tx *= k
        ty *= k
        tz *= k
        if length(tx, ty, tz) < 0.5 then
            tx, ty, tz = 0, 0, 0
        end
    end
    vx, vy, vz = tx + rvx, ty + rvy, tz + rvz

    local inJump = airT > 0
    local onFloor = wasGrounded and not inJump
    if not onFloor then
        vx -= ux * gravity * h
        vy -= uy * gravity * h
        vz -= uz * gravity * h
    else
        local vn = vx * ux + vy * uy + vz * uz
        vx -= ux * vn
        vy -= uy * vn
        vz -= uz * vn
    end
    local rising = vx * ux + vy * uy + vz * uz > 0.35 or inJump
    local landed: number? = nil
    local fromX, fromY, fromZ = x, y, z
    if not onFloor then
        local head: number? = HALF_H
        if
            density(x + ux * KNEE, y + uy * KNEE, z + uz * KNEE) >= SURFACE
            or density(x, y, z) >= SURFACE
        then
            local sx, sy, sz = transport(bx, by, bz, ux, uy, uz)
            x, y, z = Ground.escape(t, KNEE, head, x, y, z, sx, sy, sz, HOVER)
        elseif density(x + ux * HALF_H, y + uy * HALF_H, z + uz * HALF_H) >= SURFACE then
            -- Under a low ceiling: no way up, every other way is free.
            head = nil
            local vn = max(vx * ux + vy * uy + vz * uz, 0)
            vx -= ux * vn
            vy -= uy * vn
            vz -= uz * vn
        end
        x, y, z, vx, vy, vz, landed = Ground.travel(t, KNEE, head, x, y, z, vx, vy, vz, h, HOVER)
    else
        x += vx * h
        y += vy * h
        z += vz * h
        if standR > 0 then
            local ox, oy, oz = ux * standR, uy * standR, uz * standR
            x, y, z = unit(x, y, z)
            x *= standR
            y *= standR
            z *= standR
            if intent <= 0.08 then
                -- Standing still: only ground built around the player matters.
                if s.tick % 4 == 0 and density(x, y, z) >= SURFACE then
                    standR = 0
                end
            elseif Ground.blocked(t, KNEE, HALF_H, x, y, z) then
                local head: number? = HALF_H
                if density(ox + ux * HALF_H, oy + uy * HALF_H, oz + uz * HALF_H) >= SURFACE then
                    head = nil
                end
                if Ground.blocked(t, KNEE, head, ox, oy, oz) then
                    standR = 0
                    if
                        density(x, y, z) >= SURFACE
                        and density(ox + ux * KNEE, oy + uy * KNEE, oz + uz * KNEE) >= SURFACE
                    then
                        -- Stood where there was no room for the legs: out from here, in the next tick.
                        x, y, z = ox, oy, oz
                    end
                elseif Ground.blocked(t, KNEE, head, x, y, z) then
                    x, y, z = Ground.stepUp(t, KNEE, head, ox, oy, oz, x, y, z, STEP_UP)
                    standR = length(x, y, z)
                end
            end
        end
    end
    ux, uy, uz = unit(x, y, z)

    -- Right under a ceiling: a little lower, and no further up.
    if not onFloor and not landed then
        local over = HALF_H + 0.14
        if
            density(x + ux * HALF_H, y + uy * HALF_H, z + uz * HALF_H) < SURFACE
            and density(x + ux * over, y + uy * over, z + uz * over) >= SURFACE
        then
            local r = length(x, y, z) - 0.1
            if not Ground.blocked(t, KNEE, HALF_H, ux * r, uy * r, uz * r) then
                x, y, z = ux * r, uy * r, uz * r
            end
            local vn = max(vx * ux + vy * uy + vz * uz, 0)
            vx -= ux * vn
            vy -= uy * vn
            vz -= uz * vn
        end
    end

    local feetX, feetY, feetZ = x - ux * HALF_H, y - uy * HALF_H, z - uz * HALF_H
    local moving = intent > 0.08
    local support = standR
    if inJump and not landed then
        grounded = false
    elseif onFloor and support > 0 then
        if moving and s.tick % 4 == 0 then
            local sample = Ground.deckSupport(
                t,
                feetX + ux * 0.2,
                feetY + uy * 0.2,
                feetZ + uz * 0.2,
                HOVER,
                1.6
            )
            if sample then
                s.missDeck = 0
                local delta = sample - support
                if abs(delta) >= 0.22 then
                    local to = support + clamp(delta, -10 * h * 4, 10 * h * 4)
                    if density(ux * to, uy * to, uz * to) < SURFACE then
                        support = to
                    end
                end
            else
                s.missDeck += 1
                if s.missDeck > 5 then
                    support = 0
                end
            end
        end
        if support > 0 then
            x, y, z = ux * support, uy * support, uz * support
            local vn = vx * ux + vy * uy + vz * uz
            vx -= ux * vn
            vy -= uy * vn
            vz -= uz * vn
            if not moving then
                vx, vy, vz = 0, 0, 0
            end
            standR = support
            grounded = true
        else
            grounded = false
            standR = 0
        end
    else
        if not landed and not rising and vx * ux + vy * uy + vz * uz <= 0.05 then
            landed = Ground.deckSupport(
                t,
                feetX + ux * 0.15,
                feetY + uy * 0.15,
                feetZ + uz * 0.15,
                HOVER,
                1.4
            )
            if
                landed
                and (
                    abs(length(x, y, z) - landed) >= 0.5
                    or density(ux * landed, uy * landed, uz * landed) >= SURFACE
                )
            then
                landed = nil
            end
        end
        if landed then
            if not wasGrounded then
                s.squash = 0.3
            end
            x, y, z = ux * landed, uy * landed, uz * landed
            local vn = vx * ux + vy * uy + vz * uz
            vx -= ux * vn
            vy -= uy * vn
            vz -= uz * vn
            -- Feet on the ground: nothing slides on faster than it can run.
            local speed = length(vx, vy, vz)
            if speed > WALK_SPEED then
                local k = WALK_SPEED / speed
                vx *= k
                vy *= k
                vz *= k
            end
            airT = min(airT, 0)
            standR = landed
            s.missDeck = 0
            grounded = true
        else
            grounded = false
            standR = 0
        end
    end

    if not grounded then
        local fx, fy, fz = transport(bx, by, bz, ux, uy, uz)
        local rx, ry, rz = unit(cross(fx, fy, fz, ux, uy, uz))
        for side = 1, 4 do
            local dx, dy, dz = fx, fy, fz
            if side <= 2 then
                dx, dy, dz = rx, ry, rz
            end
            if side % 2 == 0 then
                dx, dy, dz = -dx, -dy, -dz
            end
            if density(x + dx * BODY_RAD, y + dy * BODY_RAD, z + dz * BODY_RAD) >= SURFACE then
                local ox, oy, oz = x - dx * 0.35, y - dy * 0.35, z - dz * 0.35
                if not Ground.blocked(t, KNEE, HALF_H, ox, oy, oz) then
                    x, y, z = ox, oy, oz
                end
                local into = vx * dx + vy * dy + vz * dz
                if into > 0 then
                    vx -= dx * into
                    vy -= dy * into
                    vz -= dz * into
                end
            end
        end
    end

    -- Held in the air by a lip nobody can stand on: off it sideways, or stand right there.
    if
        not onFloor
        and not rising
        and not grounded
        and length(x - fromX, y - fromY, z - fromZ) < Ground.HELD_STEP
    then
        ux, uy, uz = unit(x, y, z)
        if
            vx * ux + vy * uy + vz * uz <= 0.05
            and Ground.held(t, KNEE, HALF_H, x, y, z, vx, vy, vz, gravity, h, HOVER)
        then
            local sx, sy, sz = transport(bx, by, bz, ux, uy, uz)
            local ox, oy, oz = Ground.slip(t, KNEE, HALF_H, x, y, z, sx, sy, sz)
            vx, vy, vz = 0, 0, 0
            if ox then
                x, y, z = ox, oy, oz
            else
                local r = Ground.perch(t, KNEE, x, y, z, HOVER)
                x, y, z = ux * r, uy * r, uz * r
                s.squash = 0.3
                airT = min(airT, 0)
                standR = r
                s.missDeck = 0
                grounded = true
            end
        end
    end

    -- The cube, ball and ship push the player out.
    if t.props ~= false then
        for prop = 1, 3 do
            local ox, oy, oz, size
            if prop == 1 then
                ox, oy, oz, size = s.cubeX, s.cubeY, s.cubeZ, CUBE_HALF * 1.25
            elseif prop == 2 then
                ox, oy, oz, size = s.ballX, s.ballY, s.ballZ, BALL_RADIUS
            else
                ox, oy, oz, size = s.shipX, s.shipY, s.shipZ, SHIP_BUMPER
            end
            local dx, dy, dz = x - ox, y - oy, z - oz
            local d = length(dx, dy, dz)
            local reach = size + BODY_RAD + 0.2
            if d < reach and d > 1e-4 then
                local nx, ny, nz = dx / d, dy / d, dz / d
                x, y, z = ox + nx * reach, oy + ny * reach, oz + nz * reach
                local into = vx * nx + vy * ny + vz * nz
                if into < 0 then
                    vx -= nx * into
                    vy -= ny * into
                    vz -= nz * into
                end
                local r = length(x, y, z)
                if nx * (x / r) + ny * (y / r) + nz * (z / r) > 0.6 then
                    grounded = true
                    standR = r
                end
            end
        end
    end

    -- Shift lock keeps the avatar on the camera yaw; otherwise it turns toward its walk.
    if s.upLocked then
        fux, fuy, fuz = unit(x, y, z)
    end
    local fx, fy, fz = transport(s.faceX, s.faceY, s.faceZ, fux, fuy, fuz)
    if i.shiftLock then
        fx, fy, fz = transport(bx, by, bz, fux, fuy, fuz)
    elseif moving then
        local wx, wy, wz = transport(ix, iy, iz, fux, fuy, fuz)
        local cx, cy, cz = cross(fx, fy, fz, wx, wy, wz)
        local turn = atan2(fux * cx + fuy * cy + fuz * cz, fx * wx + fy * wy + fz * wz)
        if turn < TURN_TIE - pi then
            turn = pi
        end
        local most = FACE_TURN * h
        fx, fy, fz = rotate(fx, fy, fz, fux, fuy, fuz, clamp(turn, -most, most))
        fx, fy, fz = transport(fx, fy, fz, fux, fuy, fuz)
    end
    s.faceX, s.faceY, s.faceZ = fx, fy, fz
    s.px, s.py, s.pz, s.vx, s.vy, s.vz = x, y, z, vx, vy, vz
    s.grounded, s.standR, s.airT = grounded, standR, airT
end

local function stepBall(s: State, t: any, h: number)
    local x, y, z, vx, vy, vz = s.ballX, s.ballY, s.ballZ, s.ballVx, s.ballVy, s.ballVz
    local r = length(x, y, z)
    local ux, uy, uz = x / r, y / r, z / r
    -- The ball only moves along its radial, so its ground is searched once per ground change.
    local held = t.ballGround
    if not held or held.gen ~= t.gen or held.x * ux + held.y * uy + held.z * uz < 1 - 1e-13 then
        held = {
            gen = t.gen,
            x = ux,
            y = uy,
            z = uz,
            r = Ground.radius(t, ux, uy, uz, BALL_RADIUS),
        }
        t.ballGround = held
    end
    local ground = held.r
    local g = gravityAt(max(r, 1), t.radius, t.gravity)
    vx -= ux * g * h
    vy -= uy * g * h
    vz -= uz * g * h
    x += vx * h
    y += vy * h
    z += vz * h
    if length(x, y, z) < ground then
        x, y, z = ux * ground, uy * ground, uz * ground
        local vn = vx * ux + vy * uy + vz * uz
        if vn < 0 then
            vx -= ux * (2 * vn)
            vy -= uy * (2 * vn)
            vz -= uz * (2 * vn)
        end
        if vx * ux + vy * uy + vz * uz < 6 then
            vx, vy, vz = ux * 14, uy * 14, uz * 14
        end
    end
    s.ballX, s.ballY, s.ballZ, s.ballVx, s.ballVy, s.ballVz = x, y, z, vx, vy, vz
end

local function stepParkedShip(s: State, t: any, h: number)
    local k = clamp(h * 4, 0, 1)
    s.bank -= s.bank * k
    s.roll -= s.roll * k
    s.rollRate = 0
    s.rollHold = 0
    s.pitch -= s.pitch * k
    s.thrust = 0
    local x, y, z, vx, vy, vz = s.shipX, s.shipY, s.shipZ, s.shipVx, s.shipVy, s.shipVz
    if not s.resting or s.restGen ~= t.gen then
        local r = length(x, y, z)
        local ux, uy, uz = x / r, y / r, z / r
        local ground = Ground.radius(t, ux, uy, uz, SHIP_REST)
        local g = gravityAt(max(r, 1), t.radius, t.gravity)
        vx -= ux * g * h
        vy -= uy * g * h
        vz -= uz * g * h
        x += vx * h
        y += vy * h
        z += vz * h
        if length(x, y, z) <= ground then
            x, y, z = ux * ground, uy * ground, uz * ground
            vx, vy, vz = 0, 0, 0
            s.resting = true
            s.restGen = t.gen
        end
        s.shipX, s.shipY, s.shipZ, s.shipVx, s.shipVy, s.shipVz = x, y, z, vx, vy, vz
    end
    local detach = detachAt(t, x, y, z, length(vx, vy, vz))
    local rx, ry, rz = unit(x, y, z)
    s.shipDetach = detach
    s.shipUpX, s.shipUpY, s.shipUpZ, s.shipUpLocked = advanceUp(
        s.shipUpX,
        s.shipUpY,
        s.shipUpZ,
        s.shipUpLocked,
        s.shipRadX,
        s.shipRadY,
        s.shipRadZ,
        rx,
        ry,
        rz,
        detach,
        h
    )
    s.shipRadX, s.shipRadY, s.shipRadZ = rx, ry, rz
end

-- Board or leave the ship (Lumina's `interact` edge).
local function interact(s: State)
    if s.piloted then
        s.piloted, s.resting, s.boosting = false, false, false
        local ux, uy, uz = s.upX, s.upY, s.upZ
        if s.upLocked then
            ux, uy, uz = unit(s.shipX, s.shipY, s.shipZ)
        end
        local fx, fy, fz = transport(s.basisX, s.basisY, s.basisZ, ux, uy, uz)
        local rx, ry, rz = unit(cross(fx, fy, fz, ux, uy, uz))
        local out = SHIP_HALF_WIDTH + 1.2
        s.px = s.shipX + rx * out + ux * 0.6
        s.py = s.shipY + ry * out + uy * 0.6
        s.pz = s.shipZ + rz * out + uz * 0.6
        s.vx, s.vy, s.vz = s.shipVx * 0.3, s.shipVy * 0.3, s.shipVz * 0.3
        s.faceX, s.faceY, s.faceZ = s.shipFx, s.shipFy, s.shipFz
        s.grounded = false
        s.standR = 0
        if s.walkCam > 0 then
            s.camDist = s.walkCam
        end
    elseif length(s.px - s.shipX, s.py - s.shipY, s.pz - s.shipZ) < SHIP_BOARD then
        s.piloted, s.resting = true, false
        s.shipVx, s.shipVy, s.shipVz = 0, 0, 0
        s.px, s.py, s.pz = s.shipX, s.shipY, s.shipZ
        s.vx, s.vy, s.vz = 0, 0, 0
        s.walkCam = s.camDist
        s.camDist = max(s.camDist, 20)
    end
end

-- One step of `h` seconds (Lumina ticks are `Motion.TICK`) with input `i` on terrain `t`.
function Motion.step(s: State, t: any, i: Input, h: number)
    h = clamp(h, 1 / 120, 1 / 30)
    s.time += h
    local radius, g0 = t.radius, t.gravity
    if length(s.px, s.py, s.pz) < 1e-3 then
        s.px, s.py, s.pz = 0, radius + HOVER, 0
    end
    if i.interact and t.props ~= false then
        interact(s)
    end
    local ux, uy, uz = unit(s.px, s.py, s.pz)

    -- Gravity, ground and collisions use the radial up; controls, camera and ship the frame up.
    local detach = detachAt(t, s.px, s.py, s.pz, length(s.vx, s.vy, s.vz))
    local fux, fuy, fuz, locked =
        advanceUp(s.upX, s.upY, s.upZ, s.upLocked, s.radX, s.radY, s.radZ, ux, uy, uz, detach, h)
    s.upX, s.upY, s.upZ, s.upLocked, s.detach = fux, fuy, fuz, locked, detach
    s.radX, s.radY, s.radZ = ux, uy, uz

    local bx, by, bz = transport(s.basisX, s.basisY, s.basisZ, fux, fuy, fuz)
    local yaw = i.yaw or 0
    local yawAbs = i.yawAbs
    if yawAbs then
        yaw = ((yawAbs - s.yaw + 32768) % 65536 - 32768) * TAU / 65536
        s.yaw = yawAbs
    end
    if yaw ~= 0 then
        bx, by, bz = rotate(bx, by, bz, fux, fuy, fuz, -yaw)
    end
    if i.lookPitch then
        s.camPitch = clamp(i.lookPitch, PITCH_MIN, PITCH_MAX)
    elseif i.pitch and i.pitch ~= 0 then
        s.camPitch = clamp(s.camPitch + i.pitch, PITCH_MIN, PITCH_MAX)
    end
    if i.zoom ~= 0 then
        s.camDist = clamp(s.camDist + i.zoom, ZOOM_MIN, ZOOM_MAX)
    end
    local piloted, shiftLock = s.piloted, i.shiftLock
    s.shiftLock = shiftLock
    local aimX = 0
    if piloted then
        local want = 0
        if shiftLock then
            want = (CAM_LEVEL - s.camPitch) * 1.1
        else
            aimX = i.moveX
            if aimX ~= 0 then
                bx, by, bz = rotate(bx, by, bz, fux, fuy, fuz, -aimX * SHIP_TURN * h)
            end
        end
        local bankTurn = sin(s.roll) * ROLL_TURN
        if bankTurn ~= 0 then
            bx, by, bz = rotate(bx, by, bz, fux, fuy, fuz, -bankTurn * h)
        end
        want = clamp(want, -CLIMB_MAX, CLIMB_MAX)
        s.climb += (want - s.climb) * clamp(h * CLIMB_EASE, 0, 1)
        if not shiftLock and not i.lookPitch then
            local level = clamp(CAM_LEVEL - s.climb * 0.7, PITCH_MIN, PITCH_MAX)
            s.camPitch += (level - s.camPitch) * clamp(h * 2.5, 0, 1)
        end
    else
        s.climb = 0
    end
    s.basisX, s.basisY, s.basisZ = bx, by, bz

    local rx, ry, rz = unit(cross(bx, by, bz, fux, fuy, fuz))
    local cc, cs = cos(s.climb), sin(s.climb)
    local strafe = if piloted and not shiftLock then 0 else i.moveX
    local moveZ = i.moveZ
    local ix = rx * strafe + (bx * cc + fux * cs) * moveZ
    local iy = ry * strafe + (by * cc + fuy * cs) * moveZ
    local iz = rz * strafe + (bz * cc + fuz * cs) * moveZ
    if length(ix, iy, iz) > 1e-4 then
        ix, iy, iz = unit(ix, iy, iz)
    end

    local gravity = gravityAt(max(length(s.px, s.py, s.pz), 1), radius, g0)
    if piloted then
        stepShip(s, t, i, h, ix, iy, iz, strafe, aimX)
    else
        stepOnFoot(s, t, i, h, ux, uy, uz, ix, iy, iz, gravity)
    end

    s.tick += 1
    s.squash *= max(1 - h * 7, 0)
    s.gravity = gravity
    local r = length(s.px, s.py, s.pz)
    local speed = length(s.vx, s.vy, s.vz)
    local vEsc = escapeSpeed(r, radius, g0)
    s.escapeVelocity, s.speed = vEsc, speed
    if r >= radius * GRAVITY_CUTOFF then
        s.escape = 2
    elseif speed >= vEsc then
        s.escape = if escapeGate(t, s.px, s.py, s.pz) >= 1 then 2 else 1
    else
        s.escape = 0
    end

    if t.props ~= false then
        s.cubeAngle += h * 1.4
        stepBall(s, t, h)
        if s.piloted then
            s.shipUpX, s.shipUpY, s.shipUpZ, s.shipUpLocked = s.upX, s.upY, s.upZ, s.upLocked
            s.shipRadX, s.shipRadY, s.shipRadZ, s.shipDetach = s.radX, s.radY, s.radZ, s.detach
        else
            stepParkedShip(s, t, h)
        end
    end

    local lines = clamp((speed - LINES_FROM) / (LINES_TOP - LINES_FROM), 0, 1)
    if s.piloted and s.boosting then
        lines = min(lines * LINES_GEAR[s.gear], 1)
    end
    s.speedFx += (lines ^ 0.75 - s.speedFx) * min(h * LINES_EASE, 1)
end

-- A fresh state at the planet's spawn (Lumina `terrain::spawn` + `respawn`).
function Motion.spawn(t: any): State
    local function surface(x: number, y: number, z: number, hover: number)
        x, y, z = unit(x, y, z)
        local r = Ground.radius(t, x, y, z, hover)
        return x * r, y * r, z * r
    end
    local px, py, pz = surface(0, 1, 0, 1.15)
    local ux, uy, uz = unit(px, py, pz)
    local fx, fy, fz = transport(0, 0, 1, ux, uy, uz)
    local rx, ry, rz = unit(cross(0, 0, 1, ux, uy, uz))
    local sx, sy, sz = unit(px + rx * 6, py + ry * 6, pz + rz * 6 + 1.5)
    local shipR = Ground.radius(t, sx, sy, sz, SHIP_REST)
    local shipFx, shipFy, shipFz = transport(0, 0, 1, sx, sy, sz)
    local cubeX, cubeY, cubeZ = surface(px + 6, py, pz - 5, 2.6)
    local ballX, ballY, ballZ = surface(px + 3, py, pz - 9, 0.7)
    local s: State = {}
    for _, name in Motion.FIELDS do
        s[name] = 0
    end
    for _, name in Motion.FLAGS do
        s[name] = false
    end
    s.px, s.py, s.pz = px, py, pz
    s.faceX, s.faceY, s.faceZ = fx, fy, fz
    s.upX, s.upY, s.upZ, s.upLocked = ux, uy, uz, true
    s.radX, s.radY, s.radZ = ux, uy, uz
    s.groundedAt = NEVER
    s.basisX, s.basisY, s.basisZ = fx, fy, fz
    s.camPitch, s.camDist = 0.38, 14
    s.shipX, s.shipY, s.shipZ = sx * shipR, sy * shipR, sz * shipR
    s.shipFx, s.shipFy, s.shipFz = shipFx, shipFy, shipFz
    s.shipUpX, s.shipUpY, s.shipUpZ, s.shipUpLocked = sx, sy, sz, true
    s.shipRadX, s.shipRadY, s.shipRadZ = sx, sy, sz
    s.gear, s.restGen = 1, -1
    s.cubeX, s.cubeY, s.cubeZ = cubeX, cubeY, cubeZ
    s.ballX, s.ballY, s.ballZ = ballX, ballY, ballZ
    return s
end

-- Frame up of the player (radial while locked) and of the ship.
function Motion.playerUp(s: State): (number, number, number)
    if s.upLocked then
        return unit(s.px, s.py, s.pz)
    end
    return s.upX, s.upY, s.upZ
end

function Motion.shipUp(s: State): (number, number, number)
    if s.shipUpLocked then
        return unit(s.shipX, s.shipY, s.shipZ)
    end
    return s.shipUpX, s.shipUpY, s.shipUpZ
end

-- 1 inside the blue sky, 0 in space, for a camera `dist` from the planet centre.
function Motion.atmosphere(t: any, dist: number): number
    return clamp(1 - (dist - t.radius * SKY_TOP) / max(t.radius * SKY_FADE, 60), 0, 1)
end

return Motion
