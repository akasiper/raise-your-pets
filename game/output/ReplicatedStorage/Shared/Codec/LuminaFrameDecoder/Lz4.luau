-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Lz4.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LZ4 block decoder (public LZ4 block format) with Lumina's stage framing:
-- `[u32 LE decoded length][LZ4 block]` (Lumina codec/lz4.rs).

local readu8 = buffer.readu8
local readu16 = buffer.readu16
local readu32 = buffer.readu32
local writeu8 = buffer.writeu8
local copy = buffer.copy

local Lz4 = {}

function Lz4.decodeBlock(src: buffer, p: number, stop: number, outLen: number): buffer
    local out = buffer.create(outLen)
    local o = 0
    while true do
        if p >= stop then
            error("lz4: truncated")
        end
        local token = readu8(src, p)
        p += 1
        local lit = token // 16
        if lit == 15 then
            repeat
                if p >= stop then
                    error("lz4: truncated")
                end
                local b = readu8(src, p)
                p += 1
                lit += b
            until b ~= 255
        end
        if p + lit > stop or o + lit > outLen then
            error("lz4: literal overrun")
        end
        if lit > 0 then
            copy(out, o, src, p, lit)
            o += lit
            p += lit
        end
        if p == stop then
            break
        end
        if p + 2 > stop then
            error("lz4: truncated offset")
        end
        local offset = readu16(src, p)
        p += 2
        if offset == 0 or offset > o then
            error("lz4: bad offset")
        end
        local ml = token % 16
        if ml == 15 then
            repeat
                if p >= stop then
                    error("lz4: truncated")
                end
                local b = readu8(src, p)
                p += 1
                ml += b
            until b ~= 255
        end
        ml += 4
        if o + ml > outLen then
            error("lz4: match overrun")
        end
        local from = o - offset
        if offset >= ml then
            copy(out, o, out, from, ml)
        else
            for k = 0, ml - 1 do
                writeu8(out, o + k, readu8(out, from + k))
            end
        end
        o += ml
    end
    if o ~= outLen then
        error("lz4: length mismatch")
    end
    return out
end

function Lz4.decode(src: buffer, offset: number, len: number, maxOut: number): buffer
    if len < 5 then
        error("lz4: truncated")
    end
    local n = readu32(src, offset)
    if n > maxOut then
        error("lz4: output too large")
    end
    return Lz4.decodeBlock(src, offset + 4, offset + len, n)
end

return Lz4
