-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Ring.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Ring: the last `size` predicted steps (input tick, input, state after it) in
-- buffers allocated once. Slot = tick % size, so storing, finding and dropping a step never
-- allocates, however long the session runs.

local Motion = require(script.Parent.Motion)

local FIELDS, FLAGS = Motion.FIELDS, Motion.FLAGS
local STATE = #FIELDS * 8 + 4
-- `px`, with `py` and `pz` right behind it.
local PLACE = (table.find(FIELDS, "px") :: number - 1) * 8
local INPUT = 16
local NONE = -1

local readf64, writef64 = buffer.readf64, buffer.writef64
local readu32, writeu32 = buffer.readu32, buffer.writeu32

-- One client input in wire units: axes -127..127, zoom in 1/8 m, yaw in 1/65536 turns, pitch in
-- 1/8192 rad. Predicting from these, not from the raw keys, is what keeps both sides equal.
export type Input = {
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

local Ring = {}

function Ring.new(size: number): any
    local ring = {
        size = size,
        ticks = buffer.create(size * 8),
        states = buffer.create(size * STATE),
        inputs = buffer.create(size * INPUT),
    }
    Ring.clear(ring)
    return ring
end

function Ring.blankInput(): Input
    return {
        moveX = 0,
        moveZ = 0,
        ascend = 0,
        roll = 0,
        rollSens = 1,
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

function Ring.clear(ring: any)
    for slot = 0, ring.size - 1 do
        writef64(ring.ticks, slot * 8, NONE)
    end
end

function Ring.has(ring: any, tick: number): boolean
    return readf64(ring.ticks, tick % ring.size * 8) == tick
end

function Ring.drop(ring: any, tick: number)
    if Ring.has(ring, tick) then
        writef64(ring.ticks, tick % ring.size * 8, NONE)
    end
end

function Ring.saveState(ring: any, tick: number, s: any)
    local slot = tick % ring.size
    local b, o = ring.states, slot * STATE
    for _, name in FIELDS do
        writef64(b, o, s[name])
        o += 8
    end
    local bits = 0
    for i, name in FLAGS do
        if s[name] then
            bits += 2 ^ (i - 1)
        end
    end
    writeu32(b, o, bits)
    writef64(ring.ticks, slot * 8, tick)
end

-- Fills `s` with the state stored for `tick`; false when the ring no longer holds it.
function Ring.loadState(ring: any, tick: number, s: any): boolean
    local slot = tick % ring.size
    if readf64(ring.ticks, slot * 8) ~= tick then
        return false
    end
    local b, o = ring.states, slot * STATE
    for _, name in FIELDS do
        s[name] = readf64(b, o)
        o += 8
    end
    local bits = readu32(b, o)
    for i, name in FLAGS do
        s[name] = bit32.extract(bits, i - 1) == 1
    end
    return true
end

-- Where the player was in the state stored for `tick`; nil when the ring no longer holds it.
function Ring.place(ring: any, tick: number): (number?, number, number)
    local slot = tick % ring.size
    if readf64(ring.ticks, slot * 8) ~= tick then
        return nil, 0, 0
    end
    local b, o = ring.states, slot * STATE + PLACE
    return readf64(b, o), readf64(b, o + 8), readf64(b, o + 16)
end

-- Whether `s` is exactly the state stored for `tick`.
function Ring.isState(ring: any, tick: number, s: any): boolean
    local slot = tick % ring.size
    if readf64(ring.ticks, slot * 8) ~= tick then
        return false
    end
    local b, o = ring.states, slot * STATE
    for _, name in FIELDS do
        if readf64(b, o) ~= s[name] then
            return false
        end
        o += 8
    end
    local bits = readu32(b, o)
    for i, name in FLAGS do
        if (bit32.extract(bits, i - 1) == 1) ~= s[name] then
            return false
        end
    end
    return true
end

function Ring.saveInput(ring: any, tick: number, i: Input)
    local b, o = ring.inputs, tick % ring.size * INPUT
    buffer.writei8(b, o, i.moveX)
    buffer.writei8(b, o + 1, i.moveZ)
    buffer.writei8(b, o + 2, i.ascend)
    buffer.writei8(b, o + 3, i.roll)
    buffer.writeu8(b, o + 4, i.rollSens)
    buffer.writeu8(b, o + 5, i.gear)
    buffer.writei8(b, o + 6, i.zoom)
    buffer.writeu8(
        b,
        o + 7,
        (if i.jump then 1 else 0)
            + (if i.interact then 2 else 0)
            + (if i.boost then 4 else 0)
            + (if i.shiftLock then 8 else 0)
            + (if i.noKrackle then 16 else 0)
    )
    buffer.writeu16(b, o + 8, i.yaw)
    buffer.writei16(b, o + 10, i.pitch)
end

function Ring.loadInput(ring: any, tick: number, i: Input): boolean
    if not Ring.has(ring, tick) then
        return false
    end
    local b, o = ring.inputs, tick % ring.size * INPUT
    i.moveX = buffer.readi8(b, o)
    i.moveZ = buffer.readi8(b, o + 1)
    i.ascend = buffer.readi8(b, o + 2)
    i.roll = buffer.readi8(b, o + 3)
    i.rollSens = buffer.readu8(b, o + 4)
    i.gear = buffer.readu8(b, o + 5)
    i.zoom = buffer.readi8(b, o + 6)
    local bits = buffer.readu8(b, o + 7)
    i.jump = bit32.btest(bits, 1)
    i.interact = bit32.btest(bits, 2)
    i.boost = bit32.btest(bits, 4)
    i.shiftLock = bit32.btest(bits, 8)
    i.noKrackle = bit32.btest(bits, 16)
    i.yaw = buffer.readu16(b, o + 8)
    i.pitch = buffer.readi16(b, o + 10)
    return true
end

function Ring.copyState(from: any, to: any)
    for _, name in FIELDS do
        to[name] = from[name]
    end
    for _, name in FLAGS do
        to[name] = from[name]
    end
end

return Ring
