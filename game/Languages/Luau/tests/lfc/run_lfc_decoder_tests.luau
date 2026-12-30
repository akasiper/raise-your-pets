-- Golden-vector tests for ReplicatedStorage/Shared/Codec/LuminaFrameDecoder.
--
--   luau game/Languages/Luau/tests/lfc/run_lfc_decoder_tests.luau
--
-- LfcGoldenVectors.luau comes from Lumina (`cargo run --release --example lfc_golden`);
-- LibwebpVectors.luau from gen_libwebp_vectors.py. Every decoded frame must hash to the
-- CRC-32 the encoder (or libwebp) recorded.

local Api = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Api")
local Lfc = Api.build({
    Crc32 = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Crc32"),
    Rans = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Rans"),
    Lz4 = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Lz4"),
    PackBits = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/PackBits"),
    Qoi = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Qoi"),
    PngFilter = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/PngFilter"),
    Palette = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Palette"),
    QuantumAlpha = require(
        "../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/QuantumAlpha"
    ),
    Dct = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Dct"),
    Vp8l = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Vp8l"),
    Base90 = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Base90"),
    Packet = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Packet"),
})
local Vp8l = require("../../code/ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Vp8l")
local Golden = require("./LfcGoldenVectors")
local Libwebp = require("./LibwebpVectors")

local passed, failed = 0, 0

local function check(name: string, ok: boolean, detail: string?)
    if ok then
        passed += 1
    else
        failed += 1
        print(`FAIL {name}{if detail then ": " .. detail else ""}`)
    end
end

local function hex(b: buffer): string
    local parts = table.create(buffer.len(b), "")
    for i = 0, buffer.len(b) - 1 do
        parts[i + 1] = string.format("%02x", buffer.readu8(b, i))
    end
    return table.concat(parts)
end

