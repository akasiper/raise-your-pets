-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/PngFilter.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- PNG scanline unfilter (None / Sub / Up / Average / Paeth), 4 bytes per pixel.
-- Each row is `[filter type u8][filtered bytes]` (Lumina codec/filter.rs).

local readu8 = buffer.readu8
local writeu8 = buffer.writeu8

local PngFilter = {}

function PngFilter.decode(src: buffer, offset: number, len: number, w: number, h: number): buffer
    local stride = w * 4
    if len ~= (stride + 1) * h then
        error("png-filter: size mismatch")
    end
    local out = buffer.create(stride * h)
    for y = 0, h - 1 do
        local rowIn = offset + y * (stride + 1)
        local kind = readu8(src, rowIn)
        local rowOut = y * stride
        local prevRow = rowOut - stride
        rowIn += 1
        if kind == 0 then
            buffer.copy(out, rowOut, src, rowIn, stride)
        elseif kind == 1 then
            for i = 0, stride - 1 do
                local left = if i >= 4 then readu8(out, rowOut + i - 4) else 0
                writeu8(out, rowOut + i, (readu8(src, rowIn + i) + left) % 256)
            end
        elseif kind == 2 then
            for i = 0, stride - 1 do
                local up = if y > 0 then readu8(out, prevRow + i) else 0
                writeu8(out, rowOut + i, (readu8(src, rowIn + i) + up) % 256)
            end
        elseif kind == 3 then
            for i = 0, stride - 1 do
                local left = if i >= 4 then readu8(out, rowOut + i - 4) else 0
                local up = if y > 0 then readu8(out, prevRow + i) else 0
                writeu8(out, rowOut + i, (readu8(src, rowIn + i) + (left + up) // 2) % 256)
            end
        elseif kind == 4 then
            for i = 0, stride - 1 do
                local a = if i >= 4 then readu8(out, rowOut + i - 4) else 0
                local b = if y > 0 then readu8(out, prevRow + i) else 0
                local c = if i >= 4 and y > 0 then readu8(out, prevRow + i - 4) else 0
                local pv = a + b - c
                local pa = math.abs(pv - a)
                local pb = math.abs(pv - b)
                local pc = math.abs(pv - c)
                local pred = if pa <= pb and pa <= pc then a elseif pb <= pc then b else c
                writeu8(out, rowOut + i, (readu8(src, rowIn + i) + pred) % 256)
            end
        else
            error("png-filter: bad filter type")
        end
    end
    return out
end

return PngFilter
