-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Peers.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Other players. The Roblox server predicts every player from their inputs (LensPredict) and sends
-- everyone a small message with the results; when Lumina corrects a player there, the next message
-- carries the corrected pose, so everyone sees the wrong step taken back. This message stays
-- between the Roblox server and its clients: Lumina never sees it.
--
--   u8 count, u32 tick, count x {
--     u8 slot, u8 flags, u8 lag (tick - the pose's tick), u8 squash or thrust,
--     i32 x3 position / 256, i16 x3 velocity / 16, u32 rotation (smallest three, 10 bits each),
--     with SHIP: i32 x3 ship position / 256, u32 ship rotation }
-- `slot` is the player's number on this server (attribute SLOT on the Player). On the ship the
-- pose is the ship's; the avatar is not drawn then.
--# selene: allow(incorrect_standard_library_use) -- buffer.readbits is newer than selene's Roblox std

local Clock = require(script.Parent.Clock)
local Sim = require(script.Parent.Sim)
local Wire = require(script.Parent.Wire)

local readu8, writeu8 = buffer.readu8, buffer.writeu8

local Peers = {}

Peers.SLOT = "LensSlot"
-- A new pose goes out at once; with more than FEW players in the server only this often.
Peers.FEW, Peers.SEND_EVERY = 8, 1 / 15
-- An unchanged pose, and a parked ship, are repeated this often.
Peers.REFRESH = 1

local ON_SHIP, BOOSTING, GROUNDED, SHIP = 1, 2, 4, 8
local HEADER, POSE, SHIP_POSE = 5, 26, 16
local KEEP = 12
-- Players are shown this much ahead of the poses that surely arrived, moving on from the newest one
-- at its speed for at most EXTRAPOLATE, then held still; dropped when silent for GONE.
local AHEAD, EXTRAPOLATE, GONE = 0.05, 0.25, 3
-- When a newer pose shows a different place, the difference fades out over about this long.
local FADE = 0.05
-- A pose further than this from where the last one was heading is a jump, not a movement.
local SNAP = 8

local function putPlace(b: buffer, o: number, x: number, y: number, z: number)
    buffer.writei32(b, o, math.round(x * 256))
    buffer.writei32(b, o + 4, math.round(y * 256))
    buffer.writei32(b, o + 8, math.round(z * 256))
end

local function speed(v: number): number
    return math.clamp(math.round(v * 16), -32767, 32767)
end

-- ── Roblox server ───────────────────────────────────────────────────────────

export type Entry = {
    slot: number,
    tick: number,
    view: any, -- LensPredict.View pose
    withShip: boolean,
}

-- Splits `count` entries into messages that fit an UnreliableRemoteEvent, handed to `send`.
-- `scratch` is reused between calls.
function Peers.encode(
    scratch: buffer,
    entries: { Entry },
    count: number,
    limit: number,
    send: (buffer) -> ()
)
    local i = 1
    while i <= count do
        local base = 0
        local from, size = i, HEADER
        while i <= count and i - from < 255 do
            local n = POSE + (if entries[i].withShip then SHIP_POSE else 0)
            if size + n > limit then
                break
            end
            size += n
            base = math.max(base, entries[i].tick)
            i += 1
        end
        writeu8(scratch, 0, i - from)
        buffer.writeu32(scratch, 1, base % 4294967296)
        local o = HEADER
        for k = from, i - 1 do
            local e = entries[k]
            local v = e.view
            local piloted = bit32.btest(v.flags, Sim.ON_SHIP)
            writeu8(scratch, o, e.slot)
            writeu8(
                scratch,
                o + 1,
                (if piloted then ON_SHIP else 0)
                    + (if bit32.btest(v.flags, Sim.BOOSTING) then BOOSTING else 0)
                    + (if bit32.btest(v.flags, Sim.GROUNDED) then GROUNDED else 0)
                    + (if e.withShip then SHIP else 0)
            )
            writeu8(scratch, o + 2, math.min(base - e.tick, 255))
            writeu8(
                scratch,
                o + 3,
                if piloted
                    then math.clamp(math.round(v.ship.thrust * 50), 0, 255)
                    else math.clamp(math.round(v.squash * 127), -127, 127) % 256
            )
            putPlace(scratch, o + 4, v.x, v.y, v.z)
            buffer.writei16(scratch, o + 16, speed(v.vel.X))
            buffer.writei16(scratch, o + 18, speed(v.vel.Y))
            buffer.writei16(scratch, o + 20, speed(v.vel.Z))
            Sim.putRotation(scratch, (o + 22) * 8, if piloted then v.ship.rot else v.rot)
            o += POSE
            if e.withShip then
                putPlace(scratch, o, v.ship.pos.X, v.ship.pos.Y, v.ship.pos.Z)
                Sim.putRotation(scratch, (o + 12) * 8, v.ship.rot)
                o += SHIP_POSE
            end
        end
        send(Wire.slice(scratch, 0, o))
    end
end

-- ── Client ──────────────────────────────────────────────────────────────────

local parts = table.create(4, 0)
local function rotation(b: buffer, o: number): CFrame
    parts[1] = buffer.readbits(b, o * 8, 2)
    for i = 1, 3 do
        parts[i + 1] = buffer.readbits(b, o * 8 + i * 10 - 8, 10)
    end
    return Sim.rotation(parts, 1, 10)
end

local function place(b: buffer, o: number): Vector3
    return Vector3.new(buffer.readi32(b, o), buffer.readi32(b, o + 4), buffer.readi32(b, o + 8))
        / 256
end

function Peers.new(): any
    return { list = {} }
end

local function newPeer(slot: number): any
    local poses = table.create(KEEP)
    for i = 1, KEEP do
        poses[i] = { tick = -1, onShip = false, boosting = false, jump = false }
    end
    return {
        slot = slot,
        clock = Clock.new(),
        poses = poses,
        n = 0,
        at = 0,
        ship = nil,
        shown = {},
        -- What `shown` was made from, and what is left of the last difference.
        seen = 0,
        shownAt = 0,
        off = Vector3.zero,
    }
end

-- One message from the server. `own` is this player's slot: they see their own prediction.
function Peers.receive(peers: any, b: buffer, own: number?, now: number)
    local count, low = readu8(b, 0), buffer.readu32(b, 1)
    local near = peers.tick or low
    local base = Wire.nearTick(low, near)
    peers.tick = base
    local o = HEADER
    for _ = 1, count do
        local slot, flags = readu8(b, o), readu8(b, o + 1)
        local tick = base - readu8(b, o + 2)
        if slot ~= own then
            local peer = peers.list[slot]
            if not peer then
                peer = newPeer(slot)
                peers.list[slot] = peer
            end
            local last = if peer.n > 0 then peer.poses[(peer.n - 1) % KEEP + 1] else nil
            peer.at = now
            if not last or tick > last.tick then
                Clock.arrive(peer.clock, tick, now)
                peer.n += 1
                local pose = peer.poses[(peer.n - 1) % KEEP + 1]
                pose.tick = tick
                pose.onShip = bit32.btest(flags, ON_SHIP)
                pose.boosting = bit32.btest(flags, BOOSTING)
                pose.pos = place(b, o + 4)
                pose.vel = Vector3.new(
                    buffer.readi16(b, o + 16),
                    buffer.readi16(b, o + 18),
                    buffer.readi16(b, o + 20)
                ) / 16
                pose.rot = rotation(b, o + 22)
                local extra = readu8(b, o + 3)
                pose.thrust = if pose.onShip then extra / 50 else 0
                pose.squash = if pose.onShip
                    then 0
                    else (if extra > 127 then extra - 256 else extra) / 127
                -- Boarding, leaving and respawning move a player at once.
                pose.jump = not last
                    or last.onShip ~= pose.onShip
                    or (pose.pos - last.pos - last.vel * ((tick - last.tick) / 30)).Magnitude
                        > SNAP
                if pose.onShip then
                    peer.ship = nil
                end
            end
            if bit32.btest(flags, SHIP) then
                peer.ship = { pos = place(b, o + POSE), rot = rotation(b, o + POSE + 12) }
            end
        end
        o += POSE + (if bit32.btest(flags, SHIP) then SHIP_POSE else 0)
    end
end

-- The two of the first `n` poses around tick `t` (the same one twice: nothing on that side).
local function around(peer: any, n: number, t: number): (any, any)
    local poses = peer.poses
    local a = poses[(n - 1) % KEEP + 1]
    local b = a
    for back = 1, math.min(n, KEEP) - 1 do
        if a.tick <= t then
            break
        end
        b, a = a, poses[(n - 1 - back) % KEEP + 1]
    end
    return a, b
end

local function placeAt(a: any, b: any, t: number): Vector3
    if a == b or t <= a.tick or b.jump then
        -- Past the newest pose, before the oldest one, or waiting for a jump to happen.
        local ahead = math.clamp((t - a.tick) / 30, 0, EXTRAPOLATE)
        return a.pos + a.vel * (if a == b then ahead else 0)
    end
    return a.pos:Lerp(b.pos, (t - a.tick) / (b.tick - a.tick))
end

-- Calls `visit(slot, pose, parkedShip?)` for every peer at local time `now`. `pose`: pos, rot, vel,
-- onShip, thrust, squash. The tables are reused every frame.
function Peers.each(peers: any, now: number, visit: (number, any, any) -> ())
    for slot, peer in peers.list do
        if now - peer.at > GONE then
            peers.list[slot] = nil
            continue
        end
        local t = Clock.at(peer.clock, now)
        if not t or peer.n == 0 then
            continue
        end
        t += AHEAD * 30
        local out = peer.shown
        local a, b = around(peer, peer.n, t)
        local pos, rot = placeAt(a, b, t), a.rot
        out.squash, out.thrust = a.squash, a.thrust
        if a ~= b and t > a.tick and not b.jump then
            local f = (t - a.tick) / (b.tick - a.tick)
            rot = a.rot:Lerp(b.rot, f)
            out.squash = a.squash + (b.squash - a.squash) * f
            out.thrust = a.thrust + (b.thrust - a.thrust) * f
        end
        -- Poses since the last frame: what the older ones would show now, against the newer ones.
        local fresh = peer.n - peer.seen
        local jumped = peer.seen == 0 or fresh >= KEEP - 1
        for back = 0, math.min(fresh, KEEP) - 1 do
            jumped = jumped or peer.poses[(peer.n - 1 - back) % KEEP + 1].jump
        end
        local left = math.exp(-math.max(now - peer.shownAt, 0) / FADE)
        if jumped then
            peer.off, out.rot = Vector3.zero, rot
        else
            if fresh > 0 then
                local c, d = around(peer, peer.seen, t)
                peer.off += placeAt(c, d, t) - pos
            end
            peer.off *= left
            out.rot = out.rot:Lerp(rot, 1 - left * left)
        end
        peer.seen, peer.shownAt = peer.n, now
        out.pos = pos + peer.off
        out.vel, out.onShip, out.boosting = a.vel, a.onShip, a.boosting
        visit(slot, out, if a.onShip then nil else peer.ship)
    end
end

return Peers