local function fromHex(s: string): buffer
    local b = buffer.create(#s // 2)
    for i = 0, #s // 2 - 1 do
        buffer.writeu8(b, i, tonumber(string.sub(s, i * 2 + 1, i * 2 + 2), 16) :: number)
    end
    return b
end

-- Golden frame sequences (keyframe -> replay -> delta ...), every profile and stage mix.
for _, seq in Golden.sequences do
    local decoder = Lfc.newDecoder()
    local ms = 0
    for i, f in seq.frames do
        local data = Lfc.base90Decode(f.data)
        check(`{seq.name}#{i} bytes`, buffer.len(data) == f.bytes)
        local pixels, info = decoder:decode(data)
        if not pixels then
            check(`{seq.name}#{i} decode`, false, tostring(info))
        else
            local frameInfo = info :: any
            ms += frameInfo.decodeMs
            check(`{seq.name}#{i} crc`, Lfc.crc32(pixels) == f.crc)
            check(`{seq.name}#{i} kind`, frameInfo.kind == f.kind, `{frameInfo.kind} ~= {f.kind}`)
            check(`{seq.name}#{i} size`, buffer.len(pixels) == seq.width * seq.height * 4)
        end
    end
    print(string.format("ok  %-28s %d frames  %7.2f ms total", seq.name, #seq.frames, ms))
end

-- libwebp-written WebP lossless files.
for _, v in Libwebp do
    local file = Lfc.base90Decode(v.data)
    local ok, px, w, h = pcall(Vp8l.decode, file, 0, buffer.len(file))
    if not ok then
        check(`libwebp {v.name}`, false, tostring(px))
    else
        check(`libwebp {v.name} size`, w == v.width and h == v.height)
        check(`libwebp {v.name} crc`, Lfc.crc32(px) == v.crc)
        print(string.format("ok  libwebp %-20s %dx%d", v.name, w, h))
    end
end

-- Base90 / ANS90 vectors.
for _, v in Golden.base90 do
    check(`base90 decode {v.text}`, hex(Lfc.base90Decode(v.text)) == v.hex)
    check(`base90 encode {v.hex}`, Lfc.base90Encode(fromHex(v.hex)) == v.text)
end
for _, v in Golden.ans90 do
    check("ans90 decode", hex(Lfc.ans90Decode(v.text)) == v.hex)
end
check("base90 rejects bad char", not pcall(Lfc.base90Decode, 'ab"cd'))
check("base90 rejects tilde", not pcall(Lfc.base90Decode, "~0"))
check("base90 rejects bad length", not pcall(Lfc.base90Decode, "123456"))

-- ANC-321 chunks: reassemble out of order, frame CRC must match.
do
    local r = Lfc.newReassembler()
    local frame: buffer? = nil
    for _, part in Golden.chunks.parts do
        local out = r:push(Lfc.base90Decode(part))
        if out then
            frame = out
        end
    end
    check(
        "chunks reassemble",
        frame ~= nil and Lfc.crc32(frame :: buffer) == Golden.chunks.frameCrc
    )
    local first = Lfc.base90Decode(Golden.chunks.parts[1])
    local parsed = Lfc.parseChunk(first)
    check("chunk attrs word", parsed ~= nil and parsed.attrsWord == Golden.chunks.attrs)
    local corrupt = buffer.create(buffer.len(first))
    buffer.copy(corrupt, 0, first)
    buffer.writeu8(
        corrupt,
        buffer.len(corrupt) - 1,
        (buffer.readu8(corrupt, buffer.len(corrupt) - 1) + 1) % 256
    )
    local bad, reason = Lfc.parseChunk(corrupt)
    check("chunk crc rejected", bad == nil and reason == "crc")
end

-- ANC-314/315 attribute word: 100 random round trips + range errors.
do
    local seed = 7
    local function rand(n: number): number
        seed = (seed * 1103515245 + 12345) % 2147483648
        return seed % n
    end
    local allOk = true
    for _ = 1, 100 do
        local a = {
            fmt = rand(16),
            quality = rand(16),
            compression = rand(16),
            uv = rand(256),
            mip = rand(16),
        }
        local back = Lfc.unpackAttributes(Lfc.packAttributes(a))
        for k, v in a do
            if (back :: any)[k] ~= v then
                allOk = false
            end
        end
    end
    check("attributes round trip x100", allOk)
    local ok, err =
        pcall(Lfc.packAttributes, { fmt = 16, quality = 0, compression = 0, uv = 0, mip = 0 })
    check("attributes range error", not ok and type(err) == "table" and err.field == "fmt")
end

-- Robustness: corrupt, truncated and orphaned frames fail cleanly and keep the reference.
do
    local seq = Golden.sequences[1]
    local key = Lfc.base90Decode(seq.frames[1].data)
    local decoder = Lfc.newDecoder()
    local truncated = buffer.create(buffer.len(key) - 3)
    buffer.copy(truncated, 0, key, 0, buffer.len(truncated))
    check("truncated rejected", decoder:decode(truncated) == nil)
    local flipped = buffer.create(buffer.len(key))
    buffer.copy(flipped, 0, key)
    local at = buffer.len(key) - 1
    buffer.writeu8(flipped, at, (buffer.readu8(flipped, at) + 77) % 256)
    check("corrupt rejected", decoder:decode(flipped) == nil)
    for _, s in Golden.sequences do
        for i, f in s.frames do
            if f.kind == "delta" then
                local orphan = Lfc.newDecoder()
                local px, reason = orphan:decode(Lfc.base90Decode(f.data))
                check(
                    `orphan delta {s.name}#{i}`,
                    px == nil and string.find(tostring(reason), "missing reference") ~= nil
                )
                break
            end
        end
    end
    local seedV = 12345
    local survived = true
    for _ = 1, 200 do
        local junk = buffer.create(64)
        buffer.writestring(junk, 0, "LFC1")
        for i = 4, 63 do
            seedV = (seedV * 1103515245 + 12345) % 2147483648
            buffer.writeu8(junk, i, seedV % 256)
        end
        local ok = pcall(function()
            decoder:decode(junk)
        end)
        survived = survived and ok
    end
    check("fuzzed headers never throw", survived)
end

print(`\nLuminaFrameDecoder: {passed} passed, {failed} failed`)
if failed > 0 then
    error("LuminaFrameDecoder tests failed")
end
