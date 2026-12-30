-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Wire.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!native
--!optimize 2
--# selene: allow(incorrect_standard_library_use) -- buffer.readbits is newer than selene's Roblox std
-- Shared pieces of the Lens stream wire format, version 2 (Lumina WebAssembly/Rust/docs/
-- wire-v2.md): little-endian, so Luau's `buffer` reads it natively, bit fields LSB-first
-- (`buffer.readbits`), message lengths, user ids, and base64 for HttpService bodies.

local readu8, writeu8 = buffer.readu8, buffer.writeu8
local readu16, writeu16 = buffer.readu16, buffer.writeu16
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local readbits, writebits = buffer.readbits, buffer.writebits

local Wire = {}

Wire.VERSION = 2

function Wire.slice(b: buffer, o: number, len: number): buffer
    local out = buffer.create(len)
    buffer.copy(out, 0, b, o, len)
    return out
end

-- A buffer of at least `size` bytes: `b` itself while it is large enough, else a doubled one
-- holding the same bytes.
function Wire.room(b: buffer, size: number): buffer
    local have = buffer.len(b)
    if have >= size then
        return b
    end
    local out = buffer.create(math.max(size, have * 2))
    buffer.copy(out, 0, b)
    return out
end

-- LEN: u16, or 0xFFFF and the length as u32. Returns the length and the offset after it.
function Wire.len(b: buffer, o: number): (number, number)
    local n = readu16(b, o)
    if n == 65535 then
        return readu32(b, o + 2), o + 6
    end
    return n, o + 2
end

function Wire.putLen(b: buffer, o: number, n: number): number
    if n < 65535 then
        writeu16(b, o, n)
        return o + 2
    end
    writeu16(b, o, 65535)
    writeu32(b, o + 2, n)
    return o + 6
end

-- Roblox user ids are u64 on the wire, always below 2^53, so a Luau number holds them exactly.
function Wire.userId(b: buffer, o: number): number
    return readu32(b, o) + readu32(b, o + 4) * 4294967296
end

