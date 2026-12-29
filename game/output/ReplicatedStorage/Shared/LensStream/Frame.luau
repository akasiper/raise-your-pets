-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Frame.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!optimize 2
-- 0x01 STREAM_FRAME version 2 (Lumina docs/wire-v2.md): u8 id, u8 version, u8 flags, u16 seq,
-- u16 count, then count x { LEN, message }. With flag bit 0 the body is u32 raw length + one LZ4
-- block. Messages are read in place: `each` hands out offsets into the frame, never copies.

local Lz4 = require(
    script.Parent.Parent
        :WaitForChild("Codec")
        :WaitForChild("LuminaFrameDecoder")
        :WaitForChild("Lz4")
)
local Wire = require(script.Parent.Wire)

local Frame = {}

Frame.ID = 0x01
Frame.HEADER = 7
Frame.LZ4 = 1
Frame.RESYNC = 2
Frame.ACCEPT_LZ4 = 4
Frame.MAX_BODY = 8 * 1024 * 1024
-- UnreliableRemoteEvent payloads above ~900 bytes are dropped.
Frame.UNRELIABLE_MAX = 900

-- Host routes a sub-request names by number.
Frame.SETTINGS, Frame.STREAM, Frame.FAR = 1, 2, 4
Frame.TERRAFORM, Frame.EDITS = 5, 6

-- A frame being written: `b` grows when needed and is kept for the next frame.
export type Writer = { b: buffer, n: number, count: number, at: number, long: boolean }

function Frame.writer(size: number?): Writer
    return { b = buffer.create(size or 2048), n = 0, count = 0, at = 0, long = false }
end

function Frame.begin(w: Writer, seq: number, flags: number)
    buffer.writeu8(w.b, 0, Frame.ID)
    buffer.writeu8(w.b, 1, Wire.VERSION)
    buffer.writeu8(w.b, 2, flags)
    buffer.writeu16(w.b, 3, seq % 65536)
    w.n, w.count = Frame.HEADER, 0
end

-- Room for one message of at most `size` bytes. Write it at the returned offset of `w.b`, then
-- call `close` with the offset after it.
function Frame.open(w: Writer, size: number): number
    w.b = Wire.room(w.b, w.n + 6 + size)
    w.at, w.long = w.n, size >= 65535
    return w.n + (if w.long then 6 else 2)
end

function Frame.close(w: Writer, stop: number)
    local start = w.at
    if w.long then
        buffer.writeu16(w.b, start, 65535)
        buffer.writeu32(w.b, start + 2, stop - start - 6)
    else
        buffer.writeu16(w.b, start, stop - start - 2)
    end
    w.n = stop
    w.count += 1
end

-- Copies one ready message (or a part of a larger buffer) in.
function Frame.add(w: Writer, m: buffer, from: number?, len: number?)
    local o, n = from or 0, len or buffer.len(m)
    w.b = Wire.room(w.b, w.n + 6 + n)
    local at = Wire.putLen(w.b, w.n, n)
    buffer.copy(w.b, at, m, o, n)
    w.n = at + n
    w.count += 1
end

-- Fills the count in and returns the finished length.
function Frame.finish(w: Writer): number
    buffer.writeu16(w.b, 5, w.count)
    return w.n
end

export type View = { flags: number, seq: number, count: number, b: buffer, o: number, stop: number }

-- Checks a frame and unpacks its body. Nil when it is not a whole version 2 frame.
function Frame.decode(b: buffer): View?
    local len = buffer.len(b)
    if
        len < Frame.HEADER
        or buffer.readu8(b, 0) ~= Frame.ID
        or buffer.readu8(b, 1) ~= Wire.VERSION
    then
        return nil
    end
    local flags = buffer.readu8(b, 2)
    local count = buffer.readu16(b, 5)
    local body, o, stop = b, Frame.HEADER, len
    if bit32.btest(flags, Frame.LZ4) then
        if len < Frame.HEADER + 4 then
            return nil
        end
        local n = buffer.readu32(b, Frame.HEADER)
        if n > Frame.MAX_BODY then
            return nil
        end
        local ok, out = pcall(Lz4.decodeBlock, b, Frame.HEADER + 4, len, n)
        if not ok then
            return nil
        end
        body, o, stop = out, 0, n
    end
    -- Every length is checked here, so `each` cannot run past the end.
    local at = o
    for _ = 1, count do
        if at + 2 > stop then
            return nil
        end
        if buffer.readu16(body, at) == 65535 and at + 6 > stop then
            return nil
        end
        local n, from = Wire.len(body, at)
        at = from + n
        if at > stop then
            return nil
        end
    end
    return {
        flags = bit32.band(flags, bit32.bnot(Frame.LZ4)),
        seq = buffer.readu16(b, 3),
        count = count,
        b = body,
        o = o,
        stop = stop,
    }
end

-- Calls `visit(id, buffer, offset, stop)` for each of `count` messages from offset `o`.
function Frame.messages(
    b: buffer,
    o: number,
    count: number,
    visit: (number, buffer, number, number) -> ()
)
    for _ = 1, count do
        local n, from = Wire.len(b, o)
        o = from + n
        if n > 0 then
            visit(buffer.readu8(b, from), b, from, o)
        end
    end
end

function Frame.each(f: View, visit: (number, buffer, number, number) -> ())
    Frame.messages(f.b, f.o, f.count, visit)
end

-- Wrap-aware u16 compare: true when `a` is newer than `b`.
function Frame.seqNewer(a: number, b: number): boolean
    local d = (a - b) % 65536
    return d ~= 0 and d < 32768
end

-- 0x08 SUBREQUEST: u16 req_id, u8 route, body. Returns the offset the body starts at.
function Frame.subRequest(b: buffer, o: number, reqId: number, route: number): number
    buffer.writeu8(b, o, 0x08)
    buffer.writeu8(b, o + 1, Wire.VERSION)
    buffer.writeu16(b, o + 2, reqId)
    buffer.writeu8(b, o + 4, route)
    return o + 5
end

-- 0x09 SUBRESPONSE: request id, http status, whether the body is text, body offset.
function Frame.subResponse(b: buffer, o: number): (number, number, boolean, number)
    return buffer.readu16(b, o + 2), buffer.readu16(b, o + 4), buffer.readu8(b, o + 6) ~= 0, o + 7
end

-- A new frame around a frame body Lumina already packed (0x03 FOR_PLAYER).
function Frame.wrap(b: buffer, o: number, stop: number, seq: number, count: number): buffer
    local out = buffer.create(Frame.HEADER + stop - o)
    buffer.writeu8(out, 0, Frame.ID)
    buffer.writeu8(out, 1, Wire.VERSION)
    buffer.writeu16(out, 3, seq % 65536)
    buffer.writeu16(out, 5, count)
    buffer.copy(out, Frame.HEADER, b, o, stop - o)
    return out
end

-- 0x03 FOR_PLAYER: user id, reliable channel?, message count, body offset. The body is a frame
-- body, so the relay forwards it behind a new header unread.
function Frame.forPlayer(b: buffer, o: number): (number, boolean, number, number)
    return Wire.userId(b, o + 2), buffer.readu8(b, o + 10) == 1, buffer.readu8(b, o + 11), o + 12
end

return Frame
