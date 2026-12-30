-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Prediction.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- The client's side of prediction: one input per tick, shown at once through LensPredict, sent to
-- Lumina, and corrected by Lumina's answers. Lumina decides every outcome.
--
-- Stall lock: when Lumina reports a stall, or has confirmed nothing for STALL seconds, the
-- controls lock and nothing the player does is guessed, kept or sent; only an empty input goes out
-- now and then so Lumina notices the link is back. The session then continues from Lumina's state
-- (a new epoch), as if the lost time never happened on this side.
-- A frame that took long (a hitch) is no stall by itself: its ticks run at once, and Lumina gets
-- HITCH_GRACE seconds to confirm them. A hitch longer than MAX_HITCH ticks is a stall. When Lumina
-- did give up during a hitch, the controls lock as always, but the player is told only if the
-- session has not gone on NOTICE_WAIT seconds after the hitch.

local LensPredict = script.Parent.Parent:WaitForChild("LensPredict")
local Dent = require(LensPredict:WaitForChild("Dent"))
local Field = require(LensPredict:WaitForChild("Field"))
local Predictor = require(LensPredict:WaitForChild("Predictor"))
local Sim = require(script.Parent.Sim)
local Wire = require(script.Parent.Wire)

local HZ = 30
-- Lumina's STALL_THRESHOLD: 30 ticks.
local STALL = 1
local PROBE_EVERY = 0.25
-- Inputs already sent that every packet repeats, against loss.
local RESEND = 3
-- New ticks one packet carries; with the repeated ones it fills an INPUT_BLOCK.
local MAX_CATCH_UP = 28
-- A frame that owes HITCH ticks or more is a hitch. Up to MAX_HITCH ticks (1.3 s) are caught up in
-- that same frame; after a longer one Lumina has given up on this client anyway. No ticks are
-- ever owed to later frames.
local HITCH, MAX_HITCH = 15, 40
-- Seconds Lumina gets to confirm the ticks of a hitch. Given once, until it confirms again.
local HITCH_GRACE = 0.5
-- Seconds after a hitch before a lock it caused is shown to the player.
local NOTICE_WAIT = 0.75
-- Lumina refuses inputs stamped more than 15 ticks ahead of its clock.
local MOST_AHEAD = 10
-- Tick clock: compares how far this client runs ahead of Lumina with the first seconds of the
-- session and corrects a drift of more than DRIFT ticks by running up to 2% faster or slower.
local DRIFT, LEAD_SAMPLES = 2, 40
-- A terraform nobody answered is dropped after this long.
local DIG_TIMEOUT = 5

local Prediction = {}

export type Prediction = { [string]: any }

function Prediction.new(): Prediction
    return {
        field = nil,
        p = nil,
        started = false,
        locked = false,
        lockTick = 0,
        epoch = 0,
        serverTick = -1,
        acked = 0,
        progressAt = 0,
        heardAt = 0,
        ranAt = 0, -- when `advance` last ran
        hitchedAt = nil, -- end of the last hitch that began on a healthy link
        lockedAt = nil, -- since when the notice waits; nil until the next frame
        quiet = false, -- this lock came from a hitch
        hitchUntil = nil, -- end of the grace after a hitch; nil once Lumina confirmed again
        carry = 0,
        rate = 1,
        lead = 0,
        leadWant = nil,
        leads = 0,
        -- The input as it is now, with edges held until a tick takes them.
        live = Sim.input(),
        raw = Sim.input(),
        zoom = 0,
        window = {}, -- inputs to send: up to RESEND old ones, then the new ones
        fresh = 0,
        pool = {},
        packet = buffer.create(2 + Sim.BLOCK_MAX),
        probe = Sim.input(),
        probeAt = 0,
        shown = nil,
        digs = 0,
        digAt = 0,
        edits = nil,
        stats = { stalls = 0, packets = 0, bytes = 0 },
    }
end

