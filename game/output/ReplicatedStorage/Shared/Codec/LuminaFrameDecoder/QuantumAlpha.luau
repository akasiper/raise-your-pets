-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/QuantumAlpha.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Quantum Alpha decompress (ANC-290), inverse of Lumina codec/quantum_alpha.rs (ANC-289).
-- Header `"QA" u16 w, u16 h, u8 mode`; modes AlphaOnly 0, RGBA 1, RGB_Delta 2; bit 7 = stored.
-- Planar channels, `[run u8][delta i8]` pairs, wrapping u8 accumulation; channels a mode
-- does not carry decode to 255.

local readu8 = buffer.readu8
local readu16 = buffer.readu16
local writeu8 = buffer.writeu8

local CHANNELS = {
    [0] = { 3 },
    [1] = { 0, 1, 2, 3 },
    [2] = { 0, 1, 2 },
}

local QuantumAlpha = {}

function QuantumAlpha.decode(src: buffer, offset: number, len: number, w: number, h: number): buffer
    if len < 7 or buffer.readstring(src, offset, 2) ~= "QA" then
        error("quantum-alpha: bad header")
    end
    if readu16(src, offset + 2) ~= w or readu16(src, offset + 4) ~= h then
        error("quantum-alpha: size mismatch")
    end
    local modeByte = readu8(src, offset + 6)
    local stored = modeByte >= 128
    local chans = CHANNELS[modeByte % 128]
    if not chans then
        error("quantum-alpha: bad mode")
    end
    local n = w * h
    local total = n * #chans
    local out = buffer.create(n * 4)
    buffer.fill(out, 0, 255)
    local p = offset + 7
    local stop = offset + len

    local function place(k: number, v: number)
        local plane = k // n
        writeu8(out, (k - plane * n) * 4 + chans[plane + 1], v)
    end

    if stored then
        if stop - p ~= total then
            error("quantum-alpha: stored size mismatch")
        end
        for k = 0, total - 1 do
            place(k, readu8(src, p + k))
        end
        return out
    end

    local k = 0
    local acc = 0
    while p + 1 < stop and k < total do
        local run = readu8(src, p)
        local d = readu8(src, p + 1)
        p += 2
        if k + run > total then
            error("quantum-alpha: run overflow")
        end
        for _ = 1, run do
            acc = (acc + d) % 256
            place(k, acc)
            k += 1
        end
    end
    if k ~= total or p ~= stop then
        error("quantum-alpha: truncated")
    end
    return out
end

return QuantumAlpha
