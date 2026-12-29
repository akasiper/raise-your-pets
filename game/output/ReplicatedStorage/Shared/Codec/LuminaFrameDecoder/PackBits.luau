-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/PackBits.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- PackBits RLE (ANC-67) with Lumina's stage framing `[u32 LE decoded length][packbits]`.
-- Header byte n: 0..127 => n + 1 literal bytes, 129..255 => next byte repeated 257 - n times.

local readu8 = buffer.readu8
local readu32 = buffer.readu32

local PackBits = {}

function PackBits.decode(src: buffer, offset: number, len: number, maxOut: number): buffer
    if len < 4 then
        error("packbits: truncated")
    end
    local n = readu32(src, offset)
    if n > maxOut then
        error("packbits: output too large")
    end
    local out = buffer.create(n)
    local p = offset + 4
    local stop = offset + len
    local o = 0
    while p < stop and o < n do
        local h = readu8(src, p)
        p += 1
        if h < 128 then
            local count = h + 1
            if p + count > stop or o + count > n then
                error("packbits: overrun")
            end
            buffer.copy(out, o, src, p, count)
            p += count
            o += count
        elseif h > 128 then
            local count = 257 - h
            if p >= stop or o + count > n then
                error("packbits: overrun")
            end
            buffer.fill(out, o, readu8(src, p), count)
            p += 1
            o += count
        end
    end
    if o ~= n then
        error("packbits: length mismatch")
    end
    return out
end

return PackBits
