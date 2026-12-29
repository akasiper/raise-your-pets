-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Vp8l.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- WebP lossless (VP8L, RFC 9649) decoder: RIFF/WEBP/VP8L file or bare VP8L bitstream in,
-- RGBA8 out. Full spec: predictor, colour, subtract-green and colour-indexing transforms
-- (with pixel bundling), colour cache, meta prefix codes and plane distance codes.
-- Pixels are handled as packed ARGB numbers; bit32 keeps channel maths in 32 bits.

local band = bit32.band
local bor = bit32.bor
local bxor = bit32.bxor
local rshift = bit32.rshift
local lshift = bit32.lshift
local readu8 = buffer.readu8
local writeu8 = buffer.writeu8

local NUM_LENGTH_CODES = 24
local NUM_DISTANCE_CODES = 40
local CODE_LENGTH_ORDER = { 17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }
local FAST_BITS = 8

-- (dx, dy) pairs for distance codes 1..120: dist = dx + dy * width.
-- stylua: ignore
local PLANE = {
    0, 1, 1, 0, 1, 1, -1, 1, 0, 2, 2, 0, 1, 2,
    -1, 2, 2, 1, -2, 1, 2, 2, -2, 2, 0, 3, 3, 0,
    1, 3, -1, 3, 3, 1, -3, 1, 2, 3, -2, 3, 3, 2,
    -3, 2, 0, 4, 4, 0, 1, 4, -1, 4, 4, 1, -4, 1,
    3, 3, -3, 3, 2, 4, -2, 4, 4, 2, -4, 2, 0, 5,
    3, 4, -3, 4, 4, 3, -4, 3, 5, 0, 1, 5, -1, 5,
    5, 1, -5, 1, 2, 5, -2, 5, 5, 2, -5, 2, 4, 4,
    -4, 4, 3, 5, -3, 5, 5, 3, -5, 3, 0, 6, 6, 0,
    1, 6, -1, 6, 6, 1, -6, 1, 2, 6, -2, 6, 6, 2,
    -6, 2, 4, 5, -4, 5, 5, 4, -5, 4, 3, 6, -3, 6,
    6, 3, -6, 3, 0, 7, 7, 0, 1, 7, -1, 7, 5, 5,
    -5, 5, 7, 1, -7, 1, 4, 6, -4, 6, 6, 4, -6, 4,
    2, 7, -2, 7, 7, 2, -7, 2, 3, 7, -3, 7, 7, 3,
    -7, 3, 5, 6, -5, 6, 6, 5, -6, 5, 8, 0, 4, 7,
    -4, 7, 7, 4, -7, 4, 8, 1, 8, 2, 6, 6, -6, 6,
    8, 3, 5, 7, -5, 7, 7, 5, -7, 5, 8, 4, 6, 7,
    -6, 7, 7, 6, -7, 6, 8, 5, 7, 7, -7, 7, 8, 6,
    8, 7,
}

local POW2 = table.create(33, 1)
for i = 1, 32 do
    POW2[i + 1] = POW2[i] * 2
end

type Reader = {
    src: buffer,
    pos: number,
    stop: number,
    val: number,
    nbits: number,
}

type Code = {
    single: number?,
    fast: { number },
    counts: { number },
    symbols: { number },
    maxLen: number,
}

local function fill(r: Reader)
    while r.nbits <= 24 do
        if r.pos < r.stop then
            r.val += readu8(r.src, r.pos) * POW2[r.nbits + 1]
            r.pos += 1
        else
            -- Past the end: feed zeros, flagged so truncated streams fail.
            if r.pos >= r.stop + 8 then
                error("vp8l: truncated bitstream")
            end
            r.pos += 1
        end
        r.nbits += 8
    end
end

local function readBits(r: Reader, n: number): number
    if n == 0 then
        return 0
    end
    if r.nbits < n then
        fill(r)
    end
    local p = POW2[n + 1]
    local v = r.val % p
    r.val = (r.val - v) / p
    r.nbits -= n
    return v
end

