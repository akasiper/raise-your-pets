-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Crc32.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320), identical to Lumina codec/crc32.rs.
-- Every LFC1 frame header carries the CRC of the decoded RGBA8 frame; a mismatch means the
-- frame is dropped instead of shown.

local band = bit32.band
local bxor = bit32.bxor
local rshift = bit32.rshift
local readu8 = buffer.readu8

local TABLE = table.create(256, 0)
for n = 0, 255 do
    local c = n
    for _ = 1, 8 do
        if band(c, 1) ~= 0 then
            c = bxor(0xEDB88320, rshift(c, 1))
        else
            c = rshift(c, 1)
        end
    end
    TABLE[n + 1] = c
end

local Crc32 = {}

function Crc32.buffer(buf: buffer, offset: number?, len: number?): number
    local o = offset or 0
    local n = len or (buffer.len(buf) - o)
    local c = 0xFFFFFFFF
    for i = o, o + n - 1 do
        c = bxor(TABLE[band(bxor(c, readu8(buf, i)), 0xFF) + 1], rshift(c, 8))
    end
    return bxor(c, 0xFFFFFFFF)
end

return Crc32
