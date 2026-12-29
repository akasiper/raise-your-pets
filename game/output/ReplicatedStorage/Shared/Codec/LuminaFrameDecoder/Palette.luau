-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Palette.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Palette profile decoder (Lumina QuantizeTo256Colors / FindNearestPaletteColor, ANC-293/294).
-- Body: `[u16 LE count][count × RGBA][u8 bits per index][indices packed MSB-first]`.
-- A 256-colour frame arrives as 8-bit indices instead of 32-bit pixels.

local readu8 = buffer.readu8
local readu16 = buffer.readu16
local readu32 = buffer.readu32
local writeu32 = buffer.writeu32

local Palette = {}

function Palette.decode(src: buffer, offset: number, len: number, w: number, h: number): buffer
    local n = w * h
    if len < 3 then
        error("palette: truncated")
    end
    local count = readu16(src, offset)
    if count == 0 or count > 256 or len < 3 + count * 4 then
        error("palette: bad palette")
    end
    local colors = table.create(count, 0)
    for i = 0, count - 1 do
        colors[i + 1] = readu32(src, offset + 2 + i * 4)
    end
    local bits = readu8(src, offset + 2 + count * 4)
    if bits ~= 1 and bits ~= 2 and bits ~= 4 and bits ~= 8 then
        error("palette: bad index width")
    end
    local per = 8 // bits
    local p = offset + 3 + count * 4
    if len - (p - offset) < (n + per - 1) // per then
        error("palette: truncated indices")
    end
    local out = buffer.create(n * 4)
    if bits == 8 then
        for i = 0, n - 1 do
            local k = readu8(src, p + i)
            if k >= count then
                error("palette: index out of range")
            end
            writeu32(out, i * 4, colors[k + 1])
        end
    else
        local mask = 2 ^ bits - 1
        for i = 0, n - 1 do
            local byte = readu8(src, p + i // per)
            local shift = 8 - bits * (i % per + 1)
            local k = (byte // 2 ^ shift) % (mask + 1)
            if k >= count then
                error("palette: index out of range")
            end
            writeu32(out, i * 4, colors[k + 1])
        end
    end
    return out
end

return Palette
