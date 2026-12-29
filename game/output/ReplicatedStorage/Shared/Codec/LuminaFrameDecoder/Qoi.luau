-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Qoi.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- QOI lossless decoder (qoiformat.org spec), RGBA8 out.

local readu8 = buffer.readu8
local writeu8 = buffer.writeu8

local Qoi = {}

local function be32(src: buffer, p: number): number
    return readu8(src, p) * 16777216
        + readu8(src, p + 1) * 65536
        + readu8(src, p + 2) * 256
        + readu8(src, p + 3)
end

function Qoi.decode(src: buffer, offset: number, len: number, w: number, h: number): buffer
    if len < 22 or buffer.readstring(src, offset, 4) ~= "qoif" then
        error("qoi: bad header")
    end
    if be32(src, offset + 4) ~= w or be32(src, offset + 8) ~= h then
        error("qoi: size mismatch")
    end
    local n = w * h
    local out = buffer.create(n * 4)
    local idx = buffer.create(256)
    local r, g, b, a = 0, 0, 0, 255
    local p = offset + 14
    local stop = offset + len - 8
    local run = 0
    for i = 0, n - 1 do
        if run > 0 then
            run -= 1
        else
            if p >= stop then
                error("qoi: truncated")
            end
            local b1 = readu8(src, p)
            p += 1
            if b1 == 0xFE then
                r = readu8(src, p)
                g = readu8(src, p + 1)
                b = readu8(src, p + 2)
                p += 3
            elseif b1 == 0xFF then
                r = readu8(src, p)
                g = readu8(src, p + 1)
                b = readu8(src, p + 2)
                a = readu8(src, p + 3)
                p += 4
            else
                local tag = b1 // 64
                if tag == 0 then
                    local k = b1 * 4
                    r = readu8(idx, k)
                    g = readu8(idx, k + 1)
                    b = readu8(idx, k + 2)
                    a = readu8(idx, k + 3)
                elseif tag == 1 then
                    r = (r + (b1 // 16) % 4 - 2) % 256
                    g = (g + (b1 // 4) % 4 - 2) % 256
                    b = (b + b1 % 4 - 2) % 256
                elseif tag == 2 then
                    local b2 = readu8(src, p)
                    p += 1
                    local vg = b1 % 64 - 32
                    r = (r + vg - 8 + b2 // 16) % 256
                    g = (g + vg) % 256
                    b = (b + vg - 8 + b2 % 16) % 256
                else
                    run = b1 % 64
                end
            end
            local k = ((r * 3 + g * 5 + b * 7 + a * 11) % 64) * 4
            writeu8(idx, k, r)
            writeu8(idx, k + 1, g)
            writeu8(idx, k + 2, b)
            writeu8(idx, k + 3, a)
        end
        local o = i * 4
        writeu8(out, o, r)
        writeu8(out, o + 1, g)
        writeu8(out, o + 2, b)
        writeu8(out, o + 3, a)
    end
    return out
end

return Qoi
