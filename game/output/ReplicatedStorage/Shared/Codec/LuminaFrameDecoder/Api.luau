-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Api.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- LFC1 container decoding: the Main-side half of the Lumina Frame Codec.
--
-- Lumina renders and encodes; Main parses the container header (the "file type": profile,
-- byte stages, keyframe / delta / replay, frame ids, CRC), undoes the stages, decodes the
-- profile and keeps the reference frame that delta and replay frames apply to.
--
-- Header (32 bytes LE): "LFC1" u8 version u8 profile u8 flags u8 stageCount u16 w u16 h
-- u32 frameId u32 refFrameId u32 bodyLen u32 payloadLen u32 crc32, then stage ids, payload.
-- Delta body: [u8 tile][u16 tilesX][u16 tilesY][dirty bitmap LSB-first][strip image body].
--
-- Leaves receive no requires; `build` takes them as a table so the same files run in
-- Roblox (init.luau) and in the luau CLI golden-vector tests.

local readu8 = buffer.readu8
local readu16 = buffer.readu16
local readu32 = buffer.readu32

local HEADER_LEN = 32
local VERSION = 1
local MAX_BODY = 16777216
local ANS90_MAGIC = 0xA9

local FLAG_DELTA = 2
local FLAG_REPLAY = 4
local FLAG_LOSSY = 8
local FLAG_ALPHA = 16

local PROFILES = {
    [0] = "raw",
    [1] = "qoi",
    [2] = "png-filter",
    [3] = "palette",
    [4] = "quantum-alpha",
    [5] = "dct",
    [6] = "webp-lossless",
}

local STAGES = { [1] = "lz4", [2] = "rans", [3] = "packbits" }

export type FrameInfo = {
    frameId: number,
    refFrameId: number,
    width: number,
    height: number,
    profile: string,
    kind: string,
    stages: string,
    lossy: boolean,
    alpha: boolean,
    payloadBytes: number,
    bodyBytes: number,
    rawBytes: number,
    dirtyTiles: number,
    totalTiles: number,
    crc: number,
    decodeMs: number,
}

export type FrameDecoder = {
    decode: (self: FrameDecoder, data: buffer) -> (buffer?, FrameInfo | string),
    reset: (self: FrameDecoder) -> (),
    referenceId: (self: FrameDecoder) -> number?,
}

type Stage = (src: buffer, offset: number, len: number, maxOut: number) -> buffer
type ImageDecode = (src: buffer, offset: number, len: number, w: number, h: number) -> buffer

local Api = {}

