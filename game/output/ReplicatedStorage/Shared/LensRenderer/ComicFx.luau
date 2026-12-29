-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/ComicFx.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Comic effects drawn over a resolved target (after Comic.resolve, per row band):
--   * particles as depth-tested halftone discs, with Kirby krackle: black blob clusters
--     stamped from precomputed mask tiles into every particle, whatever emitted it;
--   * speed lines: tapered ink streaks from the screen edges toward the motion's vanishing
--     point while moving fast.
-- Nothing here is evaluated per pixel beyond table lookups: masks, line slots and jitter are
-- built once at load.

local Comic = require(script.Parent.Comic)

local ComicFx = {}

-- Screen-space particle (projectParticles): centre x, y (px), radius (px), 1/w, rgb,
-- coverage, krackle (0 = none, else level in 16ths * 256 + key, key = pick * 16 + tile).
ComicFx.STRIDE = 7

-- Effect inputs carried in the resolve parameters (all optional; absent = off).
export type FxParams = Comic.ResolveParams & {
    speedLines: number?, -- 0..1 speed line intensity
    speedNdcX: number?, -- vanishing point of the motion (-1..1)
    speedNdcY: number?,
    fxTick: number?, -- effect animation tick
}

local INK = 18 + 14 * 256 + 26 * 65536 + 0xFF000000

-- ── Krackle masks ────────────────────────────────────────────────────────────

-- Square tiles over the particle disc (u, v in -1..1). A texel holds 255 at a blob centre
-- falling to 0 at its rim, so one threshold per pixel grows or shrinks every blob with the
-- particle's coverage. Rows / columns are padded by one so edge lookups need no clamp.
local TILE = 64
local TS = TILE + 1
local VARIANTS = 4 -- animation frames per class (cycled by particle age)
local KRACKLE_MIN_PX = 3.5 -- smaller particles are whole black dots or plain
local KRACKLE_FINE_PX = 18 -- from this radius on, a tile of many smaller blobs
local KRACKLE_GAIN = 1.6
-- Share of particles (by seed, out of 16 at level 1) that carry blobs / become black dots:
-- overlapping particles would otherwise merge their blobs into solid black.
local KRACKLE_BLOBBED = 4
local KRACKLE_DOTTED = 3

local seedState = 0x2F6E2B1
local function rand(): number
    seedState = (seedState * 1103515245 + 12345) % 2147483648
    return seedState / 2147483648
end

-- Blob clusters: a main blob trailed by shrinking satellites along a curving path.
local function buildTile(clusters: number, rMin: number, rMax: number): { number }
    local blobs = {}
    for _ = 1, clusters do
        local a = rand() * math.pi * 2
        local d = 0.12 + rand() * 0.5
        local x, y = math.cos(a) * d, math.sin(a) * d
        local r = rMin + rand() * (rMax - rMin)
        table.insert(blobs, { x, y, r })
        local dir = rand() * math.pi * 2
        for _ = 1, 2 + (rand() * 2) // 1 do
            local nr = r * (0.5 + rand() * 0.2)
            dir += (rand() - 0.5) * 1.4
            x += math.cos(dir) * (r + nr) * 1.25
            y += math.sin(dir) * (r + nr) * 1.25
            r = nr
            table.insert(blobs, { x, y, r })
        end
    end
    local field = table.create(TILE * TILE, 0)
    for ty = 0, TILE - 1 do
        local v = (ty + 0.5) / TILE * 2 - 1
        for tx = 0, TILE - 1 do
            local u = (tx + 0.5) / TILE * 2 - 1
            local best = 0
            if u * u + v * v < 0.9 then
                for _, b in blobs do
                    local dx, dy = u - b[1], v - b[2]
                    local s = 1 - math.sqrt(dx * dx + dy * dy) / b[3]
                    if s > best then
                        best = s
                    end
                end
            end
            field[ty * TILE + tx + 1] = best
        end
    end
    return field
end