-- The planet to predict on (Lumina's `settings` reply). A new one starts from Lumina's next state.
function Prediction.setWorld(c: Prediction, settings: { [string]: any })
    c.field = Field.new(settings)
    if c.edits then
        c.field.confirmCells(c.edits, true)
        c.edits = nil
    end
    local tick = if c.p then c.p.tick else 0
    c.p = Predictor.new(c.field)
    c.p.tick = tick
    c.started, c.shown = false, nil
end

-- Terrain edits Lumina confirmed: all of them (`replace`), or the ones that changed. `settled` is
-- the newest of this player's own terraforms they include.
function Prediction.edited(c: Prediction, cells: { number }?, replace: boolean, settled: number?)
    local field = c.field
    if not field then
        -- Before the planet's settings: kept until `setWorld`.
        if cells and (replace or not c.edits) then
            c.edits = cells
        elseif cells then
            table.move(cells, 1, #cells, #c.edits + 1, c.edits)
        end
        return
    end
    if cells then
        field.confirmCells(cells, replace)
    end
    if settled then
        field.settle(settled)
    end
end

-- Shows this player's own terraform to the predictor right away. Returns its number and what it
-- does to the meshes (LensPredict.Dent), or nil when the ray hits nothing (or the controls are
-- locked).
function Prediction.dig(
    c: Prediction,
    add: boolean,
    brush: number,
    eye: Vector3,
    dir: Vector3,
    now: number
): (number?, any)
    if c.locked or not c.started then
        return nil, nil
    end
    local x, y, z = Predictor.raycast(c.field, eye.X, eye.Y, eye.Z, dir.X, dir.Y, dir.Z)
    if not x then
        return nil, nil
    end
    local stroke = Dent.stroke(c.field, x, y, z, add, brush)
    c.digs += 1
    c.digAt = now
    c.field.guessBrush(c.digs, x, y, z, add, brush)
    return c.digs, stroke
end

local function clearInputs(c: Prediction)
    for _, i in c.window do
        table.insert(c.pool, i)
    end
    table.clear(c.window)
    c.fresh = 0
    local live = c.live
    live.jump, live.interact, live.zoom, c.zoom = false, false, 0, 0
end

local function lock(c: Prediction, now: number)
    if c.locked then
        return
    end
    c.locked = true
    c.lockedAt = nil
    -- Locked by Lumina while a frame stood still, or soon after one did.
    c.quiet = c.started
        and (
            (now - c.ranAt >= HITCH / HZ and c.ranAt - c.progressAt <= HITCH / HZ)
            or (c.hitchedAt ~= nil and now - c.hitchedAt < NOTICE_WAIT)
        )
    c.lockTick = c.p.tick + 1
    c.probeAt = now
    c.stats.stalls += 1
    -- The clock correction belongs to the session that ended. Kept over a long lock it would carry
    -- the probes further ahead than Lumina accepts.
    c.rate = 1
    clearInputs(c)
    -- What the player holds from here on never existed: the probe is neutral, looking where the
    -- last sent input looked.
    local probe, live = c.probe, c.live
    Sim.copyInput(Sim.input(), probe)
    probe.yaw, probe.pitch = live.yaw, live.pitch
end

-- Continues from Lumina's state `s`, forgetting every input it has not applied.
local function resume(c: Prediction, s: any, now: number)
    local p = c.p
    local tick = math.max(p.tick, s.serverTick, s.resumeTick or 0)
    if not c.started or tick > s.serverTick + MOST_AHEAD then
        tick = math.max(s.serverTick, s.resumeTick or 0)
    end
    Predictor.reset(p, s, tick)
    clearInputs(c)
    c.started, c.locked, c.quiet = true, false, false
    c.hitchedAt = nil
    c.epoch, c.acked, c.progressAt, c.hitchUntil = s.epoch, s.ackInput, now, nil
    c.carry, c.rate, c.leads, c.leadWant = 0, 1, 0, nil
end

local function followClock(c: Prediction, s: any)
    local lead = c.p.tick - s.serverTick
    c.leads += 1
    c.lead = if c.leads == 1
        then lead
        else c.lead + (lead - c.lead) / math.min(c.leads, LEAD_SAMPLES)
    if c.leads == LEAD_SAMPLES then
        c.leadWant = c.lead
    end
    local want = c.leadWant
    local off = if want then c.lead - want else 0
    c.rate = if math.abs(off) > DRIFT then 1 - math.clamp(off * 0.005, -0.02, 0.02) else 1
end

-- One 0x71 snapshot (`Sim.readSnapshot`, plain ticks), with the ball's poses filled in.
function Prediction.receive(c: Prediction, s: any, now: number)
    if not c.p or s.serverTick < c.serverTick then
        return
    end
    c.serverTick, c.heardAt = s.serverTick, now
    if not c.started then
        if s.status == Sim.STALLED then
            -- Lumina still holds an outage from before this join and continues only once it hears
            -- from the player. Without a probe both sides would wait for each other forever.
            if not c.locked then
                c.p.tick = s.serverTick
                lock(c, now)
            end
        elseif s.count > 0 then
            resume(c, s, now)
        end
        return
    end
    if s.status == Sim.STALLED then
        lock(c, now)
        return
    end
    local renewed = s.epoch ~= c.epoch
    if c.locked or renewed then
        if s.count > 0 and (renewed or s.ackInput >= c.lockTick) then
            resume(c, s, now)
        end
        return
    end
    if s.ackInput > c.acked then
        c.acked, c.progressAt, c.hitchUntil = s.ackInput, now, nil
    end
    if s.count > 0 then
        Predictor.confirm(c.p, s)
    end
    followClock(c, s)
end

-- This frame's controls (LensRenderer `Input` shape). Presses last until a tick has taken them.
function Prediction.input(c: Prediction, raw: { [string]: any })
    if c.locked then
        return
    end
    local live = c.live
    local jump, interact, boost = live.jump, live.interact, live.boostHeld
    c.zoom = math.clamp(c.zoom + (raw.zoom or 0), -16, 15.8)
    Sim.quantize(raw, live)
    live.zoom = math.clamp(math.round(c.zoom * 8), -128, 127)
    live.jump = live.jump or jump
    live.interact = live.interact or interact
    live.boostHeld = live.boost or boost
    live.boost = live.boostHeld
end

local function take(c: Prediction): any
    return table.remove(c.pool) or Sim.input()
end

local function send(c: Prediction, fire: (buffer) -> ())
    local window = c.window
    local n = Sim.putClientPacket(c.packet, window, 1, #window)
    fire(Wire.slice(c.packet, 0, n))
    c.stats.packets += 1
    c.stats.bytes += n
    c.fresh = 0
    while #window > RESEND do
        table.insert(c.pool, table.remove(window, 1))
    end
end

-- Runs the ticks due after `dt` more seconds and sends their inputs through `fire`.
function Prediction.advance(c: Prediction, now: number, dt: number, fire: (buffer) -> ())
    local p = c.p
    if not p or not (c.started or c.locked) then
        return
    end
    c.ranAt = now
    c.carry += dt * HZ * c.rate
    local due = c.carry // 1
    c.carry -= due
    if c.field and c.digAt > 0 and now - c.digAt > DIG_TIMEOUT then
        c.digAt = 0
        c.field.settle()
    end
    if due >= HITCH and not c.locked and now - dt - c.progressAt <= HITCH / HZ then
        c.hitchedAt = now
    end
    if not c.locked then
        local silent = now - c.progressAt
        if due > MAX_HITCH then
            lock(c, now)
        elseif due >= HITCH and not c.hitchUntil and silent - dt <= STALL then
            -- Nothing could be confirmed while this frame stood still.
            c.hitchUntil = now + HITCH_GRACE
        end
        if silent > STALL and not (c.hitchUntil and now < c.hitchUntil) then
            lock(c, now)
        end
    end
    if c.locked then
        c.lockedAt = c.lockedAt or now
        p.tick += due
        -- Where Lumina's clock is by now, at the latest. Probes beyond it would be refused.
        local latest = c.serverTick + math.max(now - c.heardAt, 0) * HZ // 1 + MOST_AHEAD
        if p.tick > latest then
            p.tick = latest
            c.lockTick = math.min(c.lockTick, p.tick + 1)
        end
        if now >= c.probeAt then
            c.probeAt = now + PROBE_EVERY
            c.probe.tick = p.tick + 1
            p.tick += 1
            c.carry -= 1
            local n = Sim.putClientPacket(c.packet, { c.probe }, 1, 1)
            fire(Wire.slice(c.packet, 0, n))
        end
        return
    end
    local live = c.live
    for _ = 1, due do
        local tick = p.tick + 1
        live.tick = tick
        Predictor.step(p, tick, live)
        local i = take(c)
        Sim.copyInput(live, i)
        table.insert(c.window, i)
        c.fresh += 1
        live.jump, live.interact, live.zoom, c.zoom = false, false, 0, 0
        live.boostHeld = false
        if c.fresh == MAX_CATCH_UP then
            send(c, fire)
        end
    end
    if c.fresh > 0 then
        send(c, fire)
    end
end

-- Whether to tell the player that the connection is lost.
function Prediction.lost(c: Prediction, now: number): boolean
    -- Before the first frame after the lock the wait has not begun.
    return c.locked and not (c.quiet and (not c.lockedAt or now - c.lockedAt < NOTICE_WAIT))
end

-- The view to draw now (LensPredict.View shape), or nil before Lumina's first state. While locked
-- it stands still.
function Prediction.frame(c: Prediction, dt: number): any
    if not c.started then
        return c.shown
    end
    if not c.locked or not c.shown then
        c.shown = Predictor.frame(c.p, c.live, math.clamp(c.carry, 0, 1), dt)
    end
    return c.shown
end

Prediction.playerScale = Predictor.playerScale
Prediction.dent = Dent.apply
Prediction.DIG_TIMEOUT = DIG_TIMEOUT

return Prediction
