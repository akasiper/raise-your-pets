-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Predictor.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Predictor: keeps one player's guess ahead of Lumina and corrects it.
--   step     one input tick: guess the next state, remember input + state
--   confirm  Lumina's state for an acknowledged tick: same -> keep the guess; different ->
--            take Lumina's values and replay the inputs it has not seen yet
--   frame    the pose to draw now: reacts to a key in the same frame, hides small corrections
--            by blending them out, shows large ones at once
-- Lumina decides every outcome. Nothing here is sent as a result, only drawn.

local Ground = require(script.Parent.Ground)
local Motion = require(script.Parent.Motion)
local Ring = require(script.Parent.Ring)
local View = require(script.Parent.View)

local sqrt, abs, clamp, max, min, round =
    math.sqrt, math.abs, math.clamp, math.max, math.min, math.round
local TICK = Motion.TICK
local UNTURNED: CFrame = CFrame.identity

local Predictor = {}

-- How far a guess may be from Lumina's rounded values and still count as the same.
-- (`SAME_POS` plus one step of the record's own position scale.)
local SAME_POS, SAME_VEL, SAME_TURN, SAME_PITCH, SAME_DIST = 0.009, 0.04, 0.006, 0.001, 0.005
local SAME_LEAN, SAME_HOLD, SAME_THRUST, SAME_BALL = 0.004, 0.04, 0.05, 0.15
local SAME_BALL_NEAR = 1e-4
-- Lumina counts how long a roll is held without end, the wire up to here. The roll is at full
-- strength after 2.4 s at most, so a longer count changes nothing.
local MOST_HOLD = 127 / 30
-- Corrections up to SNAP units are blended out at BLEND per second; larger ones jump.
local SNAP, SNAP_TURN, BLEND = 8, 1.2, 12
-- After this many seconds nothing is left of a correction (below 1e-6 m and rad).
local BLENDED = 1.5

local ON_SHIP, GROUNDED, BOOSTING, SHIFT_LOCK = 4, 1, 8, 16
local ESCAPING, ESCAPED, UP_LOCKED, HAS_SHIP, RESTING, TELEPORT = 32, 64, 512, 1024, 2048, 32768

Predictor.RING = 128
-- Longest run of ticks without an input that is filled with the held one (the wire's largest gap).
local MAX_GAP = 31

function Predictor.new(terrain: any): any
    local state = Motion.spawn(terrain)
    return {
        terrain = terrain,
        ring = Ring.new(Predictor.RING),
        state = state,
        -- One tick on from `state` with the input `live`, on ground `aheadGen`: what is drawn toward,
        -- and the next state itself when the tick comes with that same input. `landed`: it did, so
        -- `to` is already the view of `state`.
        ahead = table.clone(state),
        guessed = false,
        landed = false,
        -- The states in the ring from tick `pathFrom` on were stepped on the ground `pathGen`.
        pathGen = -1,
        pathFrom = 0,
        aheadGen = 0,
        work = table.clone(state),
        input = Ring.blankInput(),
        motion = {},
        held = Ring.blankInput(),
        started = false,
        tick = 0,
        acked = -1,
        serverTick = -1,
        -- Drawing: `from` at fraction `fromAt` moves to `to` at 1; `shown` is the last frame.
        from = View.new(),
        to = View.new(),
        base = View.new(),
        shown = View.new(),
        fromAt = 0,
        at = 0,
        drawn = false,
        drawnTick = 0,
        stale = true,
        errX = 0,
        errY = 0,
        errZ = 0,
        -- Seconds until `turn`, `shipErr` and `shipTurn` are blended out; 0 = they are nothing.
        blending = 0,
        turn = CFrame.identity,
        shipErr = Vector3.zero,
        shipTurn = CFrame.identity,
        stats = { confirms = 0, corrections = 0, snaps = 0, replayed = 0, lastError = 0, worst = 0 },
    }
end

-- Whether two inputs move the player the same way.
local function sameInput(a: Ring.Input, b: Ring.Input): boolean
    return a.yaw == b.yaw
        and a.pitch == b.pitch
        and a.moveX == b.moveX
        and a.moveZ == b.moveZ
        and a.jump == b.jump
        and a.interact == b.interact
        and a.boost == b.boost
        and a.shiftLock == b.shiftLock
        and a.zoom == b.zoom
        and a.ascend == b.ascend
        and a.roll == b.roll
        and a.rollSens == b.rollSens
        and a.gear == b.gear
end

local function copyInput(from: Ring.Input, to: Ring.Input)
    to.yaw = from.yaw
    to.pitch = from.pitch
    to.moveX = from.moveX
    to.moveZ = from.moveZ
    to.jump = from.jump
    to.interact = from.interact
    to.boost = from.boost
    to.shiftLock = from.shiftLock
    to.zoom = from.zoom
    to.ascend = from.ascend
    to.roll = from.roll
    to.rollSens = from.rollSens
    to.gear = from.gear
end

-- `ahead` and its view: the tick after `p.tick` with the input `p.live`.
local function guess(p: any)
    Ring.copyState(p.state, p.ahead)
    Motion.step(p.ahead, p.terrain, Motion.input(p.live, p.motion), TICK)
    View.write(p.ahead, p.terrain, p.to)
    p.guessed, p.landed, p.aheadGen = true, false, p.terrain.gen
end

local function advance(p: any, tick: number, input: Ring.Input)
    if
        p.guessed
        and tick == p.tick + 1
        and p.aheadGen == p.terrain.gen
        and sameInput(input, p.live)
    then
        -- Drawn already: the same step from the same state.
        p.state, p.ahead = p.ahead, p.state
        p.landed = true
    else
        Motion.step(p.state, p.terrain, Motion.input(input, p.motion), TICK)
        p.landed = false
    end
    p.guessed = false
    if p.pathGen ~= p.terrain.gen then
        p.pathGen, p.pathFrom = p.terrain.gen, tick
    end
    Ring.saveState(p.ring, tick, p.state)
    Ring.saveInput(p.ring, tick, input)
    p.tick = tick
end

-- Predicts `tick` from its input. Ticks only move forward. Ticks skipped since the last input run
-- with that one held, as Lumina does.
function Predictor.step(p: any, tick: number, input: Ring.Input)
    if tick <= p.tick then
        return
    end
    local held = p.held
    if p.started and tick - p.tick - 1 <= MAX_GAP then
        for missing = p.tick + 1, tick - 1 do
            advance(p, missing, held)
        end
    end
    advance(p, tick, input)
    for k, v in input :: any do
        held[k] = v
    end
    held.jump, held.interact, held.zoom = false, false, 0
    p.started = true
    p.stale = true
end

local function gap(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
    local x, y, z = ax - bx, ay - by, az - bz
    return sqrt(x * x + y * y + z * z)
end

local function gapV(ax: number, ay: number, az: number, v: Vector3): number
    return gap(ax, ay, az, v.X, v.Y, v.Z)
end

local function flat(v: Vector3, ux: number, uy: number, uz: number): (number, number, number)
    return Motion.transport(v.X, v.Y, v.Z, ux, uy, uz)
end

local function unit(x: number, y: number, z: number): (number, number, number)
    local m = sqrt(x * x + y * y + z * z)
    return x / m, y / m, z / m
end

-- Counters Lumina quantizes the same way (its `Record::from_sim`).
local function airTicks(s: any): number
    return if s.airT > 0 then clamp(round(s.airT * 30 + 0.5), 0, 31) else 0
end

local function ledgeTicks(s: any): number
    return if s.grounded then 0 else clamp(round(min(s.time - s.groundedAt, 1) * 30), 0, 7)
end

local function adoptShip(
    s: any,
    a: any,
    force: boolean,
    locked: boolean,
    same: number,
    gen: number
): boolean
    local ship, flags, piloted = a.ship, a.flags, s.piloted
    local changed = false
    local resting = bit32.btest(flags, RESTING)
    if
        force
        or gap(s.shipX, s.shipY, s.shipZ, ship.x, ship.y, ship.z) > same
        or gap(s.shipVx, s.shipVy, s.shipVz, ship.vx, ship.vy, ship.vz) > SAME_VEL
        or resting ~= s.resting
    then
        changed = true
        s.shipX, s.shipY, s.shipZ = ship.x, ship.y, ship.z
        s.shipRadX, s.shipRadY, s.shipRadZ = unit(ship.x, ship.y, ship.z)
        s.shipVx, s.shipVy, s.shipVz = ship.vx, ship.vy, ship.vz
        s.resting = resting
        -- Lumina says it rests on the ground as it is now: no need to search for it again.
        s.restGen = if resting then gen else -1
    end
    if piloted then
        s.shipUpX, s.shipUpY, s.shipUpZ, s.shipUpLocked = s.upX, s.upY, s.upZ, locked
    elseif s.shipUpLocked then
        s.shipUpX, s.shipUpY, s.shipUpZ = unit(s.shipX, s.shipY, s.shipZ)
    end
    local sx, sy, sz = s.shipUpX, s.shipUpY, s.shipUpZ
    local nose = ship.heading.LookVector
    local ox, oy, oz = Motion.transport(s.shipFx, s.shipFy, s.shipFz, sx, sy, sz)
    if force or gapV(ox, oy, oz, nose) > SAME_TURN then
        changed = true
        s.shipFx, s.shipFy, s.shipFz = flat(nose, sx, sy, sz)
    end
    if
        force
        or abs(s.pitch - ship.pitch) > SAME_LEAN
        or abs(s.bank - ship.bank) > SAME_LEAN
        or abs(s.roll - ship.roll) > SAME_LEAN
        or abs(s.climb - ship.climb) > SAME_LEAN
        or abs(s.rollRate - ship.rollRate) > SAME_LEAN
        or abs(clamp(s.rollHold, -MOST_HOLD, MOST_HOLD) - ship.rollHold) > SAME_HOLD
        or abs(s.thrust - ship.thrust) > SAME_THRUST
    then
        changed = true
        s.pitch, s.bank, s.roll, s.climb = ship.pitch, ship.bank, ship.roll, ship.climb
        s.rollRate, s.rollHold, s.thrust = ship.rollRate, ship.rollHold, ship.thrust
    end
    return changed
end

-- Something differs, and the snapshot has Lumina's own numbers (0x72): take all of them, also where
-- the difference is too small to count. A guess that starts from exactly Lumina's state stays
-- the same as Lumina; one that starts a millimetre away soon needs the next correction.
local function sharpen(s: any, a: any, piloted: boolean, locked: boolean)
    local x, y, z = a.x, a.y, a.z
    s.px, s.py, s.pz = x, y, z
    s.radX, s.radY, s.radZ = unit(x, y, z)
    s.standR = if s.grounded then sqrt(x * x + y * y + z * z) else 0
    s.vx, s.vy, s.vz = a.vx, a.vy, a.vz
    s.basisX, s.basisY, s.basisZ = a.fx, a.fy, a.fz
    if locked then
        s.upX, s.upY, s.upZ = s.radX, s.radY, s.radZ
    elseif a.radX then
        s.upX, s.upY, s.upZ = a.ux, a.uy, a.uz
        s.radX, s.radY, s.radZ = a.radX, a.radY, a.radZ
    end
    local ship = a.ship
    if piloted then
        s.roll, s.rollRate, s.climb = ship.roll, ship.rollRate, ship.climb
        s.walkCam = a.walkCam or s.walkCam
        s.shipUpX, s.shipUpY, s.shipUpZ = s.upX, s.upY, s.upZ
        s.shipRadX, s.shipRadY, s.shipRadZ = s.radX, s.radY, s.radZ
    end
    if a.shipSent and bit32.btest(a.flags, HAS_SHIP) then
        s.shipX, s.shipY, s.shipZ = ship.x, ship.y, ship.z
        s.shipVx, s.shipVy, s.shipVz = ship.vx, ship.vy, ship.vz
    end
end

-- Writes Lumina's record `a` (LensStream.Sim snapshot) over state `s`, only where they differ by
-- more than the wire's rounding (`force`: everywhere). True when anything had to change.
-- Everything the next step reads is on the wire, so the replay starts from what Lumina has.
local function adopt(s: any, a: any, force: boolean, gen: number): boolean
    local changed = force
    local flags = a.flags
    local same = SAME_POS + a.step
    local piloted = bit32.btest(flags, ON_SHIP)
    if piloted ~= s.piloted then
        changed = true
        s.piloted = piloted
        if piloted then
            s.walkCam = s.camDist
        end
    end
    local grounded = bit32.btest(flags, GROUNDED)
    if force or gap(s.px, s.py, s.pz, a.x, a.y, a.z) > same or grounded ~= s.grounded then
        changed = true
        s.px, s.py, s.pz = a.x, a.y, a.z
        s.radX, s.radY, s.radZ = unit(a.x, a.y, a.z)
        s.grounded = grounded
        s.standR = if grounded then sqrt(a.x * a.x + a.y * a.y + a.z * a.z) else 0
    end
    if force or gap(s.vx, s.vy, s.vz, a.vx, a.vy, a.vz) > SAME_VEL then
        changed = true
        s.vx, s.vy, s.vz = a.vx, a.vy, a.vz
    end
    if force or airTicks(s) ~= a.airTicks then
        changed = true
        s.airT = if a.airTicks > 0 then (a.airTicks - 0.5) / 30 else 0
    end
    if force or ledgeTicks(s) ~= a.ledgeTicks then
        changed = true
        s.groundedAt = s.time - a.ledgeTicks / 30
    end
    if force or min(s.missDeck, 7) ~= a.missDeck then
        changed = true
        s.missDeck = a.missDeck
    end
    if (s.tick - a.tick - a.phase) % 4 ~= 0 then
        changed = true
        s.tick = a.tick + a.phase
    end
    local locked = bit32.btest(flags, UP_LOCKED)
    if
        force
        or locked ~= s.upLocked
        or (not locked and gap(s.upX, s.upY, s.upZ, a.ux, a.uy, a.uz) > SAME_TURN)
    then
        changed = true
        s.upLocked = locked
        s.upX, s.upY, s.upZ = a.ux, a.uy, a.uz
    end
    if locked then
        s.upX, s.upY, s.upZ = unit(s.px, s.py, s.pz)
    end
    local ux, uy, uz = s.upX, s.upY, s.upZ
    local fx, fy, fz = Motion.transport(s.basisX, s.basisY, s.basisZ, ux, uy, uz)
    if force or gap(fx, fy, fz, a.fx, a.fy, a.fz) > SAME_TURN then
        changed = true
        s.basisX, s.basisY, s.basisZ = Motion.transport(a.fx, a.fy, a.fz, ux, uy, uz)
    end
    -- The avatar is not drawn while piloting, so its rotation is not sent then.
    if not piloted then
        fx, fy, fz = Motion.transport(s.faceX, s.faceY, s.faceZ, ux, uy, uz)
        local look = a.rot.LookVector
        if force or gapV(fx, fy, fz, look) > SAME_TURN then
            changed = true
            s.faceX, s.faceY, s.faceZ = flat(look, ux, uy, uz)
        end
    end
    if force or abs(s.camPitch - a.camPitch) > SAME_PITCH then
        changed = true
        s.camPitch = a.camPitch
    end
    if force or abs(s.camDist - a.camDist) > SAME_DIST then
        changed = true
        s.camDist = a.camDist
    end
    if piloted and s.gear ~= a.gear then
        changed = true
        s.gear = a.gear
    end
    if a.shipSent and bit32.btest(flags, HAS_SHIP) then
        changed = adoptShip(s, a, force, locked, same, gen) or changed
    end
    if changed then
        s.squash, s.detach, s.speedFx = a.squash, a.detach, a.speedFx
        s.speed, s.escapeVelocity, s.gravity = a.speed, a.escapeVelocity, a.gravity
        s.boosting = bit32.btest(flags, BOOSTING)
        s.shiftLock = bit32.btest(flags, SHIFT_LOCK)
        s.escape = if bit32.btest(flags, ESCAPED)
            then Motion.ESCAPED
            elseif bit32.btest(flags, ESCAPING) then Motion.ESCAPING
            else Motion.BOUND
        if a.exact then
            sharpen(s, a, piloted, locked)
        end
    end
    return changed
end

-- The world's ball. Near the player its state comes exactly; elsewhere there are its poses at this
-- tick and the one before (`a.ball`, `a.ballBefore`), and a step moves it by exactly speed * TICK.
local function adoptBall(s: any, a: any): boolean
    if a.ballX then
        if gap(s.ballX, s.ballY, s.ballZ, a.ballX, a.ballY, a.ballZ) <= SAME_BALL_NEAR then
            return false
        end
        s.ballX, s.ballY, s.ballZ = a.ballX, a.ballY, a.ballZ
        s.ballVx, s.ballVy, s.ballVz = a.ballVx, a.ballVy, a.ballVz
        return true
    end
    local pos, before = a.ball, a.ballBefore
    if not pos or not before or gapV(s.ballX, s.ballY, s.ballZ, pos) <= SAME_BALL then
        return false
    end
    local v = (pos - before) / TICK
    s.ballX, s.ballY, s.ballZ = pos.X, pos.Y, pos.Z
    s.ballVx, s.ballVy, s.ballVz = v.X, v.Y, v.Z
    return true
end

local function replay(p: any, from: number)
    local s, ring = p.state, p.ring
    local gen = p.terrain.gen
    local same = if p.pathGen == gen then p.pathFrom else math.huge
    p.pathGen, p.pathFrom = gen, math.min(same, from)
    -- Without an acknowledgement yet `from` is far in the past: the ring holds all there is.
    for tick = math.max(from, p.tick - Predictor.RING + 1), p.tick do
        if Ring.loadInput(ring, tick, p.input) then
            Motion.step(s, p.terrain, Motion.input(p.input, p.motion), TICK)
            p.stats.replayed += 1
            if tick + 1 >= same and Ring.isState(ring, tick, s) then
                -- Back on the old path, and the ground is still the same: the rest of it stands.
                Ring.loadState(ring, p.tick, s)
                return
            end
            Ring.saveState(ring, tick, s)
        end
    end
end

-- Moves the drawing to a new guess without a jump: what was on screen becomes an offset that
-- `frame` blends out, unless it is too large to hide.
local function absorb(p: any, snap: boolean)
    if not p.drawn then
        return
    end
    local before = p.base
    local bx, by, bz, rot = before.x, before.y, before.z, before.rot
    local shipPos, shipRot = before.ship.pos, before.ship.rot
    local at = if p.stale then 0 else p.at
    View.write(p.state, p.terrain, p.from)
    guess(p)
    View.mix(p.from, p.to, at, before)
    p.fromAt, p.at, p.stale, p.drawnTick = 0, at, false, p.tick
    local ex, ey, ez = p.errX + bx - before.x, p.errY + by - before.y, p.errZ + bz - before.z
    local size = sqrt(ex * ex + ey * ey + ez * ez)
    local turn = p.turn * rot * before.rot:Inverse()
    local shipErr = p.shipErr + shipPos - before.ship.pos
    local shipTurn = p.shipTurn * shipRot * before.ship.rot:Inverse()
    if snap or size > SNAP or shipErr.Magnitude > SNAP then
        p.errX, p.errY, p.errZ, p.turn = 0, 0, 0, CFrame.identity
        p.shipErr, p.shipTurn, p.blending = Vector3.zero, CFrame.identity, 0
        p.stats.snaps += 1
        return
    end
    p.errX, p.errY, p.errZ, p.shipErr, p.blending = ex, ey, ez, shipErr, BLENDED
    local _, angle = turn:ToAxisAngle()
    p.turn = if abs(angle) > SNAP_TURN then CFrame.identity else turn
    _, angle = shipTurn:ToAxisAngle()
    p.shipTurn = if abs(angle) > SNAP_TURN then CFrame.identity else shipTurn
end

-- Whether this world has the cube, ball and ship. Lumina gives a world all three or none, and says
-- which with HAS_SHIP. Without them nothing is guessed for them: no bumping into them, no boarding.
local function adoptProps(p: any, a: any)
    local props = bit32.btest(a.flags, HAS_SHIP)
    if (p.terrain.props ~= false) ~= props then
        p.terrain.props = props
        p.guessed, p.landed, p.stale = false, false, true
        p.pathGen = -1
    end
end

-- Lumina's snapshot `a` (LensStream.Sim shape, positions also as x / y / z numbers), which has
-- applied every input up to `a.ackInput`. Returns true when the guess had to be corrected.
function Predictor.confirm(p: any, a: any): boolean
    if a.tick <= p.serverTick then
        return false
    end
    p.serverTick = a.tick
    local ack = a.ackInput
    if ack < p.acked then
        return false
    end
    p.acked = ack
    local stats, s = p.stats, p.work
    stats.confirms += 1
    adoptProps(p, a)
    local known = Ring.loadState(p.ring, ack, s)
    if not known then
        Ring.copyState(p.state, s)
    end
    local dx, dy, dz = s.px - a.x, s.py - a.y, s.pz - a.z
    local changed = adopt(s, a, not known, p.terrain.gen)
    local ball = adoptBall(s, a)
    if not changed and not ball then
        stats.lastError = 0
        return false
    end
    p.work, p.state = p.state, s
    p.guessed, p.landed = false, false
    if ack > p.tick then
        p.tick = ack
    end
    Ring.saveState(p.ring, ack, s)
    replay(p, ack + 1)
    absorb(p, bit32.btest(a.flags, TELEPORT))
    if changed then
        local size = sqrt(dx * dx + dy * dy + dz * dz)
        stats.corrections += 1
        stats.lastError = size
        stats.worst = math.max(stats.worst, size)
    end
    return changed
end

-- Starts again from Lumina's state: a new session epoch, or a teleport. Every remembered input
-- is dropped, so nothing pressed before can be replayed. New inputs start above `tick`.
function Predictor.reset(p: any, a: any, tick: number)
    -- Lumina turns the player by the change since the last look it applied.
    if Ring.loadInput(p.ring, a.ackInput, p.input) then
        p.state.yaw = p.input.yaw
    end
    Ring.clear(p.ring)
    adoptProps(p, a)
    adopt(p.state, a, true, p.terrain.gen)
    adoptBall(p.state, a)
    p.tick, p.acked, p.serverTick = tick, a.ackInput, a.tick
    p.errX, p.errY, p.errZ, p.turn = 0, 0, 0, CFrame.identity
    p.shipErr, p.shipTurn, p.blending = Vector3.zero, CFrame.identity, 0
    p.drawn, p.stale, p.started = false, true, false
    p.guessed, p.landed = false, false
end

-- The pose to draw `at` (0..1) of the way through the tick after `p.tick`, with the input as it
-- is right now. `dt` = seconds since the last frame. The returned view is reused every frame.
function Predictor.frame(p: any, live: Ring.Input, at: number, dt: number): View.View
    local seen = p.live
    if not seen then
        seen = Ring.blankInput()
        p.live = seen
    end
    local fresh = p.stale or not p.drawn
    if not sameInput(seen, live) then
        copyInput(live, seen)
        fresh = true
    end
    local base = p.base
    if fresh then
        if p.drawn and not p.stale then
            -- Continue from what is on screen, so a key press never makes the pose jump.
            p.from, base = base, p.from
            p.base = base
            p.fromAt = math.min(p.at, at)
        else
            local to = p.to
            p.fromAt = 0
            if p.landed and p.aheadGen == p.terrain.gen and p.tick == p.drawnTick + 1 then
                -- What was drawn toward is where the tick ended.
                p.from, p.to = to, p.from
            else
                View.write(p.state, p.terrain, p.from)
            end
            if p.drawn and p.tick == p.drawnTick + 1 then
                -- The tick ended with another input than the one drawn toward: blend that out.
                p.errX += to.x - p.from.x
                p.errY += to.y - p.from.y
                p.errZ += to.z - p.from.z
            end
            p.drawnTick = p.tick
        end
        guess(p)
        p.stale, p.drawn = false, true
    end
    p.at = at
    local span = 1 - p.fromAt
    View.mix(p.from, p.to, if span > 1e-6 then (at - p.fromAt) / span else 1, base)

    local keep = math.exp(-BLEND * dt)
    p.errX *= keep
    p.errY *= keep
    p.errZ *= keep
    local out = p.shown
    View.shift(base, p.errX, p.errY, p.errZ, out)
    if p.blending > 0 then
        p.blending -= dt
        if p.blending > 0 then
            p.turn = UNTURNED:Lerp(p.turn, keep)
            p.shipErr *= keep
            p.shipTurn = UNTURNED:Lerp(p.shipTurn, keep)
            out.rot = p.turn * out.rot
            out.ship.pos += p.shipErr
            out.ship.rot = p.shipTurn * out.ship.rot
        else
            p.turn, p.shipErr, p.shipTurn = CFrame.identity, Vector3.zero, CFrame.identity
        end
    end
    return out
end

-- What other players see of the newest guess, into `out` (a View). They are shown moving on at `vel`,
-- so it is never more than what the last tick really moved: whom rock holds keeps a speed (pushing
-- against a wall, or falling onto a ledge) without getting anywhere.
function Predictor.pose(p: any, out: View.View): View.View
    local s = p.state
    View.pose(s, p.terrain, out)
    local x, y, z = Ring.place(p.ring, p.tick - 1)
    local most = (s.vx * s.vx + s.vy * s.vy + s.vz * s.vz) * TICK
    if x and most > 0 then
        local moved = (s.px - x) * s.vx + (s.py - y) * s.vy + (s.pz - z) * s.vz
        if moved < most then
            out.vel *= max(moved / most, 0)
        end
    end
    return out
end

Predictor.newPose = View.new
Predictor.playerScale = View.playerScale

-- First solid point along a ray, for aiming terraform before Lumina answers.
Predictor.raycast = Ground.raycast

return Predictor
