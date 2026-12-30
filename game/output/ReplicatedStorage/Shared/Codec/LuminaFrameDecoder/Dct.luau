-- Compiled from Luau: ReplicatedStorage/Shared/Codec/LuminaFrameDecoder/Dct.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- JPEG-style lossy decoder, bit-exact with Lumina codec/dct.rs: integer-only fixed-point
-- IDCT and YCbCr -> RGB with floor shifts (`//`), so the frame CRC still matches.
--
-- Body: `[u8 quality][u8 chroma: 0 = 4:4:4, 1 = 4:2:0][tokens]`; planes Y, Cb, Cr padded to
-- multiples of 8; per block a zigzag-varint DC delta, `[run u8][value varint]` per non-zero
-- AC coefficient, then 63 (end of block). Quant tables are rebuilt from quality (IJG).

local readu8 = buffer.readu8
local writeu8 = buffer.writeu8

local EOB = 63

local ZIGZAG = {
    0,
    1,
    8,
    16,
    9,
    2,
    3,
    10,
    17,
    24,
    32,
    25,
    18,
    11,
    4,
    5,
    12,
    19,
    26,
    33,
    40,
    48,
    41,
    34,
    27,
    20,
    13,
    6,
    7,
    14,
    21,
    28,
    35,
    42,
    49,
    56,
    57,
    50,
    43,
    36,
    29,
    22,
    15,
    23,
    30,
    37,
    44,
    51,
    58,
    59,
    52,
    45,
    38,
    31,
    39,
    46,
    53,
    60,
    61,
    54,
    47,
    55,
    62,
    63,
}

local LUMA_Q = {
    16,
    11,
    10,
    16,
    24,
    40,
    51,
    61,
    12,
    12,
    14,
    19,
    26,
    58,
    60,
    55,
    14,
    13,
    16,
    24,
    40,
    57,
    69,
    56,
    14,
    17,
    22,
    29,
    51,
    87,
    80,
    62,
    18,
    22,
    37,
    56,
    68,
    109,
    103,
    77,
    24,
    35,
    55,
    64,
    81,
    104,
    113,
    92,
    49,
    64,
    78,
    87,
    103,
    121,
    120,
    101,
    72,
    92,
    95,
    98,
    112,
    100,
    103,
    99,
}

local CHROMA_Q = {
    17,
    18,
    24,
    47,
    99,
    99,
    99,
    99,
    18,
    21,
    26,
    66,
    99,
    99,
    99,
    99,
    24,
    26,
    56,
    99,
    99,
    99,
    99,
    99,
    47,
    66,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
    99,
}

-- COS[x * 8 + u + 1] = round(4096 * c(u) / 2 * cos((2x + 1) * u * pi / 16)), c(0) = 1 / sqrt 2.
local COS = {
    1448,
    2009,
    1892,
    1703,
    1448,
    1138,
    784,
    400,
    1448,
    1703,
    784,
    -400,
    -1448,
    -2009,
    -1892,
    -1138,
    1448,
    1138,
    -784,
    -2009,
    -1448,
    400,
    1892,
    1703,
    1448,
    400,
    -1892,
    -1138,
    1448,
    1703,
    -784,
    -2009,
    1448,
    -400,
    -1892,
    1138,
    1448,
    -1703,
    -784,
    2009,
    1448,
    -1138,
    -784,
    2009,
    -1448,
    -400,
    1892,
    -1703,
    1448,
    -1703,
    784,
    400,
    -1448,
    2009,
    -1892,
    1138,
    1448,
    -2009,
    1892,
    -1703,
    1448,
    -1138,
    784,
    -400,
}

local Dct = {}

