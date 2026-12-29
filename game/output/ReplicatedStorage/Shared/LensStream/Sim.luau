-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Sim.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!native
--!optimize 2
--# selene: allow(incorrect_standard_library_use) -- buffer.readbits is newer than selene's Roblox std
-- Lumina sim messages, wire version 2 (Lumina docs/wire-v2.md): INPUT_BLOCK (in the client
-- packet 0x73 and the relay's 0x70 batch), 0x71 SIM_SNAPSHOT and 0x72 SIM_STATE. Encoding and
-- decoding only.

local Wire = require(script.Parent.Wire)

local readu8, readu32, readbits = buffer.readu8, buffer.readu32, buffer.readbits
local readf64 = buffer.readf64
local writeu8, writeu32, writebits = buffer.writeu8, buffer.writeu32, buffer.writebits
local signed = Wire.signed

local Sim = {}

Sim.GROUNDED = 1
Sim.FREEFALL = 2
Sim.ON_SHIP = 4
Sim.BOOSTING = 8
Sim.SHIFT_LOCK = 16
Sim.ESCAPING = 32
Sim.ESCAPED = 64
Sim.NEAR_SHIP = 256
Sim.UP_LOCKED = 512
Sim.HAS_SHIP = 1024
Sim.SHIP_RESTING = 2048
-- Positions of this record are in 1/64 m instead of 1/1024 m.
Sim.FAR = 16384
Sim.TELEPORT = 32768

-- Block control bits.
Sim.RESPAWN, Sim.LEAVE, Sim.RESYNC = 32, 64, 128
Sim.MAX_INPUTS, Sim.MAX_GAP = 31, 31
-- Most bytes one block can take.
Sim.BLOCK_MAX = 5 + 31 * 13
-- Room for any 0x72 message.
Sim.STATE_MAX = 256

-- Stall gate states.
Sim.OK, Sim.LATE, Sim.STALLED = 0, 1, 2

-- One input in wire units (the LensPredict.Ring shape) plus the tick it was made for.
export type Input = {
    tick: number,
    moveX: number,
    moveZ: number,
    ascend: number,
    roll: number,
    rollSens: number,
    gear: number,
    zoom: number,
    yaw: number,
    pitch: number,
    jump: boolean,
    interact: boolean,
    boost: boolean,
    shiftLock: boolean,
    noKrackle: boolean,
}

function Sim.input(): Input
    return {
        tick = 0,
        moveX = 0,
        moveZ = 0,
        ascend = 0,
        roll = 0,
        rollSens = 0,
        gear = 1,
        zoom = 0,
        yaw = 0,
        pitch = 0,
        jump = false,
        interact = false,
        boost = false,
        shiftLock = false,
        noKrackle = false,
    }
end

local function q(v: number?, scale: number, lo: number, hi: number): number
    return math.clamp(math.round((v or 0) * scale), lo, hi)
end

-- The LensRenderer `Input` shape in wire units. Both sides simulate these rounded values.
function Sim.quantize(raw: { [string]: any }, out: Input): Input
    out.moveX = q(raw.moveX, 127, -127, 127)
    out.moveZ = q(raw.moveZ, 127, -127, 127)
    out.ascend = q(raw.ascend, 127, -127, 127)
    out.roll = q(raw.roll, 127, -127, 127)
    -- Roll sensitivity 1 (heavy) ..= 5 only travels while rolling.
    out.rollSens = if out.roll == 0
        then 0
        else math.clamp(math.floor(raw.rollSensitivity or 1), 1, 5)
    out.gear = math.clamp(math.floor(raw.gear or 1), 1, 4)
    out.zoom = q(raw.zoom, 8, -128, 127)
    out.yaw = (raw.yawAbs or 0) % 65536
    out.pitch = q(raw.pitchAbs, 8192, -32768, 32767)
    out.jump, out.interact = raw.jump == true, raw.interact == true
    out.boost, out.shiftLock = raw.boost == true, raw.shiftLock == true
    out.noKrackle = raw.noKrackle == true
    return out
end

function Sim.copyInput(from: Input, to: Input)
    to.tick = from.tick
    to.moveX, to.moveZ, to.ascend, to.roll = from.moveX, from.moveZ, from.ascend, from.roll
    to.rollSens, to.gear, to.zoom = from.rollSens, from.gear, from.zoom
    to.yaw, to.pitch = from.yaw, from.pitch
    to.jump, to.interact, to.boost = from.jump, from.interact, from.boost
    to.shiftLock, to.noKrackle = from.shiftLock, from.noKrackle
end

-- What an input becomes when it is repeated: edges and zoom happen once.
local function hold(i: Input)
    i.zoom, i.jump, i.interact = 0, false, false
end
Sim.hold = hold

local function axisCode(v: number): number
    return if v == 0 then 0 elseif v == 127 then 1 elseif v == -127 then 2 else 3
end

local function wrap16(v: number): number
    return (v + 32768) % 65536 - 32768
end

local last = Sim.input()

-- Writes `inputs[from..to]` (ascending ticks) as one INPUT_BLOCK at byte `o`. Returns the offset
-- after it and the index of the first input that did not fit the block (too many, or a gap).
function Sim.putBlock(
    b: buffer,
    o: number,
    control: number,
    inputs: { Input },
    from: number,
    to: number
): (number, number)
    local n = math.clamp(to - from + 1, 0, Sim.MAX_INPUTS)
    for i = 1, n - 1 do
        local step = inputs[from + i].tick - inputs[from + i - 1].tick
        if step < 1 or step - 1 > Sim.MAX_GAP then
            n = i
            break
        end
    end
    writeu8(b, o, control + n)
    if n == 0 then
        return o + 1, from
    end
    writeu32(b, o + 1, inputs[from].tick % 4294967296)
    -- Bits are ORed into bytes this block has not used yet.
    buffer.fill(b, o + 5, 0, math.min(n * 13 + 1, buffer.len(b) - o - 5))
    local p = (o + 5) * 8
    Sim.copyInput(Sim.input(), last)
    last.tick = inputs[from].tick - 1
    for k = from, from + n - 1 do
        local i = inputs[k]
        local gap = i.tick - last.tick - 1
        local same = gap == 0
            and i.moveX == last.moveX
            and i.moveZ == last.moveZ
            and i.ascend == last.ascend
            and i.roll == last.roll
            and i.rollSens == last.rollSens
            and i.gear == last.gear
            and i.zoom == 0
            and not i.jump
            and not i.interact
            and i.boost == last.boost
            and i.shiftLock == last.shiftLock
            and i.noKrackle == last.noKrackle
        if same then
            writebits(b, p, 1, 1)
            p += 1
        else
            local x, z, a, r =
                axisCode(i.moveX), axisCode(i.moveZ), axisCode(i.ascend), axisCode(i.roll)
            local ext = i.zoom ~= 0 or i.rollSens ~= 0 or gap ~= 0
            local bits = x * 2
                + z * 8
                + a * 32
                + r * 128
                + (if i.jump then 512 else 0)
                + (if i.interact then 1024 else 0)
                + (if i.boost then 2048 else 0)
                + (if i.shiftLock then 4096 else 0)
                + (i.gear - 1) * 8192
                + (if i.noKrackle then 32768 else 0)
                + (if ext then 65536 else 0)
            writebits(b, p, 17, bits)
            p += 17
            if x == 3 then
                writebits(b, p, 8, i.moveX % 256)
                p += 8
            end
            if z == 3 then
                writebits(b, p, 8, i.moveZ % 256)
                p += 8
            end
            if a == 3 then
                writebits(b, p, 8, i.ascend % 256)
                p += 8
            end
            if r == 3 then
                writebits(b, p, 8, i.roll % 256)
                p += 8
            end
            if ext then
                writebits(b, p, 16, i.zoom % 256 + i.rollSens * 256 + gap * 2048)
                p += 16
            end
        end
        local dy, dp = wrap16(i.yaw - last.yaw), i.pitch - last.pitch
        if dy == 0 and dp == 0 then
            writebits(b, p, 2, 0)
            p += 2
        elseif dy >= -512 and dy < 512 and dp >= -512 and dp < 512 then
            writebits(b, p, 22, 1 + dy % 1024 * 4 + dp % 1024 * 4096)
            p += 22
        else
            writebits(b, p, 2, 2)
            writebits(b, p + 2, 32, i.yaw + i.pitch % 65536 * 65536)
            p += 34
        end
        Sim.copyInput(i, last)
    end
    return (p + 7) // 8, from + n
end

local AXES = { "moveX", "moveZ", "ascend", "roll" }

-- Reads one INPUT_BLOCK at byte `o`, calling `visit` with one reused Input per entry. Returns
-- the offset after it and the control bits. Errors on a broken block (call under pcall). Ticks
-- come out as the ones nearest to `near` (Wire.nearTick).
function Sim.readBlock(
    b: buffer,
    o: number,
    i: Input,
    visit: (Input) -> (),
    near: number?
): (number, number)
    local info = readu8(b, o)
    local n, control = info % 32, info - info % 32
    if n == 0 then
        return o + 1, control
    end
    Sim.copyInput(Sim.input(), i)
    local tick = readu32(b, o + 1)
    tick = (if near then Wire.nearTick(tick, near) else tick) - 1
    local p = (o + 5) * 8
    for _ = 1, n do
        hold(i)
        local gap = 0
        if readbits(b, p, 1) == 1 then
            p += 1
        else
            local bits = readbits(b, p, 17)
            p += 17
            i.jump = bit32.btest(bits, 512)
            i.interact = bit32.btest(bits, 1024)
            i.boost = bit32.btest(bits, 2048)
            i.shiftLock = bit32.btest(bits, 4096)
            i.gear = bit32.extract(bits, 13, 2) + 1
            i.noKrackle = bit32.btest(bits, 32768)
            for a, name in AXES do
                local code = bit32.extract(bits, a * 2 - 1, 2)
                local v = if code == 0 then 0 elseif code == 1 then 127 else -127
                if code == 3 then
                    v = math.max(signed(b, p, 8), -127)
                    p += 8
                end
                (i :: any)[name] = v
            end
            i.rollSens = 0
            if bit32.btest(bits, 65536) then
                i.zoom = signed(b, p, 8)
                i.rollSens = readbits(b, p + 8, 3)
                gap = readbits(b, p + 11, 5)
                p += 16
                assert(i.rollSens <= 5, "bad roll sensitivity")
            end
        end
        local look = readbits(b, p, 2)
        p += 2
        if look == 1 then
            i.yaw = (i.yaw + signed(b, p, 10)) % 65536
            i.pitch = wrap16(i.pitch + signed(b, p + 10, 10))
            p += 20
        elseif look == 2 then
            i.yaw = readbits(b, p, 16)
            i.pitch = signed(b, p + 16, 16)
            p += 32
        else
            assert(look == 0, "bad look code")
        end
        tick += 1 + gap
        i.tick = tick
        visit(i)
    end
    return (p + 7) // 8, control
end

-- 0x73 client packet with `inputs[from..to]`. Returns its length.
function Sim.putClientPacket(b: buffer, inputs: { Input }, from: number, to: number): number
    writeu8(b, 0, 0x73)
    writeu8(b, 1, Wire.VERSION)
    return (Sim.putBlock(b, 2, 0, inputs, from, to))
end

-- 0x70 header (version 4): the Roblox server's id as two u32 words, then u16 players.
function Sim.putInputsHeader(
    b: buffer,
    o: number,
    relayLo: number,
    relayHi: number,
    players: number
)
    writeu8(b, o, 0x70)
    writeu8(b, o + 1, 4)
    writeu32(b, o + 2, relayLo)
    writeu32(b, o + 6, relayHi)
    buffer.writeu16(b, o + 10, players)
    return o + 12
end

-- ── 0x71 SIM_SNAPSHOT ────────────────────────────────────────────────────────

-- A record is PARTS integers in groups of fields: { kind, parts, small, medium, full bits }.
local UNSIGNED, SIGNED, POSITION, ROTATION = 0, 1, 2, 3
local GROUPS = {
    { { UNSIGNED, 1, 0, 0, 16 } }, -- flags
    {
        { SIGNED, 3, 5, 10, 21 }, -- vel / 64
        { POSITION, 3, 4, 12, 32 }, -- pos / 1024 (/ 64 when FAR)
        { ROTATION, 4, 3, 6, 10 }, -- rot
        { ROTATION, 4, 5, 9, 15 }, -- cam_rot
    },
    {
        { UNSIGNED, 1, 2, 3, 5 }, -- air_ticks
        { UNSIGNED, 1, 2, 2, 3 }, -- ledge_ticks
        { UNSIGNED, 1, 2, 2, 3 }, -- miss_deck
        { UNSIGNED, 1, 0, 0, 2 }, -- phase
        { SIGNED, 1, 3, 5, 8 }, -- squash / 256
        { UNSIGNED, 1, 3, 5, 8 }, -- detach / 255
    },
    {
        { SIGNED, 1, 6, 10, 16 }, -- cam_pitch / 8192
        { UNSIGNED, 1, 6, 12, 16 }, -- cam_dist / 1024
        { UNSIGNED, 1, 6, 12, 16 }, -- cam_pull / 1024
    },
    {
        { UNSIGNED, 1, 3, 5, 8 }, -- speed_fx / 255
        { UNSIGNED, 1, 3, 5, 8 }, -- atmosphere / 255
        { UNSIGNED, 1, 3, 8, 19 }, -- escape_velocity / 32
        { UNSIGNED, 1, 3, 8, 16 }, -- gravity / 512
    },
    {
        { SIGNED, 3, 5, 10, 21 }, -- ship_vel / 64
        { POSITION, 3, 4, 12, 32 }, -- ship_pos / 1024
        { ROTATION, 4, 3, 6, 10 }, -- ship_rot (heading)
        { SIGNED, 1, 6, 10, 16 }, -- ship_pitch / 8192
        { SIGNED, 1, 6, 10, 16 }, -- ship_bank / 8192
        { SIGNED, 1, 6, 11, 16 }, -- ship_roll / 8192
        { SIGNED, 1, 6, 11, 16 }, -- ship_roll_rate / 4096
        { SIGNED, 1, 2, 5, 8 }, -- ship_roll_hold / 30
        { SIGNED, 1, 6, 11, 16 }, -- ship_climb / 8192
        { UNSIGNED, 1, 3, 5, 8 }, -- ship_thrust / 50
    },
}
local PARTS = 45
-- 1-based offsets of the fields inside a record.
local VEL, POS, ROT, CAM_ROT, AIR = 2, 5, 8, 12, 16
local SHIP_VEL, SHIP_ROT = 29, 35

-- Reads one coded field into `rec[at..]`; `base` holds what differences are taken from.
local function readField(
    b: buffer,
    p: number,
    field: { number },
    rec: { number },
    at: number
): number
    local kind, parts = field[1], field[2]
    local code = readbits(b, p, 2)
    p += 2
    if code == 0 then
        return p
    end
    local skip = if kind == ROTATION then 1 else 0
    if code == 3 then
        if skip == 1 then
            rec[at] = readbits(b, p, 2)
            p += 2
        end
        local full = field[5]
        for i = at + skip, at + parts - 1 do
            rec[i] = if kind == SIGNED or kind == POSITION
                then signed(b, p, full)
                else readbits(b, p, full)
            p += full
        end
        return p
    end
    local n = field[2 + code]
    for i = at + skip, at + parts - 1 do
        rec[i] += signed(b, p, n)
        p += n
    end
    return p
end
Sim.readField = readField

local function readRecord(b: buffer, p: number, rec: { number }): number
    if readbits(b, p, 1) == 1 then
        return p + 1
    end
    p += 1
    local at = 1
    for _, group in GROUPS do
        local changed = readbits(b, p, 1) == 1
        p += 1
        for _, field in group do
            if changed then
                if field[1] == POSITION then
                    -- Expected one tick on at this record's velocity (the field before it).
                    local scale = if bit32.btest(rec[1], Sim.FAR) then 1 else 16
                    for i = at, at + 2 do
                        rec[i] += (rec[i - 3] * scale + 15) // 30
                    end
                end
                p = readField(b, p, field, rec, at)
            end
            at += field[2]
        end
    end
    return p
end

local ST_MAX = math.sqrt(0.5)

-- Smallest-three rotation: `r[at]` the dropped component, then three of `bits` bits.
function Sim.rotation(r: { number }, at: number, bits: number): CFrame
    local top = 2 ^ bits - 1
    local big = r[at]
    local a = (r[at + 1] / top * 2 - 1) * ST_MAX
    local b = (r[at + 2] / top * 2 - 1) * ST_MAX
    local c = (r[at + 3] / top * 2 - 1) * ST_MAX
    local d = math.sqrt(math.max(0, 1 - a * a - b * b - c * c))
    if big == 0 then
        return CFrame.new(0, 0, 0, d, a, b, c)
    elseif big == 1 then
        return CFrame.new(0, 0, 0, a, d, b, c)
    elseif big == 2 then
        return CFrame.new(0, 0, 0, a, b, d, c)
    end
    return CFrame.new(0, 0, 0, a, b, c, d)
end

-- Writes a rotation as 2 + 3 x 10 bits at bit `p` (the form `Sim.rotation` reads).
function Sim.putRotation(b: buffer, p: number, cf: CFrame)
    local axis, angle = cf:ToAxisAngle()
    local s = math.sin(angle / 2)
    local x, y, z, w = axis.X * s, axis.Y * s, axis.Z * s, math.cos(angle / 2)
    local big, most = 0, math.abs(x)
    if math.abs(y) > most then
        big, most = 1, math.abs(y)
    end
    if math.abs(z) > most then
        big, most = 2, math.abs(z)
    end
    if math.abs(w) > most then
        big = 3
    end
    local top, i, j, k = w, x, y, z
    if big == 0 then
        top, i, j, k = x, y, z, w
    elseif big == 1 then
        top, i, j, k = y, x, z, w
    elseif big == 2 then
        top, i, j, k = z, x, y, w
    end
    local scale = (if top < 0 then -1 else 1) / ST_MAX * 0.5
    local function part(v: number): number
        return math.clamp(math.round((v * scale + 0.5) * 1023), 0, 1023)
    end
    writebits(b, p, 2, big)
    writebits(b, p + 2, 30, part(i) + part(j) * 1024 + part(k) * 1048576)
end

-- One player's reply: its header fields and the newest record. What the next simulation step reads
-- is also there as plain numbers, because an engine vector holds 32-bit floats only: position
-- x y z, velocity vx vy vz, look fx fy fz, frame up ux uy uz. `exact` says that a 0x72 of the same
-- tick filled them in.
export type Snapshot = {
    [string]: any,
}

local function view(s: Snapshot, look: Vector3, up: Vector3)
    s.fx, s.fy, s.fz = look.X, look.Y, look.Z
    s.ux, s.uy, s.uz = up.X, up.Y, up.Z
end

-- Puts the unrounded values of the 0x72 message kept in `b` over snapshot `s`, if both are of the
-- same tick (`tick`: its low 32 bits).
local function sharpen(b: buffer, tick: number, s: Snapshot)
    if readu8(b, 0) ~= 0x72 or readu32(b, 2) ~= tick then
        return
    end
    local flags, o = readu8(b, 6), 31
    s.exact = true
    s.x, s.y, s.z = readf64(b, 7), readf64(b, 15), readf64(b, 23)
    s.vx, s.vy, s.vz = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
    s.fx, s.fy, s.fz = readf64(b, o + 24), readf64(b, o + 32), readf64(b, o + 40)
    o += 48
    local ship = s.ship
    if bit32.btest(flags, 1) then
        ship.roll, ship.rollRate, ship.climb = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
        s.walkCam = buffer.readu16(b, o + 24) / 1024
        ship.x, ship.y, ship.z = s.x, s.y, s.z
        ship.vx, ship.vy, ship.vz = s.vx, s.vy, s.vz
        o += 26
    end
    if bit32.btest(flags, 2) then
        s.ux, s.uy, s.uz = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
        s.radX, s.radY, s.radZ = readf64(b, o + 24), readf64(b, o + 32), readf64(b, o + 40)
        o += 48
    end
    if bit32.btest(flags, 4) then
        ship.x, ship.y, ship.z = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
        ship.vx, ship.vy, ship.vz = 0, 0, 0
        o += 24
        if bit32.btest(flags, 8) then
            ship.vx, ship.vy, ship.vz = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
            o += 24
        end
    end
    if bit32.btest(flags, 16) then
        s.ballX, s.ballY, s.ballZ = readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
        s.ballVx, s.ballVy, s.ballVz = readf64(b, o + 24), readf64(b, o + 32), readf64(b, o + 40)
    end
end

function Sim.snapshot(): Snapshot
    return { record = table.create(PARTS, 0), ship = {} }
end

-- Fills `s` from a 0x71 message at byte `o`: the newest record is the state, earlier ones only
-- lead to it. Allocates nothing but the engine's own vectors and rotations. With `near` (any
-- recent tick) every tick comes out as a plain rising number; `ackInput` 0 stays "none". `state`
-- holds the last 0x72 that arrived for this player, from its first byte on.
function Sim.readSnapshot(b: buffer, o: number, s: Snapshot, near: number?, state: buffer?)
    local rec = s.record
    table.clear(rec)
    for i = 1, PARTS do
        rec[i] = 0
    end
    local serverTick, ack = readu32(b, o + 2), readu32(b, o + 6)
    local status, count = readu8(b, o + 10), readu8(b, o + 13)
    s.serverTick, s.epoch = serverTick, readu8(b, o + 11)
    s.status = status % 4
    s.shipSent = bit32.btest(status, 8)
    s.count = count
    s.tick = serverTick - readu8(b, o + 12)
    local newest = s.tick % 4294967296
    s.exact, s.walkCam, s.radX, s.ballX = false, nil, nil, nil
    o += 14
    s.firstMissed, s.resumeTick = nil, nil
    if bit32.btest(status, 4) then
        s.firstMissed, s.resumeTick = readu32(b, o), readu32(b, o + 4)
        o += 8
    end
    local p = o * 8
    for _ = 1, count do
        local code = readbits(b, p, 2)
        p += 2
        if code == 1 then
            ack += 1
        elseif code == 2 then
            ack += 2 + readbits(b, p, 8)
            p += 8
        elseif code == 3 then
            ack = readbits(b, p, 32)
            p += 32
        end
        p = readRecord(b, p, rec)
    end
    ack %= 4294967296
    s.ackInput = ack
    if near then
        local now = Wire.nearTick(serverTick, near)
        s.serverTick, s.tick = now, now - serverTick + s.tick
        if ack ~= 0 then
            s.ackInput = Wire.nearTick(ack, now)
        end
        if s.firstMissed then
            s.firstMissed = Wire.nearTick(s.firstMissed, now)
            s.resumeTick = if s.resumeTick == 0 then nil else Wire.nearTick(s.resumeTick, now)
        end
    end
    if count == 0 then
        return
    end
    local flags = rec[1]
    s.flags = flags
    s.gear = bit32.extract(flags, 12, 2) + 1
    local step = if bit32.btest(flags, Sim.FAR) then 1 / 64 else 1 / 1024
    s.step = step
    s.x, s.y, s.z = rec[POS] * step, rec[POS + 1] * step, rec[POS + 2] * step
    s.pos = Vector3.new(s.x, s.y, s.z)
    s.vx, s.vy, s.vz = rec[VEL] / 64, rec[VEL + 1] / 64, rec[VEL + 2] / 64
    s.vel = Vector3.new(s.vx, s.vy, s.vz)
    s.rot = Sim.rotation(rec, ROT, 10)
    s.camRot = Sim.rotation(rec, CAM_ROT, 15)
    view(s, s.camRot.LookVector, s.camRot.UpVector)
    s.airTicks, s.ledgeTicks, s.missDeck = rec[AIR], rec[AIR + 1], rec[AIR + 2]
    s.phase, s.squash, s.detach = rec[AIR + 3], rec[AIR + 4] / 256, rec[AIR + 5] / 255
    s.camPitch, s.camDist = rec[22] / 8192, rec[23] / 1024
    s.camAllowed = s.camDist - rec[24] / 1024
    s.speedFx, s.atmosphere = rec[25] / 255, rec[26] / 255
    s.escapeVelocity, s.gravity = rec[27] / 32, rec[28] / 512
    s.speed = s.vel.Magnitude
    if s.shipSent and bit32.btest(flags, Sim.HAS_SHIP) then
        local ship = s.ship
        local piloted = bit32.btest(flags, Sim.ON_SHIP)
        -- While piloting the ship is where the player is, so it is not sent twice.
        local v = if piloted then VEL else SHIP_VEL
        ship.x, ship.y, ship.z = rec[v + 3] * step, rec[v + 4] * step, rec[v + 5] * step
        ship.vx, ship.vy, ship.vz = rec[v] / 64, rec[v + 1] / 64, rec[v + 2] / 64
        ship.pos = Vector3.new(ship.x, ship.y, ship.z)
        ship.vel = Vector3.new(ship.vx, ship.vy, ship.vz)
        ship.heading = Sim.rotation(rec, SHIP_ROT, 10)
        ship.pitch, ship.bank, ship.roll = rec[39] / 8192, rec[40] / 8192, rec[41] / 8192
        ship.rollRate, ship.rollHold = rec[42] / 4096, rec[43] / 30
        ship.climb, ship.thrust = rec[44] / 8192, rec[45] / 50
    end
    if state then
        sharpen(state, newest, s)
    end
end

return Sim
