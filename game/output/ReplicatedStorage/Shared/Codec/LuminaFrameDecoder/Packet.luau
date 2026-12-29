-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Packet.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Network packaging for streamed frames (mirrors Lumina codec/packet.rs).
--
-- ANC-314 pack / ANC-315 unpack: texture attribute word
--   fmt:4 | quality:4 | compression:4 | uv:8 | mip:4 | reserved:8   (shifts 0, 4, 8, 12, 20)
-- ANC-321 chunk header (13 bytes, little-endian):
--   [0x51][u32 attrs][u16 seq][u16 len][u8 fragment][u8 fragment count][u16 crc16]
-- UnreliableRemoteEvent payloads stop near 1000 bytes, so Lumina splits a frame into
-- fragments and the Reassembler hands back the frame once every fragment arrived.

local bor = bit32.bor
local band = bit32.band
local lshift = bit32.lshift
local rshift = bit32.rshift

export type TextureAttributes = {
    fmt: number,
    quality: number,
    compression: number,
    uv: number,
    mip: number,
}

export type Chunk = {
    attrs: TextureAttributes,
    attrsWord: number,
    seq: number,
    fragment: number,
    fragmentCount: number,
    payloadOffset: number,
    length: number,
}

export type Reassembler = {
    push: (self: Reassembler, data: buffer) -> buffer?,
}

local CHUNK_MAGIC = 0x51
local HEADER_LEN = 13

local FIELDS = {
    { name = "fmt", shift = 0, width = 4 },
    { name = "quality", shift = 4, width = 4 },
    { name = "compression", shift = 8, width = 4 },
    { name = "uv", shift = 12, width = 8 },
    { name = "mip", shift = 20, width = 4 },
}

local Packet = {}
Packet.CHUNK_MAGIC = CHUNK_MAGIC
Packet.HEADER_LEN = HEADER_LEN

function Packet.packAttributes(attrs: TextureAttributes): number
    local word = 0
    for _, f in FIELDS do
        local v = (attrs :: any)[f.name]
        if type(v) ~= "number" or v ~= v // 1 or v < 0 or v >= 2 ^ f.width then
            error({ code = "FIELD_RANGE", field = f.name, value = v })
        end
        word = bor(word, lshift(v, f.shift))
    end
    return word
end

function Packet.unpackAttributes(word: number): TextureAttributes
    local out = {}
    for _, f in FIELDS do
        out[f.name] = band(rshift(word, f.shift), 2 ^ f.width - 1)
    end
    return (out :: any) :: TextureAttributes
end

function Packet.buildChunk(
    attrs: TextureAttributes,
    seq: number,
    fragment: number,
    fragmentCount: number,
    payload: buffer,
    crc32: (buffer) -> number
): buffer
    local len = buffer.len(payload)
    if len > 65535 then
        error({ code = "LENGTH_OVERFLOW", length = len })
    end
    local out = buffer.create(HEADER_LEN + len)
    buffer.writeu8(out, 0, CHUNK_MAGIC)
    buffer.writeu32(out, 1, Packet.packAttributes(attrs))
    buffer.writeu16(out, 5, seq % 65536)
    buffer.writeu16(out, 7, len)
    buffer.writeu8(out, 9, fragment)
    buffer.writeu8(out, 10, fragmentCount)
    buffer.writeu16(out, 11, crc32(payload) % 65536)
    buffer.copy(out, HEADER_LEN, payload)
    return out
end

-- Returns the parsed header, or nil plus a reason (bad magic, truncated, crc).
function Packet.parseChunk(
    data: buffer,
    crc32: (buffer, number?, number?) -> number
): (Chunk?, string?)
    local size = buffer.len(data)
    if size < HEADER_LEN then
        return nil, "truncated"
    end
    if buffer.readu8(data, 0) ~= CHUNK_MAGIC then
        return nil, "bad magic"
    end
    local len = buffer.readu16(data, 7)
    if size < HEADER_LEN + len then
        return nil, "length overflow"
    end
    if crc32(data, HEADER_LEN, len) % 65536 ~= buffer.readu16(data, 11) then
        return nil, "crc"
    end
    local fragment = buffer.readu8(data, 9)
    local count = buffer.readu8(data, 10)
    if count == 0 or fragment >= count then
        return nil, "bad fragment index"
    end
    local word = buffer.readu32(data, 1)
    return {
        attrs = Packet.unpackAttributes(word),
        attrsWord = word,
        seq = buffer.readu16(data, 5),
        fragment = fragment,
        fragmentCount = count,
        payloadOffset = HEADER_LEN,
        length = len,
    },
        nil
end

function Packet.newReassembler(crc32: (buffer, number?, number?) -> number): Reassembler
    local seq: number? = nil
    local parts: { buffer | false } = {}
    local received = 0
    local expected = 0

    local self = {}
    function self.push(_: Reassembler, data: buffer): buffer?
        local c = Packet.parseChunk(data, crc32)
        if not c then
            return nil
        end
        local newer = seq == nil or (c.seq ~= seq and (c.seq - (seq :: number)) % 65536 < 32768)
        if newer then
            seq = c.seq
            expected = c.fragmentCount
            parts = table.create(expected, false)
            received = 0
        elseif c.seq ~= seq or c.fragmentCount ~= expected then
            return nil
        end
        if parts[c.fragment + 1] == false then
            local part = buffer.create(c.length)
            buffer.copy(part, 0, data, c.payloadOffset, c.length)
            parts[c.fragment + 1] = part
            received += 1
        end
        if received < expected then
            return nil
        end
        local total = 0
        for _, p in parts do
            total += buffer.len(p :: buffer)
        end
        local frame = buffer.create(total)
        local o = 0
        for _, p in parts do
            local b = p :: buffer
            buffer.copy(frame, o, b)
            o += buffer.len(b)
        end
        parts = {}
        received = 0
        expected = 0
        return frame
    end
    return (self :: any) :: Reassembler
end

return Packet