local function buildCode(lengths: { number }, size: number): Code
    local counts = table.create(16, 0)
    local used = 0
    local last = 0
    local maxLen = 0
    for s = 0, size - 1 do
        local l = lengths[s + 1]
        if l > 0 then
            counts[l + 1] += 1
            used += 1
            last = s
            if l > maxLen then
                maxLen = l
            end
        end
    end
    if used == 0 then
        error("vp8l: empty prefix code")
    end
    if used == 1 then
        return { single = last, fast = {}, counts = counts, symbols = {}, maxLen = 0 }
    end
    -- Canonical ordering: symbols sorted by (length, symbol).
    local offs = table.create(16, 0)
    local total = 0
    for l = 1, 15 do
        offs[l + 1] = total
        total += counts[l + 1]
    end
    local symbols = table.create(total, 0)
    for s = 0, size - 1 do
        local l = lengths[s + 1]
        if l > 0 then
            offs[l + 1] += 1
            symbols[offs[l + 1]] = s
        end
    end
    -- Fast table: next FAST_BITS stream bits (LSB-first) -> symbol * 16 + length.
    local fast = table.create(POW2[FAST_BITS + 1], -1)
    local code = 0
    local k = 1
    for l = 1, math.min(maxLen, FAST_BITS) do
        for _ = 1, counts[l + 1] do
            local rev = 0
            for i = 0, l - 1 do
                if band(code, lshift(1, i)) ~= 0 then
                    rev += lshift(1, l - 1 - i)
                end
            end
            local step = POW2[l + 1]
            local entry = symbols[k] * 16 + l
            for j = rev, POW2[FAST_BITS + 1] - 1, step do
                fast[j + 1] = entry
            end
            code += 1
            k += 1
        end
        code *= 2
    end
    return { single = nil, fast = fast, counts = counts, symbols = symbols, maxLen = maxLen }
end

local function readSymbol(r: Reader, c: Code): number
    local single = c.single
    if single then
        return single
    end
    if r.nbits < 15 then
        fill(r)
    end
    local e = c.fast[r.val % 256 + 1]
    if e >= 0 then
        local l = e % 16
        local p = POW2[l + 1]
        r.val = (r.val - r.val % p) / p
        r.nbits -= l
        return (e - l) / 16
    end
    -- Long code: canonical decode one bit at a time (puff-style).
    local counts = c.counts
    local codeV = 0
    local first = 0
    local index = 0
    for l = 1, c.maxLen do
        codeV += readBits(r, 1)
        local count = counts[l + 1]
        if codeV - count < first then
            return c.symbols[index + codeV - first + 1]
        end
        index += count
        first = (first + count) * 2
        codeV *= 2
    end
    error("vp8l: invalid prefix code")
end

local function readCode(r: Reader, size: number): Code
    local lengths = table.create(size, 0)
    if readBits(r, 1) == 1 then
        local num = readBits(r, 1) + 1
        local s0 = readBits(r, if readBits(r, 1) == 0 then 1 else 8)
        if s0 >= size then
            error("vp8l: simple code symbol out of range")
        end
        lengths[s0 + 1] = 1
        if num == 2 then
            local s1 = readBits(r, 8)
            if s1 >= size then
                error("vp8l: simple code symbol out of range")
            end
            lengths[s1 + 1] = 1
        end
        return buildCode(lengths, size)
    end
    local clLengths = table.create(19, 0)
    local numCodes = readBits(r, 4) + 4
    for i = 1, numCodes do
        clLengths[CODE_LENGTH_ORDER[i] + 1] = readBits(r, 3)
    end
    local cl = buildCode(clLengths, 19)
    local maxSymbol = size
    if readBits(r, 1) == 1 then
        local nbits = 2 + 2 * readBits(r, 3)
        maxSymbol = 2 + readBits(r, nbits)
        if maxSymbol > size then
            error("vp8l: max_symbol too large")
        end
    end
    local prev = 8
    local s = 0
    while s < size do
        if maxSymbol == 0 then
            break
        end
        maxSymbol -= 1
        local codeLen = readSymbol(r, cl)
        if codeLen < 16 then
            lengths[s + 1] = codeLen
            s += 1
            if codeLen ~= 0 then
                prev = codeLen
            end
        else
            local extra, offset, value
            if codeLen == 16 then
                extra, offset, value = 2, 3, prev
            elseif codeLen == 17 then
                extra, offset, value = 3, 3, 0
            else
                extra, offset, value = 7, 11, 0
            end
            local rep = readBits(r, extra) + offset
            if s + rep > size then
                error("vp8l: code length repeat overflow")
            end
            for _ = 1, rep do
                lengths[s + 1] = value
                s += 1
            end
        end
    end
    return buildCode(lengths, size)
end