-- tiles[class][combo + 1]: combo = variant + VARIANTS * rotation (quarter turns).
-- tileRows: per tile row, the first and last texel column holding a blob (u8 pairs; first >
-- last for an empty row), so stamping only walks the pixels under blobs.
local tiles: { { buffer } } = {}
local tileRows: { { buffer } } = {}
for class, spec in { { 1, 0.28, 0.38 }, { 2, 0.16, 0.24 } } do
    tiles[class], tileRows[class] = {}, {}
    for v = 0, VARIANTS - 1 do
        local field = buildTile(spec[1], spec[2], spec[3])
        for rot = 0, 3 do
            local b, rows = buffer.create(TS * TS), buffer.create(TS * 2)
            for ty = 0, TS - 1 do
                buffer.writeu8(rows, ty * 2, 255)
            end
            for ty = 0, TILE - 1 do
                for tx = 0, TILE - 1 do
                    local sx, sy = tx, ty
                    for _ = 1, rot do
                        sx, sy = sy, TILE - 1 - sx
                    end
                    local m = math.clamp((field[sy * TILE + sx + 1] * 255) // 1, 0, 255)
                    buffer.writeu8(b, ty * TS + tx, m)
                    if m > 0 then
                        buffer.writeu8(rows, ty * 2, math.min(buffer.readu8(rows, ty * 2), tx))
                        buffer.writeu8(rows, ty * 2 + 1, tx)
                    end
                end
            end
            tiles[class][v + VARIANTS * rot + 1] = b
            tileRows[class][v + VARIANTS * rot + 1] = rows
        end
    end
end

-- ── Particles ────────────────────────────────────────────────────────────────

-- World-space particles in Lumina's stream layout (LensStream.Fx: x, y, z, radius, colour,
-- coverage, krackle level 0..16, krackle key) -> screen-space list for the band workers,
-- projected once instead of once per band. Particles behind the camera or off screen are
-- dropped. `krackle` false clears every krackle level.
function ComicFx.projectParticles(
    list: { number },
    stride: number,
    P: Comic.ResolveParams,
    W: number,
    H: number,
    krackle: boolean,
    out: { number }
): { number }
    table.clear(out)
    local ex, ey, ez = P.eyeX, P.eyeY, P.eyeZ
    local fx, fy, fz = P.fwdX, P.fwdY, P.fwdZ
    local rx, ry, rz = P.rightX, P.rightY, P.rightZ
    local ux, uy, uz = P.upX, P.upY, P.upZ
    local sx, sy = 0.5 * W / P.tanX, 0.5 * H / P.tanY
    local n = 0
    for k = 1, #list, stride do
        local dx, dy, dz = list[k] - ex, list[k + 1] - ey, list[k + 2] - ez
        local vw = dx * fx + dy * fy + dz * fz
        if vw < 0.3 then
            continue
        end
        local iw = 1 / vw
        local cxs = 0.5 * W + (dx * rx + dy * ry + dz * rz) * iw * sx
        local cys = 0.5 * H - (dx * ux + dy * uy + dz * uz) * iw * sy
        local rp = list[k + 3] * iw * sy
        if rp < 0.35 then
            rp = 0.35
        end
        if
            math.ceil(cys - rp - 0.5) > math.min((cys + rp - 0.5) // 1, H - 1)
            or math.max(math.ceil(cxs - rp - 0.5), 0) > math.min((cxs + rp - 0.5) // 1, W - 1)
        then
            continue
        end
        out[n + 1] = cxs
        out[n + 2] = cys
        out[n + 3] = rp
        out[n + 4] = iw
        out[n + 5] = list[k + 4]
        out[n + 6] = list[k + 5]
        local level = if krackle then list[k + 6] else 0
        out[n + 7] = if level > 0 then level * 256 + list[k + 7] else 0
        n += 7
    end
    return out
end

-- Pixels [s0, s1] of row offset fy2 (squared, px) inside the disc: exactly those with
-- d2 = ((x + 0.5 - cxs)^2 + fy2) / rp^2 < 1 (d2 grows monotonically away from the centre).
local function span(
    cxs: number,
    fy2: number,
    invR2: number,
    rp: number,
    xa: number,
    xb: number
): (number, number)
    local half = math.sqrt(1 - fy2 * invR2) * rp
    local s0 = math.max(math.ceil(cxs - 0.5 - half), xa)
    local s1 = math.min((cxs - 0.5 + half) // 1, xb)
    while s0 > xa and ((s0 - 0.5 - cxs) ^ 2 + fy2) * invR2 < 1 do
        s0 -= 1
    end
    while s0 <= s1 and ((s0 + 0.5 - cxs) ^ 2 + fy2) * invR2 >= 1 do
        s0 += 1
    end
    while s1 < xb and ((s1 + 1.5 - cxs) ^ 2 + fy2) * invR2 < 1 do
        s1 += 1
    end
    while s1 >= s0 and ((s1 + 0.5 - cxs) ^ 2 + fy2) * invR2 >= 1 do
        s1 -= 1
    end
    return s0, s1
end

-- Krackle blobs of one mask tile over the disc (cxs, cys, radius rp px): ink where the blob
-- field clears 1 - coverage * gain (kk = 255 * gain), so every blob shrinks toward the disc
-- edge, and where nothing nearer than 1/w = iw was drawn (iw = 0: sky only).
local function stamp(
    t: Comic.Target,
    cxs: number,
    cys: number,
    rp: number,
    iw: number,
    class: number,
    combo: number,
    kk: number
)
    local W = t.width
    local tile, rows = tiles[class][combo], tileRows[class][combo]
    local iwBuf, out, rowOff = t.iw, t.rgba, t.rowOff
    local ks = TILE * 0.5 / rp
    local ya = math.max(math.ceil(cys - rp - 0.5), t.bandY0)
    local yb = math.min((cys + rp - 0.5) // 1, t.bandY1 - 1)
    local xa = math.max(math.ceil(cxs - rp - 0.5), 0)
    local xb = math.min((cxs + rp - 0.5) // 1, W - 1)
    local invR2 = 1 / (rp * rp)
    for y = ya, yb do
        local fy2 = (y + 0.5 - cys) ^ 2
        if fy2 * invR2 >= 1 then
            continue
        end
        local ty = ((y + 0.5 - cys) * ks + TILE * 0.5) // 1
        local first, last = buffer.readu8(rows, ty * 2), buffer.readu8(rows, ty * 2 + 1)
        if first > last then
            continue
        end
        -- Pixels whose texel column lies in [first, last].
        local s0 = math.max(math.ceil(cxs - 0.5 + (first - TILE * 0.5) / ks), xa)
        local s1 = math.min((cxs - 0.5 + (last + 1 - TILE * 0.5) / ks) // 1, xb)
        local base = ((y - rowOff) * W) * 4
        local tRow = ty * TS + TILE * 0.5
        for x = s0, s1 do
            local m = buffer.readu8(tile, tRow + (x + 0.5 - cxs) * ks // 1)
            if m == 0 then
                continue
            end
            local o = base + x * 4
            local d2 = ((x + 0.5 - cxs) ^ 2 + fy2) * invR2
            if d2 < 1 and m + kk * (1 - d2) > 255 and buffer.readf32(iwBuf, o) <= iw then
                buffer.writeu32(out, o, INK)
            end
        end
    end
end

local blobbed = {}

-- Screen-space particles over a resolved target, depth-tested against geometry. Coverage
-- falls off toward the disc edge and is dithered through the halftone screen ("comic") or
-- thresholded ("cel"). Krackle, for any particle whose level is above 0: some particles (by
-- seed) stamp a blob mask tile scaled to their disc, in a second pass so nearer particles
-- don't break the blobs up; particles too small for blobs are instead, for a few seeds,
-- drawn as black dots.
function ComicFx.drawParticles(t: Comic.Target, P: Comic.ResolveParams, list: { number })
    local n = #list
    if n == 0 then
        return
    end
    local W = t.width
    local dotBuf = Comic.dotScreen(t, P.tanX, P.tanY)
    local cel = P.style == "cel"
    local iwBuf, out, rowOff = t.iw, t.rgba, t.rowOff
    local y0, y1 = t.bandY0, t.bandY1 - 1
    table.clear(blobbed)
    for k = 1, n, 7 do
        local cys, rp = list[k + 1], list[k + 2]
        local ya, yb = math.max(math.ceil(cys - rp - 0.5), y0), math.min((cys + rp - 0.5) // 1, y1)
        if ya > yb then
            continue
        end
        local cxs = list[k]
        local xa = math.max(math.ceil(cxs - rp - 0.5), 0)
        local xb = math.min((cxs + rp - 0.5) // 1, W - 1)
        if xa > xb then
            continue
        end
        local iw = list[k + 3]
        local colour = list[k + 4] + 0xFF000000
        local alpha = list[k + 5]
        local krackle = list[k + 6]
        if krackle > 0 then
            local kLevel = krackle // 256 / 16
            local pick = krackle % 256 // 16
            if rp < KRACKLE_MIN_PX then
                if pick < kLevel * KRACKLE_DOTTED then
                    colour = INK
                end
            elseif pick < kLevel * KRACKLE_BLOBBED then
                table.insert(blobbed, k)
            end
        end
        local invR2 = 1 / (rp * rp)
        for y = ya, yb do
            local fy2 = (y + 0.5 - cys) ^ 2
            if fy2 * invR2 >= 1 then
                continue
            end
            local s0, s1 = span(cxs, fy2, invR2, rp, xa, xb)
            local base = ((y - rowOff) * W) * 4
            if cel then
                for x = s0, s1 do
                    local o = base + x * 4
                    if buffer.readf32(iwBuf, o) > iw then
                        continue
                    end
                    local d2 = ((x + 0.5 - cxs) ^ 2 + fy2) * invR2
                    if alpha * (1 - d2) > 0.35 then
                        buffer.writeu32(out, o, colour)
                    end
                end
            else
                for x = s0, s1 do
                    local o = base + x * 4
                    if buffer.readf32(iwBuf, o) > iw then
                        continue
                    end
                    local d2 = ((x + 0.5 - cxs) ^ 2 + fy2) * invR2
                    if buffer.readf32(dotBuf, o) < alpha * (1 - d2) * 0.5 then
                        buffer.writeu32(out, o, colour)
                    end
                end
            end
        end
    end

    for _, k in blobbed do
        local rp, krackle = list[k + 2], list[k + 6]
        local class = if rp >= KRACKLE_FINE_PX then 2 else 1
        stamp(
            t,
            list[k],
            list[k + 1],
            rp,
            list[k + 3],
            class,
            krackle % 16 + 1,
            255 * KRACKLE_GAIN * (krackle // 256 / 16) * list[k + 5]
        )
    end
end

-- ── Effect jitter ────────────────────────────────────────────────────────────

-- Per-tick jitter for the speed lines: angle (fraction of a slot)
-- and length factor.
local JITTER = 16
local jitterSlot, jitterLen = table.create(JITTER, 0), table.create(JITTER, 0)
for i = 1, JITTER do
    jitterSlot[i] = (rand() - 0.5) * 0.7
    jitterLen[i] = 0.8 + rand() * 0.4
end

-- ── Speed lines ──────────────────────────────────────────────────────────────

-- Line slots around the vanishing point: angle (rad), appearance threshold on the
-- intensity, length and width factors.
local LINES = 84
local lineAngle, lineThresh, lineLen, lineWidth =
    table.create(LINES, 0), table.create(LINES, 0), table.create(LINES, 0), table.create(LINES, 0)
for i = 1, LINES do
    lineAngle[i] = (i - 1 + rand() * 0.8) / LINES * math.pi * 2
    lineThresh[i] = rand() * 0.85
    lineLen[i] = 0.55 + rand() * 0.45
    lineWidth[i] = 1.2 + rand() * 2.6
end
local SLOT = math.pi * 2 / LINES

-- One filled triangle in ink over rows [ya, yb] (pixel centres inside).
local function inkTriangle(
    out: buffer,
    W: number,
    rowOff: number,
    ya: number,
    yb: number,
    ax: number,
    ay: number,
    bx: number,
    by: number,
    cx: number,
    cy: number
)
    local top = math.max(math.ceil(math.min(ay, by, cy) - 0.5), ya)
    local bottom = math.min((math.max(ay, by, cy) - 0.5) // 1, yb)
    for y = top, bottom do
        local py = y + 0.5
        local lo, hi = math.huge, -math.huge
        -- Edge crossings of the row (each edge spanning py contributes one x).
        if (ay <= py) ~= (by <= py) then
            local x = ax + (py - ay) / (by - ay) * (bx - ax)
            lo, hi = math.min(lo, x), math.max(hi, x)
        end
        if (by <= py) ~= (cy <= py) then
            local x = bx + (py - by) / (cy - by) * (cx - bx)
            lo, hi = math.min(lo, x), math.max(hi, x)
        end
        if (cy <= py) ~= (ay <= py) then
            local x = cx + (py - cy) / (ay - cy) * (ax - cx)
            lo, hi = math.min(lo, x), math.max(hi, x)
        end
        local x0 = math.max(math.ceil(lo - 0.5), 0)
        local x1 = math.min((hi - 0.5) // 1, W - 1)
        if x0 > x1 and hi > lo - 1 then
            -- Thinner than a pixel: keep the line continuous.
            local x = math.clamp(((lo + hi) * 0.5) // 1, 0, W - 1)
            x0, x1 = x, x
        end
        local base = (y - rowOff) * W * 4
        for x = x0, x1 do
            buffer.writeu32(out, base + x * 4, INK)
        end
    end
end

-- Tapered ink streaks from beyond the screen edge toward the vanishing point
-- (P.speedNdcX / speedNdcY, -1..1); `P.speedLines` (0..1) sets how many there are, how far
-- in they reach and how thick they are. Only the outer part of the frame is touched.
function ComicFx.speedLines(t: Comic.Target, P: FxParams)
    local level = P.speedLines
    if not level or level <= 0.01 then
        return
    end
    local W, H = t.width, t.height
    local vx = W * 0.5 * (1 + (P.speedNdcX or 0))
    local vy = H * 0.5 * (1 - (P.speedNdcY or 0))
    local tick = (P.fxTick or 0) // 1
    local scale = H / 720
    local reach = 0.12 + 0.3 * level -- fraction of the distance to the edge
    local ya, yb = t.bandY0, t.bandY1 - 1
    local out, rowOff = t.rgba, t.rowOff
    for i = 1, LINES do
        if lineThresh[i] >= level then
            continue
        end
        local j = (i * 7 + tick * 5) % JITTER + 1
        -- Every tick a few lines drop out, so the streaks flicker.
        if (i + tick * 3) % 9 == 0 then
            continue
        end
        local a = lineAngle[i] + jitterSlot[j] * SLOT
        local dx, dy = math.cos(a), math.sin(a)
        -- Distance from the vanishing point to the frame edge along the line.
        local edgeX = if dx > 1e-6 then (W - vx) / dx elseif dx < -1e-6 then -vx / dx else math.huge
        local edgeY = if dy > 1e-6 then (H - vy) / dy elseif dy < -1e-6 then -vy / dy else math.huge
        local edge = math.min(edgeX, edgeY)
        local tipD = edge * (1 - reach * lineLen[i] * jitterLen[j])
        local baseD = edge + 4
        local w = lineWidth[i] * scale * (0.45 + 0.75 * level)
        local tx, ty = vx + dx * tipD, vy + dy * tipD
        local bx, by = vx + dx * baseD, vy + dy * baseD
        local nx, ny = -dy * w, dx * w
        inkTriangle(out, W, rowOff, ya, yb, tx, ty, bx + nx, by + ny, bx - nx, by - ny)
    end
end

return ComicFx