function Wire.putUserId(b: buffer, o: number, id: number)
    writeu32(b, o, id % 4294967296)
    writeu32(b, o + 4, id // 4294967296)
end

-- Ticks travel as the low 32 bits of a counter that wraps in 2030. In Luau they stay plain rising
-- numbers: this gives the one nearest to `near` with these low bits.
function Wire.nearTick(low: number, near: number): number
    return near + (low - near + 2147483648) % 4294967296 - 2147483648
end

-- Two's complement value of `n` bits at bit `p`.
function Wire.signed(b: buffer, p: number, n: number): number
    local v = readbits(b, p, n)
    return if v >= 2 ^ (n - 1) then v - 2 ^ n else v
end

-- Exp-Golomb of order `k` at bit `p`: m one-bits, a zero, then k + m low bits.
function Wire.eg(b: buffer, p: number, k: number): (number, number)
    local top = k
    while readbits(b, p, 1) == 1 do
        p += 1
        top += 1
        assert(top <= 32, "bad exp-golomb code")
    end
    p += 1
    local rest = if top > 0 then readbits(b, p, top) else 0
    return 2 ^ top + rest - 2 ^ k, p + top
end

function Wire.putEg(b: buffer, p: number, v: number, k: number): number
    local w, top = v + 2 ^ k, k
    while w >= 2 ^ (top + 1) do
        top += 1
        writebits(b, p, 1, 1)
        p += 1
    end
    writebits(b, p, 1, 0)
    p += 1
    if top > 0 then
        writebits(b, p, top, w - 2 ^ top)
    end
    return p + top
end

function Wire.zigzag(v: number): number
    return if v >= 0 then v * 2 else -v * 2 - 1
end

function Wire.unzigzag(v: number): number
    return if v % 2 == 0 then v // 2 else -(v + 1) // 2
end

-- Octahedral unit vector from two components in 0..maxq.
function Wire.oct(qu: number, qv: number, maxq: number): (number, number, number)
    local u, v = qu / maxq * 2 - 1, qv / maxq * 2 - 1
    local z = 1 - math.abs(u) - math.abs(v)
    local x, y = u, v
    if z < 0 then
        x = (1 - math.abs(v)) * (if u >= 0 then 1 else -1)
        y = (1 - math.abs(u)) * (if v >= 0 then 1 else -1)
    end
    local l = math.sqrt(x * x + y * y + z * z)
    return x / l, y / l, z / l
end

-- Unit vector to two u8 octahedral components.
function Wire.toOct(x: number, y: number, z: number): (number, number)
    local l1 = math.abs(x) + math.abs(y) + math.abs(z)
    local u, v = 0, 0
    if l1 > 0 then
        u, v = x / l1, y / l1
    end
    if z < 0 then
        u, v =
            (1 - math.abs(v)) * (if u >= 0 then 1 else -1),
            (1 - math.abs(u)) * (if v >= 0 then 1 else -1)
    end
    return math.round(math.clamp(u * 0.5 + 0.5, 0, 1) * 255),
        math.round(math.clamp(v * 0.5 + 0.5, 0, 1) * 255)
end

-- Base64 through lookup tables: two characters per 12 bits out, four shifted tables in.
local ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local PAIRS = buffer.create(4096 * 2)
local BAD = 0x1000000
local DEC = buffer.create(256 * 4 * 4)
for i = 0, 4095 do
    writeu8(PAIRS, i * 2, (string.byte(ALPHABET, i // 64 + 1)))
    writeu8(PAIRS, i * 2 + 1, (string.byte(ALPHABET, i % 64 + 1)))
end
for i = 0, 1023 do
    writeu32(DEC, i * 4, BAD)
end
for i = 0, 63 do
    local c = string.byte(ALPHABET, i + 1)
    for j = 0, 3 do
        writeu32(DEC, (j * 256 + c) * 4, i * 64 ^ (3 - j))
    end
end

-- Characters written into `out` for the first `n` bytes of `b` (`out` holds 4 per 3 bytes).
function Wire.base64Into(b: buffer, n: number, out: buffer): number
    local o = 0
    for i = 0, n - 3, 3 do
        local v = readu8(b, i) * 65536 + readu8(b, i + 1) * 256 + readu8(b, i + 2)
        writeu16(out, o, readu16(PAIRS, v // 4096 * 2))
        writeu16(out, o + 2, readu16(PAIRS, v % 4096 * 2))
        o += 4
    end
    local left = n % 3
    if left > 0 then
        local i = n - left
        local v = readu8(b, i) * 65536 + (if left == 2 then readu8(b, i + 1) * 256 else 0)
        writeu16(out, o, readu16(PAIRS, v // 4096 * 2))
        writeu16(out, o + 2, readu16(PAIRS, v % 4096 * 2))
        writeu8(out, o + 3, 61)
        if left == 1 then
            writeu8(out, o + 2, 61)
        end
        o += 4
    end
    return o
end

function Wire.base64Decode(s: string): buffer?
    local src = buffer.fromstring(s)
    local n = buffer.len(src)
    while n > 0 and readu8(src, n - 1) <= 32 do
        n -= 1
    end
    if n % 4 ~= 0 then
        return nil
    end
    local pad = 0
    if n > 0 and readu8(src, n - 1) == 61 then
        pad = if readu8(src, n - 2) == 61 then 2 else 1
    end
    local size = n // 4 * 3 - pad
    local out = buffer.create(size)
    local o = 0
    local whole = if pad > 0 then n - 4 else n
    for i = 0, whole - 4, 4 do
        local v = readu32(DEC, readu8(src, i) * 4)
            + readu32(DEC, readu8(src, i + 1) * 4 + 1024)
            + readu32(DEC, readu8(src, i + 2) * 4 + 2048)
            + readu32(DEC, readu8(src, i + 3) * 4 + 3072)
        if v >= BAD then
            return nil
        end
        writeu8(out, o, v // 65536)
        writeu8(out, o + 1, v // 256)
        writeu8(out, o + 2, v)
        o += 3
    end
    if pad > 0 then
        local v = readu32(DEC, readu8(src, whole) * 4)
            + readu32(DEC, readu8(src, whole + 1) * 4 + 1024)
            + (if pad == 1 then readu32(DEC, readu8(src, whole + 2) * 4 + 2048) else 0)
        if v >= BAD then
            return nil
        end
        writeu8(out, o, v // 65536)
        if pad == 1 then
            writeu8(out, o + 1, v // 256)
        end
    end
    return out
end

return Wire