function Dct.quantTable(quality: number, chroma: boolean): { number }
    local q = math.clamp(quality, 1, 100)
    local scale = if q < 50 then 5000 // q else 200 - 2 * q
    local base = if chroma then CHROMA_Q else LUMA_Q
    local out = table.create(64, 0)
    for i = 1, 64 do
        out[i] = math.clamp((base[i] * scale + 50) // 100, 1, 255)
    end
    return out
end

local function clamp255(v: number): number
    if v < 0 then
        return 0
    elseif v > 255 then
        return 255
    end
    return v
end

local function dequant(v: number, q: number): number
    return math.clamp(v * q, -32768, 32767)
end

-- Fixed-point 2-D IDCT of `coef` (natural order, 1-based) into plane bytes.
local function idctBlock(coef: { number }, tmp: { number }, plane: buffer, base: number, pw: number)
    for v = 0, 7 do
        local r = v * 8
        local c0, c1, c2, c3 = coef[r + 1], coef[r + 2], coef[r + 3], coef[r + 4]
        local c4, c5, c6, c7 = coef[r + 5], coef[r + 6], coef[r + 7], coef[r + 8]
        if
            c0 == 0
            and c1 == 0
            and c2 == 0
            and c3 == 0
            and c4 == 0
            and c5 == 0
            and c6 == 0
            and c7 == 0
        then
            for x = 1, 8 do
                tmp[r + x] = 0
            end
        else
            for x = 0, 7 do
                local k = x * 8
                local s = COS[k + 1] * c0
                    + COS[k + 2] * c1
                    + COS[k + 3] * c2
                    + COS[k + 4] * c3
                    + COS[k + 5] * c4
                    + COS[k + 6] * c5
                    + COS[k + 7] * c6
                    + COS[k + 8] * c7
                tmp[r + x + 1] = (s + 256) // 512
            end
        end
    end
    for x = 0, 7 do
        local t0, t1, t2, t3 = tmp[x + 1], tmp[x + 9], tmp[x + 17], tmp[x + 25]
        local t4, t5, t6, t7 = tmp[x + 33], tmp[x + 41], tmp[x + 49], tmp[x + 57]
        for y = 0, 7 do
            local k = y * 8
            local s = COS[k + 1] * t0
                + COS[k + 2] * t1
                + COS[k + 3] * t2
                + COS[k + 4] * t3
                + COS[k + 5] * t4
                + COS[k + 6] * t5
                + COS[k + 7] * t6
                + COS[k + 8] * t7
            writeu8(plane, base + y * pw + x, clamp255((s + 16384) // 32768 + 128))
        end
    end
end

local function decodePlane(
    src: buffer,
    state: { p: number, stop: number },
    w: number,
    h: number,
    q: { number }
): (buffer, number)
    local pw = (w + 7) // 8 * 8
    local ph = (h + 7) // 8 * 8
    local plane = buffer.create(pw * ph)
    local coef = table.create(64, 0)
    local tmp = table.create(64, 0)
    local p = state.p
    local stop = state.stop
    local prevDc = 0

    local function varint(): number
        local z = 0
        local mul = 1
        while true do
            if p >= stop then
                error("dct: truncated varint")
            end
            local b = readu8(src, p)
            p += 1
            z += (b % 128) * mul
            if b < 128 then
                break
            end
            mul *= 128
            if mul > 268435456 then
                error("dct: varint too long")
            end
        end
        if z % 2 == 1 then
            return -(z + 1) // 2
        end
        return z // 2
    end

    for by = 0, ph - 8, 8 do
        for bx = 0, pw - 8, 8 do
            for i = 1, 64 do
                coef[i] = 0
            end
            prevDc = math.clamp(prevDc + varint(), -2048, 2048)
            coef[1] = dequant(prevDc, q[1])
            local hasAc = false
            local k = 1
            while true do
                if p >= stop then
                    error("dct: truncated block")
                end
                local run = readu8(src, p)
                p += 1
                if run == EOB then
                    break
                end
                k += run
                if k > 63 then
                    error("dct: coefficient overflow")
                end
                local zz = ZIGZAG[k + 1]
                coef[zz + 1] = dequant(varint(), q[zz + 1])
                hasAc = true
                k += 1
            end
            local base = by * pw + bx
            if hasAc then
                idctBlock(coef, tmp, plane, base, pw)
            else
                local t = (1448 * coef[1] + 256) // 512
                local v = clamp255((1448 * t + 16384) // 32768 + 128)
                for y = 0, 7 do
                    buffer.fill(plane, base + y * pw, v, 8)
                end
            end
        end
    end
    state.p = p
    return plane, pw
end

function Dct.decode(src: buffer, offset: number, len: number, w: number, h: number): buffer
    if len < 2 then
        error("dct: truncated")
    end
    local quality = readu8(src, offset)
    local subsample = readu8(src, offset + 1) == 1
    local cw = if subsample then (w + 1) // 2 else w
    local ch = if subsample then (h + 1) // 2 else h
    local state = { p = offset + 2, stop = offset + len }
    local yPlane, ypw = decodePlane(src, state, w, h, Dct.quantTable(quality, false))
    local cq = Dct.quantTable(quality, true)
    local cbPlane, cpw = decodePlane(src, state, cw, ch, cq)
    local crPlane = decodePlane(src, state, cw, ch, cq)
    if state.p ~= state.stop then
        error("dct: trailing bytes")
    end
    local out = buffer.create(w * h * 4)
    for y = 0, h - 1 do
        local cy = if subsample then y // 2 else y
        for x = 0, w - 1 do
            local cx = if subsample then x // 2 else x
            local yy = readu8(yPlane, y * ypw + x)
            local cb = readu8(cbPlane, cy * cpw + cx) - 128
            local cr = readu8(crPlane, cy * cpw + cx) - 128
            local o = (y * w + x) * 4
            writeu8(out, o, clamp255(yy + (91881 * cr + 32768) // 65536))
            writeu8(out, o + 1, clamp255(yy + (-22554 * cb - 46802 * cr + 32768) // 65536))
            writeu8(out, o + 2, clamp255(yy + (116130 * cb + 32768) // 65536))
            writeu8(out, o + 3, 255)
        end
    end
    return out
end

return Dct
