-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Rans.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Pure ANS binary decompress (ANC-296), the inverse of Lumina codec/rans.rs (ANC-295).
--
-- Wire: u32 LE original length | u8 symbol count - 1 | n × (u8 symbol, u16 LE freq) with
-- freqs summing to 4096 | u32 BE initial state | renormalisation bytes.
-- The state stays in [2^23, 2^31), so plain number arithmetic is exact.

local readu8 = buffer.readu8
local readu16 = buffer.readu16
local readu32 = buffer.readu32
local writeu8 = buffer.writeu8

local SCALE = 4096
local STATE_LOW = 8388608

local Rans = {}

function Rans.decode(src: buffer, offset: number, len: number, maxOut: number): buffer
    if len < 4 then
        error("rans: truncated")
    end
    local n = readu32(src, offset)
    if n == 0 then
        return buffer.create(0)
    end
    if n > maxOut then
        error("rans: output too large")
    end
    local stop = offset + len
    local p = offset + 4
    if p >= stop then
        error("rans: truncated")
    end
    local count = readu8(src, p) + 1
    p += 1
    local freq = table.create(256, 0)
    for _ = 1, count do
        if p + 3 > stop then
            error("rans: truncated table")
        end
        local s = readu8(src, p)
        local f = readu16(src, p + 1)
        if f == 0 or freq[s + 1] ~= 0 then
            error("rans: bad table")
        end
        freq[s + 1] = f
        p += 3
    end
    local cum = table.create(256, 0)
    local slot = buffer.create(SCALE)
    local total = 0
    for s = 0, 255 do
        local f = freq[s + 1]
        cum[s + 1] = total
        if f > 0 then
            if total + f > SCALE then
                error("rans: bad table")
            end
            buffer.fill(slot, total, s, f)
            total += f
        end
    end
    if total ~= SCALE then
        error("rans: bad table")
    end
    if p + 4 > stop then
        error("rans: truncated state")
    end
    local x = readu8(src, p) * 16777216
        + readu8(src, p + 1) * 65536
        + readu8(src, p + 2) * 256
        + readu8(src, p + 3)
    p += 4
    local out = buffer.create(n)
    for i = 0, n - 1 do
        local m = x % SCALE
        local s = readu8(slot, m)
        writeu8(out, i, s)
        x = freq[s + 1] * (x // SCALE) + m - cum[s + 1]
        while x < STATE_LOW do
            if p >= stop then
                error("rans: truncated stream")
            end
            x = x * 256 + readu8(src, p)
            p += 1
        end
    end
    if x ~= STATE_LOW then
        error("rans: corrupt stream")
    end
    return out
end

return Rans