local function prefixValue(r: Reader, sym: number): number
    if sym < 4 then
        return sym + 1
    end
    local extra = (sym - 2) // 2
    local offset = (2 + sym % 2) * POW2[extra + 1]
    return offset + readBits(r, extra) + 1
end

-- (0x1e35a7bd * argb) mod 2^32, exact in doubles via 16-bit halves.
local function cacheIndex(argb: number, shift: number): number
    local lo = argb % 65536
    local hi = (argb - lo) / 65536
    local prod = (0x1e35a7bd * lo + ((0x1e35a7bd * hi) % 65536) * 65536) % 4294967296
    return rshift(prod, shift)
end

local function divRoundUp(n: number, bits: number): number
    return (n + POW2[bits + 1] - 1) // POW2[bits + 1]
end

local decodeImageStream: (r: Reader, xsize: number, ysize: number, isMain: boolean) -> { number }

decodeImageStream = function(r: Reader, xsize: number, ysize: number, isMain: boolean): { number }
    local cacheBits = 0
    if readBits(r, 1) == 1 then
        cacheBits = readBits(r, 4)
        if cacheBits < 1 or cacheBits > 11 then
            error("vp8l: bad colour cache size")
        end
    end
    local metaBits = 0
    local metaW = 0
    local entropy: { number }? = nil
    local numGroups = 1
    if isMain and readBits(r, 1) == 1 then
        metaBits = readBits(r, 3) + 2
        metaW = divRoundUp(xsize, metaBits)
        local ent = decodeImageStream(r, metaW, divRoundUp(ysize, metaBits), false)
        for i, p in ent do
            local g = band(rshift(p, 8), 0xFFFF)
            ent[i] = g
            if g + 1 > numGroups then
                numGroups = g + 1
            end
        end
        entropy = ent
    end
    local cacheSize = if cacheBits > 0 then POW2[cacheBits + 1] else 0
    local groups = table.create(numGroups)
    for gi = 1, numGroups do
        groups[gi] = {
            readCode(r, 256 + NUM_LENGTH_CODES + cacheSize),
            readCode(r, 256),
            readCode(r, 256),
            readCode(r, 256),
            readCode(r, NUM_DISTANCE_CODES),
        }
    end

    local total = xsize * ysize
    local px = table.create(total, 0)
    local cache = if cacheBits > 0 then table.create(cacheSize, 0) else nil
    local cacheShift = 32 - cacheBits
    local lastCached = 0
    local group = groups[1]
    local metaDiv = POW2[metaBits + 1]
    local pos = 0
    local x, y = 0, 0

    while pos < total do
        if entropy then
            group = groups[entropy[(y // metaDiv) * metaW + x // metaDiv + 1] + 1]
        end
        local g = readSymbol(r, group[1])
        if g < 256 then
            local red = readSymbol(r, group[2])
            local blue = readSymbol(r, group[3])
            local alpha = readSymbol(r, group[4])
            px[pos + 1] = ((alpha * 256 + red) * 256 + g) * 256 + blue
            pos += 1
            x += 1
            if x >= xsize then
                x = 0
                y += 1
            end
        elseif g < 256 + NUM_LENGTH_CODES then
            local length = prefixValue(r, g - 256)
            local distCode = prefixValue(r, readSymbol(r, group[5]))
            local dist
            if distCode > 120 then
                dist = distCode - 120
            else
                dist = PLANE[distCode * 2 - 1] + PLANE[distCode * 2] * xsize
                if dist < 1 then
                    dist = 1
                end
            end
            if dist > pos or pos + length > total then
                error("vp8l: bad backward reference")
            end
            for i = pos + 1, pos + length do
                px[i] = px[i - dist]
            end
            pos += length
            x += length
            while x >= xsize do
                x -= xsize
                y += 1
            end
        else
            if not cache then
                error("vp8l: cache symbol without cache")
            end
            while lastCached < pos do
                local p = px[lastCached + 1]
                cache[cacheIndex(p, cacheShift) + 1] = p
                lastCached += 1
            end
            px[pos + 1] = cache[g - 256 - NUM_LENGTH_CODES + 1]
            pos += 1
            x += 1
            if x >= xsize then
                x = 0
                y += 1
            end
        end
        if cache then
            while lastCached < pos do
                local p = px[lastCached + 1]
                cache[cacheIndex(p, cacheShift) + 1] = p
                lastCached += 1
            end
        end
    end
    return px
end

local function avg2(a: number, b: number): number
    return rshift(band(bxor(a, b), 0xFEFEFEFE), 1) + band(a, b)
end

local function addPixels(a: number, b: number): number
    local ag = band(a, 0xFF00FF00) + band(b, 0xFF00FF00)
    local rb = band(a, 0x00FF00FF) + band(b, 0x00FF00FF)
    return bor(band(ag, 0xFF00FF00), band(rb, 0x00FF00FF))
end

local function ch(p: number, shift: number): number
    return band(rshift(p, shift), 0xFF)
end

local function selectPred(l: number, t: number, tl: number): number
    local pL, pT = 0, 0
    for s = 0, 24, 8 do
        local cl, ct, ctl = ch(l, s), ch(t, s), ch(tl, s)
        pL += math.abs(ct - ctl)
        pT += math.abs(cl - ctl)
    end
    return if pL < pT then l else t
end

local function clampAddSubFull(a: number, b: number, c: number): number
    local out = 0
    for s = 24, 0, -8 do
        out = out * 256 + math.clamp(ch(a, s) + ch(b, s) - ch(c, s), 0, 255)
    end
    return out
end

local function clampAddSubHalf(a: number, b: number): number
    local out = 0
    for s = 24, 0, -8 do
        local ca = ch(a, s)
        local d = ca - ch(b, s)
        -- C integer division truncates toward zero.
        local half = if d >= 0 then d // 2 else -(-d // 2)
        out = out * 256 + math.clamp(ca + half, 0, 255)
    end
    return out
end

local function predict(mode: number, l: number, t: number, tr: number, tl: number): number
    if mode == 0 then
        return 0xFF000000
    elseif mode == 1 then
        return l
    elseif mode == 2 then
        return t
    elseif mode == 3 then
        return tr
    elseif mode == 4 then
        return tl
    elseif mode == 5 then
        return avg2(avg2(l, tr), t)
    elseif mode == 6 then
        return avg2(l, tl)
    elseif mode == 7 then
        return avg2(l, t)
    elseif mode == 8 then
        return avg2(tl, t)
    elseif mode == 9 then
        return avg2(t, tr)
    elseif mode == 10 then
        return avg2(avg2(l, tl), avg2(t, tr))
    elseif mode == 11 then
        return selectPred(l, t, tl)
    elseif mode == 12 then
        return clampAddSubFull(l, t, tl)
    end
    return clampAddSubHalf(avg2(l, t), tl)
end

local function inversePredictor(
    px: { number },
    w: number,
    h: number,
    bits: number,
    modes: { number }
)
    local bw = divRoundUp(w, bits)
    local div = POW2[bits + 1]
    for y = 0, h - 1 do
        local row = y * w
        for x = 0, w - 1 do
            local i = row + x + 1
            local pred
            if y == 0 then
                pred = if x == 0 then 0xFF000000 else px[i - 1]
            elseif x == 0 then
                pred = px[i - w]
            else
                local mode = band(rshift(modes[(y // div) * bw + x // div + 1], 8), 0xF)
                if mode == 1 then
                    pred = px[i - 1]
                elseif mode == 2 then
                    pred = px[i - w]
                else
                    pred = predict(mode, px[i - 1], px[i - w], px[i - w + 1], px[i - w - 1])
                end
            end
            px[i] = addPixels(px[i], pred)
        end
    end
end

local function delta(t: number, c: number): number
    if t >= 128 then
        t -= 256
    end
    if c >= 128 then
        c -= 256
    end
    return (t * c) // 32
end

local function inverseColor(px: { number }, w: number, h: number, bits: number, elems: { number })
    local bw = divRoundUp(w, bits)
    local div = POW2[bits + 1]
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local e = elems[(y // div) * bw + x // div + 1]
            local g2r = band(e, 0xFF)
            local g2b = band(rshift(e, 8), 0xFF)
            local r2b = band(rshift(e, 16), 0xFF)
            local i = y * w + x + 1
            local p = px[i]
            local green = ch(p, 8)
            local red = (ch(p, 16) + delta(g2r, green)) % 256
            local blue = (ch(p, 0) + delta(g2b, green) + delta(r2b, red)) % 256
            px[i] = band(p, 0xFF00FF00) + red * 65536 + blue
        end
    end
end

local function addGreen(px: { number })
    for i, p in px do
        local green = ch(p, 8)
        local red = (ch(p, 16) + green) % 256
        local blue = (ch(p, 0) + green) % 256
        px[i] = band(p, 0xFF00FF00) + red * 65536 + blue
    end
end

local function inverseIndexing(
    px: { number },
    w: number,
    h: number,
    packedW: number,
    bits: number,
    palette: { number }
): { number }
    local out = table.create(w * h, 0)
    local n = #palette
    if bits == 0 then
        for i = 1, w * h do
            local k = ch(px[i], 8)
            out[i] = if k < n then palette[k + 1] else 0
        end
        return out
    end
    local per = POW2[bits + 1]
    local bpp = 8 // per
    local mask = POW2[bpp + 1] - 1
    for y = 0, h - 1 do
        for x = 0, w - 1 do
            local packed = ch(px[y * packedW + x // per + 1], 8)
            local k = band(rshift(packed, (x % per) * bpp), mask)
            out[y * w + x + 1] = if k < n then palette[k + 1] else 0
        end
    end
    return out
end

local Vp8l = {}

function Vp8l.decode(src: buffer, offset: number, len: number): (buffer, number, number)
    local p = offset
    local stop = offset + len
    if len >= 20 and buffer.readstring(src, p, 4) == "RIFF" then
        if buffer.readstring(src, p + 8, 4) ~= "WEBP" then
            error("vp8l: not a WebP file")
        end
        p += 12
        local found = false
        while p + 8 <= stop do
            local tag = buffer.readstring(src, p, 4)
            local size = buffer.readu32(src, p + 4)
            if tag == "VP8L" then
                stop = math.min(stop, p + 8 + size)
                p += 8
                found = true
                break
            end
            p += 8 + size + size % 2
        end
        if not found then
            error("vp8l: no VP8L chunk (lossy VP8 is not supported)")
        end
    end
    local r: Reader = { src = src, pos = p, stop = stop, val = 0, nbits = 0 }
    if readBits(r, 8) ~= 0x2F then
        error("vp8l: bad signature")
    end
    local w = readBits(r, 14) + 1
    local h = readBits(r, 14) + 1
    readBits(r, 1) -- alpha_is_used hint
    if readBits(r, 3) ~= 0 then
        error("vp8l: unsupported version")
    end

    local transforms = {}
    local seen = {}
    local xsize = w
    while readBits(r, 1) == 1 do
        local kind = readBits(r, 2)
        if seen[kind] then
            error("vp8l: repeated transform")
        end
        seen[kind] = true
        if kind == 0 or kind == 1 then
            local bits = readBits(r, 3) + 2
            local data = decodeImageStream(r, divRoundUp(xsize, bits), divRoundUp(h, bits), false)
            table.insert(transforms, { kind = kind, bits = bits, data = data, xsize = xsize })
        elseif kind == 2 then
            table.insert(transforms, { kind = 2, xsize = xsize })
        else
            local numColors = readBits(r, 8) + 1
            local palette = decodeImageStream(r, numColors, 1, false)
            for i = 2, numColors do
                palette[i] = addPixels(palette[i], palette[i - 1])
            end
            local bits = if numColors <= 2
                then 3
                elseif numColors <= 4 then 2
                elseif numColors <= 16 then 1
                else 0
            table.insert(transforms, { kind = 3, bits = bits, data = palette, xsize = xsize })
            xsize = divRoundUp(xsize, bits)
        end
    end

    local px = decodeImageStream(r, xsize, h, true)
    for i = #transforms, 1, -1 do
        local t = transforms[i]
        if t.kind == 0 then
            inversePredictor(px, t.xsize, h, t.bits, t.data)
        elseif t.kind == 1 then
            inverseColor(px, t.xsize, h, t.bits, t.data)
        elseif t.kind == 2 then
            addGreen(px)
        else
            px = inverseIndexing(px, t.xsize, h, divRoundUp(t.xsize, t.bits), t.bits, t.data)
        end
    end

    local out = buffer.create(w * h * 4)
    for i = 0, w * h - 1 do
        local v = px[i + 1]
        local o = i * 4
        writeu8(out, o, band(rshift(v, 16), 0xFF))
        writeu8(out, o + 1, band(rshift(v, 8), 0xFF))
        writeu8(out, o + 2, band(v, 0xFF))
        writeu8(out, o + 3, rshift(v, 24))
    end
    return out, w, h
end

return Vp8l
