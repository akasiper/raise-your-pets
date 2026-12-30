-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Base90.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Base90 text armour (ANC-304 alphabet), the inverse of Lumina codec/base90.rs.
-- Only for string transports (HttpService JSON, DataStore); binary paths send LFC1 raw.
--
-- Every 4 bytes <-> 5 characters (90^5 > 2^32); a 1/2/3-byte tail <-> 2/3/4 characters.
-- 25% overhead versus Base64's 33%, leading zero bytes survive, and decoding is linear.
-- The ANC-304 string lists 91 characters but base-90 maths never reaches the trailing
-- "~", so the alphabet is its first 90.

local ALPHABET =
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+,-./:;<=>?@[]^_`{|}"

local readu8 = buffer.readu8
local writeu8 = buffer.writeu8
local sbyte = string.byte

local DIGIT = table.create(256, -1)
local CHARS = table.create(90, "")
for i = 1, 90 do
    DIGIT[sbyte(ALPHABET, i) + 1] = i - 1
    CHARS[i] = string.sub(ALPHABET, i, i)
end

local Base90 = {}
Base90.ALPHABET = ALPHABET

function Base90.encode(data: buffer): string
    local n = buffer.len(data)
    local parts = table.create(n // 4 * 5 + 4, "")
    local k = 0
    local i = 0
    while i < n do
        local take = math.min(4, n - i)
        local v = 0
        for j = 0, take - 1 do
            v = v * 256 + readu8(data, i + j)
        end
        local digits = take + 1
        local start = k
        for d = digits, 1, -1 do
            parts[start + d] = CHARS[v % 90 + 1]
            v = v // 90
        end
        k += digits
        i += take
    end
    return table.concat(parts, "", 1, k)
end

function Base90.decode(text: string): buffer
    local n = #text
    local tail = n % 5
    if tail == 1 then
        error(`base90: invalid length {n}`)
    end
    local out = buffer.create(n // 5 * 4 + (if tail > 0 then tail - 1 else 0))
    local o = 0
    local i = 1
    while i <= n do
        local chars = math.min(5, n - i + 1)
        local v = 0
        for j = 0, chars - 1 do
            local d = DIGIT[sbyte(text, i + j) + 1]
            if d < 0 then
                error(`base90: invalid char {string.sub(text, i + j, i + j)} at {i + j - 1}`)
            end
            v = v * 90 + d
        end
        local bytes = chars - 1
        if v >= 256 ^ bytes then
            error(`base90: overflow at {i - 1}`)
        end
        for b = bytes - 1, 0, -1 do
            writeu8(out, o + b, v % 256)
            v = v // 256
        end
        o += bytes
        i += chars
    end
    return out
end

return Base90