function Api.build(c: any)
    local Crc32 = c.Crc32
    local stageDecoders: { [number]: Stage } = {
        [1] = c.Lz4.decode,
        [2] = c.Rans.decode,
        [3] = c.PackBits.decode,
    }
    local imageDecoders: { [number]: ImageDecode } = {
        [1] = c.Qoi.decode,
        [2] = c.PngFilter.decode,
        [3] = c.Palette.decode,
        [4] = c.QuantumAlpha.decode,
        [5] = c.Dct.decode,
    }

    local function decodeImage(
        profile: number,
        body: buffer,
        off: number,
        len: number,
        w: number,
        h: number
    ): buffer
        if profile == 0 then
            if len ~= w * h * 4 then
                error("raw: size mismatch")
            end
            local out = buffer.create(len)
            buffer.copy(out, 0, body, off, len)
            return out
        elseif profile == 6 then
            local px, vw, vh = c.Vp8l.decode(body, off, len)
            if vw ~= w or vh ~= h then
                error("webp: size mismatch")
            end
            return px
        end
        local fn = imageDecoders[profile]
        if not fn then
            error(`unknown profile {profile}`)
        end
        return fn(body, off, len, w, h)
    end

    local M = {}
    M.VERSION = "lfc1"
    M.PROFILES = PROFILES
    M.HEADER_LEN = HEADER_LEN

    function M.isContainer(data: buffer): boolean
        return buffer.len(data) >= HEADER_LEN and buffer.readstring(data, 0, 4) == "LFC1"
    end

    function M.isChunk(data: buffer): boolean
        return buffer.len(data) >= c.Packet.HEADER_LEN and readu8(data, 0) == c.Packet.CHUNK_MAGIC
    end

    function M.newDecoder(): FrameDecoder
        local ref: buffer? = nil
        local refId: number? = nil
        local refW, refH, refCrc = 0, 0, 0
        local spare: buffer? = nil

        local function inner(data: buffer): (buffer, FrameInfo)
            local size = buffer.len(data)
            if not M.isContainer(data) then
                error("not an LFC1 container")
            end
            local version = readu8(data, 4)
            if version ~= VERSION then
                error(`unsupported LFC version {version}`)
            end
            local profile = readu8(data, 5)
            local flags = readu8(data, 6)
            local nStages = readu8(data, 7)
            local w = readu16(data, 8)
            local h = readu16(data, 10)
            local frameId = readu32(data, 12)
            local refFrameId = readu32(data, 16)
            local bodyLen = readu32(data, 20)
            local payloadLen = readu32(data, 24)
            local crc = readu32(data, 28)
            if not PROFILES[profile] then
                error(`unknown profile {profile}`)
            end
            if bodyLen > MAX_BODY then
                error("body too large")
            end
            local payloadOff = HEADER_LEN + nStages
            if size < payloadOff + payloadLen then
                error("truncated container")
            end
            local stageNames = table.create(nStages, "")
            for i = 1, nStages do
                local s = readu8(data, HEADER_LEN + i - 1)
                if not STAGES[s] then
                    error(`unknown stage {s}`)
                end
                stageNames[i] = STAGES[s]
            end
            local info: FrameInfo = {
                frameId = frameId,
                refFrameId = refFrameId,
                width = w,
                height = h,
                profile = PROFILES[profile],
                kind = "keyframe",
                stages = table.concat(stageNames, "+"),
                lossy = bit32.band(flags, FLAG_LOSSY) ~= 0,
                alpha = bit32.band(flags, FLAG_ALPHA) ~= 0,
                payloadBytes = size,
                bodyBytes = bodyLen,
                rawBytes = w * h * 4,
                dirtyTiles = 0,
                totalTiles = 0,
                crc = crc,
                decodeMs = 0,
            }

            local function needRef(): buffer
                if ref == nil or refId ~= refFrameId or refW ~= w or refH ~= h then
                    error(`missing reference frame {refFrameId} (have {refId or "none"})`)
                end
                return ref :: buffer
            end

            if bit32.band(flags, FLAG_REPLAY) ~= 0 then
                local frame = needRef()
                if crc ~= refCrc then
                    error("replay checksum mismatch")
                end
                info.kind = "replay"
                refId = frameId
                return frame, info
            end

            local body, bodyOff, curLen = data, payloadOff, payloadLen
            if nStages > 0 then
                body = buffer.create(payloadLen)
                buffer.copy(body, 0, data, payloadOff, payloadLen)
                bodyOff = 0
                for i = nStages, 1, -1 do
                    body =
                        stageDecoders[readu8(data, HEADER_LEN + i - 1)](body, 0, curLen, MAX_BODY)
                    curLen = buffer.len(body)
                end
            end
            if curLen ~= bodyLen then
                error("body length mismatch")
            end

            local frame: buffer
            if bit32.band(flags, FLAG_DELTA) ~= 0 then
                local base = needRef()
                if bodyLen < 5 then
                    error("delta: truncated")
                end
                local tile = readu8(body, bodyOff)
                local tx = readu16(body, bodyOff + 1)
                local ty = readu16(body, bodyOff + 3)
                if tile == 0 or tx ~= (w + tile - 1) // tile or ty ~= (h + tile - 1) // tile then
                    error("delta: bad tile grid")
                end
                local count = tx * ty
                local bmLen = (count + 7) // 8
                if bodyLen < 5 + bmLen then
                    error("delta: truncated bitmap")
                end
                local dirty = {}
                for k = 0, count - 1 do
                    local byte = readu8(body, bodyOff + 5 + k // 8)
                    if bit32.btest(byte, bit32.lshift(1, k % 8)) then
                        table.insert(dirty, k)
                    end
                end
                local strip = decodeImage(
                    profile,
                    body,
                    bodyOff + 5 + bmLen,
                    bodyLen - 5 - bmLen,
                    tile,
                    tile * #dirty
                )
                local out = spare
                if out == nil or buffer.len(out) ~= w * h * 4 then
                    out = buffer.create(w * h * 4)
                end
                local target = out :: buffer
                buffer.copy(target, 0, base)
                local rowBytes = tile * 4
                for s, k in dirty do
                    local x0 = (k % tx) * tile
                    local y0 = (k // tx) * tile
                    local tw = math.min(tile, w - x0) * 4
                    local th = math.min(tile, h - y0)
                    local stripBase = (s - 1) * tile * rowBytes
                    for y = 0, th - 1 do
                        buffer.copy(
                            target,
                            ((y0 + y) * w + x0) * 4,
                            strip,
                            stripBase + y * rowBytes,
                            tw
                        )
                    end
                end
                frame = target
                info.kind = "delta"
                info.dirtyTiles = #dirty
                info.totalTiles = count
            else
                frame = decodeImage(profile, body, bodyOff, bodyLen, w, h)
            end

            local actual = Crc32.buffer(frame)
            if actual ~= crc then
                error(`checksum mismatch (expected {crc}, got {actual})`)
            end
            if ref and buffer.len(ref :: buffer) == w * h * 4 and ref ~= frame then
                spare = ref
            end
            ref, refId, refW, refH, refCrc = frame, frameId, w, h, crc
            return frame, info
        end

        local self = {}
        -- Returns the decoded RGBA8 frame (valid until the decode after next) and its info,
        -- or nil and a reason. Failed frames leave the reference untouched.
        function self.decode(_: FrameDecoder, data: buffer): (buffer?, FrameInfo | string)
            local t0 = os.clock()
            local ok, frame, info = pcall(inner, data)
            if not ok then
                return nil, tostring(frame)
            end
            info.decodeMs = (os.clock() - t0) * 1000
            return frame, info
        end
        function self.reset(_: FrameDecoder)
            ref, refId, spare = nil, nil, nil
        end
        function self.referenceId(_: FrameDecoder): number?
            return refId
        end
        return (self :: any) :: FrameDecoder
    end

    function M.base90Encode(data: buffer): string
        return c.Base90.encode(data)
    end

    function M.base90Decode(text: string): buffer
        return c.Base90.decode(text)
    end

    -- ANS + Base90 hybrid (ANC-305/306): Base90( 0xA9 .. rANS(bytes) ).
    function M.ans90Decode(text: string): buffer
        local bin = c.Base90.decode(text)
        if buffer.len(bin) < 1 or readu8(bin, 0) ~= ANS90_MAGIC then
            error("ans90: missing 0xA9 marker")
        end
        return c.Rans.decode(bin, 1, buffer.len(bin) - 1, MAX_BODY)
    end

    M.packAttributes = c.Packet.packAttributes
    M.unpackAttributes = c.Packet.unpackAttributes

    function M.parseChunk(data: buffer)
        return c.Packet.parseChunk(data, Crc32.buffer)
    end

    function M.buildChunk(
        attrs,
        seq: number,
        fragment: number,
        count: number,
        payload: buffer
    ): buffer
        return c.Packet.buildChunk(attrs, seq, fragment, count, payload, Crc32.buffer)
    end

    function M.newReassembler()
        return c.Packet.newReassembler(Crc32.buffer)
    end

    M.crc32 = Crc32.buffer
    return M
end

return Api
