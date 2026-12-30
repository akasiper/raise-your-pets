-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/Comic.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Comic shading (Lens Renderer deferred pipeline).
--
-- Geometry pass: clip-space triangles -> per-pixel G-buffer
--   iw    f32  1 / view depth (0 = sky; affine in screen space, so exact per pixel)
--   alb   u32  packed RGB albedo
--   lit   u8   sun light 0..255 (lambert * baked sun visibility, Gouraud)
--   id    u8   object id (0 sky, 1 terrain, 2+ props) for ink silhouettes
-- Resolve pass: sun-direction shadows reconstructed from depth, then light bands
-- become comic tones: flat lit, halftone dots, crosshatch, cross-crosshatch; ink
-- outlines from depth jumps, id changes and terrain creases; comic sky with a sun.
-- The style lives in the lighting itself, not in an overlay.

local Comic = {}

-- Luau clients look these up on every pixel; locals keep the inner loops on the fast path.
local readf32, writef32 = buffer.readf32, buffer.writef32
local readu32, writeu32 = buffer.readu32, buffer.writeu32
local readu8, writeu8 = buffer.readu8, buffer.writeu8
local readu16, writeu16 = buffer.readu16, buffer.writeu16
local bitExtract, bitRshift, bitBand = bit32.extract, bit32.rshift, bit32.band

Comic.NEAR_W = 0.05
Comic.HALFTONE_CELL = 4
Comic.HATCH_PERIOD = 4
Comic.LIT = 0.6
Comic.HALFTONE = 0.36
Comic.HATCH = 0.16
Comic.AMBIENT = 0.1

-- Print effects layered on the comic tones (bit flags; ResolveParams.shading, default all).
-- With none set the frame is the plain comic look.
Comic.SHADE_HUE = 1 -- shadows drift cool (blue / violet), lights warm
Comic.SHADE_BENDAY = 2 -- coloured halftone dots in the lighter half of the dot band
Comic.SHADE_MISREG = 4 -- colour plates printed off register, in the surface's complementary hues
Comic.SHADE_STIPPLE = 8 -- blue-noise stipple between the cross-hatch lines
Comic.SHADE_CONTOUR = 16 -- a hatch tier whose lines follow each triangle's orientation
Comic.SHADE_GRAIN = 32 -- paper grain specks in the light tones
Comic.SHADE_RIM = 64 -- bright rim inside silhouettes against the sky or far ground
Comic.SHADING_ALL = 127
Comic.SHADING_FLAGS = {
    hueShift = 1,
    benDay = 2,
    misregister = 4,
    stipple = 8,
    contour = 16,
    grain = 32,
    rim = 64,
}
-- Palette slot 0: the paper a misregistered colour layer leaves bare (geometry never uses it).
Comic.PAPER = 240 + 232 * 256 + 214 * 65536

export type Target = {
    width: number,
    height: number,
    iw: buffer,
    -- u32 per pixel: palette index | light << 8 | contour bucket << 16 | object id << 19
    attr: buffer, -- (plus 8 bytes of padding for the misregistered colour reads)
    rgba: buffer,
    fragments: number,
    triangles: number,
    depthBias: number, -- scales 1/w (< 1 pushes geometry back, e.g. the far planet)
    palette: { number }, -- palette index (0-based, stored at +1) -> packed RGB
    paletteOf: { [number]: number }, -- packed RGB -> palette index
    rowMin: number, -- rows rasterized (inclusive); a band plus one row each side for ink
    rowMax: number,
    bandY0: number, -- rows resolved: [bandY0, bandY1)
    bandY1: number,
    rowOff: number, -- first stored row: per-pixel buffers hold rows [rowOff, rowOff + n / width)
    contourOn: boolean?, -- rasterise contour-hatch buckets (SHADE_CONTOUR)
    geoTop: number, -- rows outside [geoTop, geoBottom] hold no geometry this frame
    geoBottom: number,
    iwMin: number, -- 1/w range of the triangles drawn this frame (colour LUT buckets in use)
    iwMax: number,
    tileCols: number,
    tileH: number, -- rows per depth tile this frame
    tileWait: number, -- frames until the other tile height is tried again
    tileTrial: boolean, -- this frame tries the other tile height
    tileSeen: number, -- fragments of the frame before the trial
    tileFloor: { number },
    tileProbe: { number },
}

local ATTR_PAD = 8

-- Depth tiles: per TILE_W x tileH pixels, a 1/w that every pixel of the tile has reached
-- (`tileFloor`) and the byte offset of a pixel that was far away when last asked (`tileProbe`).
-- 1/w only grows while a frame is drawn, so a floor stays true. The tile is searched again only
-- once the probe pixel was covered by something nearer than what asks.
local TILE_W = 32
-- Tall tiles keep the number of tiles per triangle low. Where much of the ground hides behind
-- nearer ground (a far valley seen edge-on), short tiles reject far more of it.
local TILE_TALL, TILE_SHORT = 32, 4
-- Short tiles are tried once a frame tested this many fragments per pixel, and kept when they
-- save this share of them. Either height gives the same pixels.
local TRY_OVERDRAW, KEEP_SHARE = 4, 0.88
local RETRY_FRAMES, RECHECK_FRAMES = 30, 60

local function chooseTiles(t: Target)
    local seen = t.fragments
    if t.tileTrial then
        t.tileTrial = false
        local short = t.tileH == TILE_SHORT
        local tall, low = if short then t.tileSeen else seen, if short then seen else t.tileSeen
        if low < tall * KEEP_SHARE then
            t.tileH, t.tileWait = TILE_SHORT, RECHECK_FRAMES
        else
            t.tileH, t.tileWait = TILE_TALL, RETRY_FRAMES
        end
    elseif t.tileWait > 0 then
        t.tileWait -= 1
    elseif t.tileH == TILE_SHORT then
        t.tileH, t.tileTrial, t.tileSeen = TILE_TALL, true, seen
    elseif seen > TRY_OVERDRAW * t.width * (t.rowMax - t.rowMin + 1) then
        t.tileH, t.tileTrial, t.tileSeen = TILE_SHORT, true, seen
    end
end

local function resetTiles(t: Target)
    local floors, probes = t.tileFloor, t.tileProbe
    local cols, tileH = t.tileCols, t.tileH
    local rows = (t.rowMax - t.rowOff) // tileH
    for ty = 0, rows do
        for tx = 0, cols - 1 do
            local k = ty * cols + tx + 1
            floors[k] = 0
            probes[k] = (ty * tileH * t.width + tx * TILE_W) * 4
        end
    end
end

-- True when nothing at 1/w <= iw can show anywhere in the pixel box (inside the target's rows).
local function hidden(
    t: Target,
    x0: number,
    x1: number,
    y0: number,
    y1: number,
    iw: number
): boolean
    local floors, probes, cols, iwBuf = t.tileFloor, t.tileProbe, t.tileCols, t.iw
    local tileH = t.tileH
    local tx0, tx1 = x0 // TILE_W, x1 // TILE_W
    local rowOff = t.rowOff
    for ty = (y0 - rowOff) // tileH, (y1 - rowOff) // tileH do
        for k = ty * cols + tx0 + 1, ty * cols + tx1 + 1 do
            if floors[k] >= iw then
                continue
            end
            if readf32(iwBuf, probes[k]) < iw then
                return false
            end
            -- That pixel was covered: look for another one, or find the tile's new floor.
            local W = t.width
            local left = (k - 1 - ty * cols) * TILE_W
            local right = math.min(left + TILE_W, W) - 1
            local floor = math.huge
            for y = ty * tileH, math.min(ty * tileH + tileH - 1, t.rowMax - rowOff) do
                for o = (y * W + left) * 4, (y * W + right) * 4, 4 do
                    local v = readf32(iwBuf, o)
                    if v < floor then
                        if v < iw then
                            probes[k] = o
                            return false
                        end
                        floor = v
                    end
                end
            end
            floors[k] = floor
        end
    end
    return true
end
Comic.hidden = hidden

function Comic.newTarget(width: number, height: number): Target
    local n = width * height
    return {
        width = width,
        height = height,
        iw = buffer.create(n * 4),
        attr = buffer.create(n * 4 + ATTR_PAD),
        rgba = buffer.create(n * 4),
        fragments = 0,
        triangles = 0,
        depthBias = 1,
        palette = { Comic.PAPER },
        paletteOf = { [Comic.PAPER] = 0 },
        rowMin = 0,
        rowMax = height - 1,
        bandY0 = 0,
        bandY1 = height,
        rowOff = 0,
        geoTop = 0,
        geoBottom = -1,
        iwMin = math.huge,
        iwMax = 0,
        tileCols = (width + TILE_W - 1) // TILE_W,
        tileH = TILE_TALL,
        tileWait = 0,
        tileTrial = false,
        tileSeen = 0,
        tileFloor = {},
        tileProbe = {},
    }
end

-- Target that only stores the rows a band worker touches (its band plus one ink row each
-- side), so memory and per-frame clears scale with the band instead of the whole frame.
function Comic.newBandTarget(width: number, height: number, y0: number, y1: number): Target
    local rowMin, rowMax = math.max(y0 - 1, 0), math.min(y1, height - 1)
    local n = width * (rowMax - rowMin + 1)
    return {
        width = width,
        height = height,
        iw = buffer.create(n * 4),
        attr = buffer.create(n * 4 + ATTR_PAD),
        rgba = buffer.create(n * 4),
        fragments = 0,
        triangles = 0,
        depthBias = 1,
        palette = { Comic.PAPER },
        paletteOf = { [Comic.PAPER] = 0 },
        rowMin = rowMin,
        rowMax = rowMax,
        bandY0 = y0,
        bandY1 = y1,
        rowOff = rowMin,
        geoTop = 0,
        geoBottom = -1,
        iwMin = math.huge,
        iwMax = 0,
        tileCols = (width + TILE_W - 1) // TILE_W,
        tileH = TILE_TALL,
        tileWait = 0,
        tileTrial = false,
        tileSeen = 0,
        tileFloor = {},
        tileProbe = {},
    }
end

-- Restrict rendering to rows [y0, y1) (parallel band workers). Ink needs the rows just
-- outside the band, so those are rasterized too.
function Comic.setBand(t: Target, y0: number, y1: number)
    t.bandY0, t.bandY1 = y0, y1
    t.rowMin, t.rowMax = math.max(y0 - 1, 0), math.min(y1, t.height - 1)
end

function Comic.begin(t: Target)
    buffer.fill(t.iw, 0, 0)
    buffer.fill(t.attr, 0, 0)
    t.geoTop, t.geoBottom = math.huge, -1
    t.iwMin, t.iwMax = math.huge, 0
    chooseTiles(t)
    t.fragments = 0
    t.triangles = 0
    resetTiles(t)
end

function Comic.pack(r: number, g: number, b: number): number
    return r + g * 256 + b * 65536
end

-- Palette slot for a packed albedo (at most 256 distinct colours per target).
function Comic.paletteIndex(t: Target, albedo: number): number
    local i = t.paletteOf[albedo]
    if i then
        return i
    end
    local n = #t.palette
    if n >= 256 then
        return 0
    end
    t.palette[n + 1] = albedo
    t.paletteOf[albedo] = n
    return n
end

local TAN_22, TAN_67 = math.tan(math.pi / 8), math.tan(3 * math.pi / 8)

-- Screen-space triangle (pixels, 1/w, light 0..255) into the G-buffer. Counter-clockwise
-- in NDC (clockwise on screen with y down) is front facing; others are culled.
-- Rows are walked as exact spans, so no time is spent on pixels outside the triangle.
local function raster(
    t: Target,
    x0: number,
    y0: number,
    iw0: number,
    l0: number,
    x1: number,
    y1: number,
    iw1: number,
    l1: number,
    x2: number,
    y2: number,
    iw2: number,
    l2: number,
    mat: number,
    id: number
)
    local area = (x2 - x0) * (y1 - y0) - (y2 - y0) * (x1 - x0)
    if area <= 1e-9 then
        return
    end
    local width = t.width
    local minX = math.floor(math.min(x0, x1, x2))
    local maxX = math.ceil(math.max(x0, x1, x2))
    local minY = math.floor(math.min(y0, y1, y2))
    local maxY = math.ceil(math.max(y0, y1, y2))
    local thin = maxX - minX + maxY - minY > area * 1000
    if minX < 0 then
        minX = 0
    end
    if maxX > width - 1 then
        maxX = width - 1
    end
    if minY < t.rowMin then
        minY = t.rowMin
    end
    if maxY > t.rowMax then
        maxY = t.rowMax
    end
    if minX > maxX or minY > maxY then
        return
    end
    local iwHi = math.max(iw0, iw1, iw2)
    -- Behind what is already drawn there: no pixel of it can show. The margin covers pixels taken
    -- up to 1e-7 outside an edge, whose 1/w is a little over iwHi; only a sliver (`thin`) could
    -- exceed the margin.
    if not thin and hidden(t, minX, maxX, minY, maxY, iwHi * 1.0001) then
        return
    end
    if minY < t.geoTop then
        t.geoTop = minY
    end
    if maxY > t.geoBottom then
        t.geoBottom = maxY
    end
    local iwLo = math.min(iw0, iw1, iw2)
    if iwLo < t.iwMin then
        t.iwMin = iwLo
    end
    if iwHi > t.iwMax then
        t.iwMax = iwHi
    end
    local invArea = 1 / area
    local a0, b0 = y2 - y1, x1 - x2
    local a1, b1 = y0 - y2, x2 - x0
    local a2, b2 = y1 - y0, x0 - x1
    local sx, sy = minX + 0.5, minY + 0.5
    local row0 = (sx - x1) * a0 + (sy - y1) * b0
    local row1 = (sx - x2) * a1 + (sy - y2) * b1
    local row2 = (sx - x0) * a2 + (sy - y0) * b2
    -- Plane gradients for 1/w and light (affine in screen space).
    local dIwX = (a0 * iw0 + a1 * iw1 + a2 * iw2) * invArea
    local dIwY = (b0 * iw0 + b1 * iw1 + b2 * iw2) * invArea
    local dLX = (a0 * l0 + a1 * l1 + a2 * l2) * invArea
    local dLY = (b0 * l0 + b1 * l1 + b2 * l2) * invArea
    -- +0.5 rounds light to the nearest byte; weights are in [0, 1] inside the triangle.
    local iwRow = (row0 * iw0 + row1 * iw1 + row2 * iw2) * invArea
    local lRow = (row0 * l0 + row1 * l1 + row2 * l2) * invArea + 0.5
    local r0 = if a0 ~= 0 then 1 / a0 else 0
    local r1 = if a1 ~= 0 then 1 / a1 else 0
    local r2 = if a2 ~= 0 then 1 / a2 else 0
    local span = maxX - minX

    local iwBuf, attrBuf = t.iw, t.attr
    local base = mat + id * 524288
    if t.contourOn then
        -- The 1/w gradient is the projected surface normal: contour lines run across it
        -- (lines of equal depth), in one of 4 orientations (mod 180 degrees; neighbouring
        -- facets of a curved surface mostly share one, so lines run on across them).
        local ax, ay = math.abs(dIwX), math.abs(dIwY)
        if ay > ax * TAN_22 then
            -- Buckets (as bits 16-18): 0 = 0, 2 = 45, 4 = 90, 6 = 135 degrees.
            base += if ay > ax * TAN_67
                then 262144
                elseif (dIwX < 0) == (dIwY < 0) then 131072
                else 393216
        end
    end
    local written = 0
    local rowIdx = (minY - t.rowOff) * width + minX
    -- Span [lo, hi] (offsets from minX) inside all three edges. A pixel centre exactly on an
    -- edge belongs to one side only (excluded where a > 0), so shared edges draw once.
    -- Edges with a > 0 bound the span on the left, edges with a < 0 on the right. Which is which
    -- holds for the whole triangle, so each of the six patterns has its own loop without tests.
    -- Only a triangle with a horizontal edge (a == 0) takes the general loop.
    if a0 == 0 or a1 == 0 or a2 == 0 then
        for _ = minY, maxY do
            local lo, hi = 0, span
            if a0 > 0 then
                local k = -row0 * r0 + 1e-7
                if k > lo then
                    lo = math.ceil(k)
                end
            elseif a0 < 0 then
                local k = -row0 * r0 + 1e-7
                if k < hi then
                    hi = math.floor(k)
                end
            elseif row0 < 0 then
                hi = -1
            end
            if a1 > 0 then
                local k = -row1 * r1 + 1e-7
                if k > lo then
                    lo = math.ceil(k)
                end
            elseif a1 < 0 then
                local k = -row1 * r1 + 1e-7
                if k < hi then
                    hi = math.floor(k)
                end
            elseif row1 < 0 then
                hi = -1
            end
            if a2 > 0 then
                local k = -row2 * r2 + 1e-7
                if k > lo then
                    lo = math.ceil(k)
                end
            elseif a2 < 0 then
                local k = -row2 * r2 + 1e-7
                if k < hi then
                    hi = math.floor(k)
                end
            elseif row2 < 0 then
                hi = -1
            end
            if lo <= hi then
                local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                    if iwv > readf32(iwBuf, o) then
                        writef32(iwBuf, o, iwv)
                        writeu32(attrBuf, o, base + lv // 1 * 256)
                    end
                    iwv += dIwX
                    lv += dLX
                end
                written += hi - lo + 1
            end
            row0 += b0
            row1 += b1
            row2 += b2
            iwRow += dIwY
            lRow += dLY
            rowIdx += width
        end
    elseif a0 > 0 then
        if a1 > 0 then
            for _ = minY, maxY do
                local lo = math.max(math.ceil(math.max(-row0 * r0, -row1 * r1) + 1e-7), 0)
                local hi = math.min(math.floor(-row2 * r2 + 1e-7), span)
                if lo <= hi then
                    local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                    for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                        if iwv > readf32(iwBuf, o) then
                            writef32(iwBuf, o, iwv)
                            writeu32(attrBuf, o, base + lv // 1 * 256)
                        end
                        iwv += dIwX
                        lv += dLX
                    end
                    written += hi - lo + 1
                end
                row0 += b0
                row1 += b1
                row2 += b2
                iwRow += dIwY
                lRow += dLY
                rowIdx += width
            end
        elseif a2 > 0 then
            for _ = minY, maxY do
                local lo = math.max(math.ceil(math.max(-row0 * r0, -row2 * r2) + 1e-7), 0)
                local hi = math.min(math.floor(-row1 * r1 + 1e-7), span)
                if lo <= hi then
                    local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                    for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                        if iwv > readf32(iwBuf, o) then
                            writef32(iwBuf, o, iwv)
                            writeu32(attrBuf, o, base + lv // 1 * 256)
                        end
                        iwv += dIwX
                        lv += dLX
                    end
                    written += hi - lo + 1
                end
                row0 += b0
                row1 += b1
                row2 += b2
                iwRow += dIwY
                lRow += dLY
                rowIdx += width
            end
        else
            for _ = minY, maxY do
                local lo = math.max(math.ceil(-row0 * r0 + 1e-7), 0)
                local hi = math.min(math.floor(math.min(-row1 * r1, -row2 * r2) + 1e-7), span)
                if lo <= hi then
                    local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                    for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                        if iwv > readf32(iwBuf, o) then
                            writef32(iwBuf, o, iwv)
                            writeu32(attrBuf, o, base + lv // 1 * 256)
                        end
                        iwv += dIwX
                        lv += dLX
                    end
                    written += hi - lo + 1
                end
                row0 += b0
                row1 += b1
                row2 += b2
                iwRow += dIwY
                lRow += dLY
                rowIdx += width
            end
        end
    elseif a1 < 0 then
        for _ = minY, maxY do
            local lo = math.max(math.ceil(-row2 * r2 + 1e-7), 0)
            local hi = math.min(math.floor(math.min(-row0 * r0, -row1 * r1) + 1e-7), span)
            if lo <= hi then
                local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                    if iwv > readf32(iwBuf, o) then
                        writef32(iwBuf, o, iwv)
                        writeu32(attrBuf, o, base + lv // 1 * 256)
                    end
                    iwv += dIwX
                    lv += dLX
                end
                written += hi - lo + 1
            end
            row0 += b0
            row1 += b1
            row2 += b2
            iwRow += dIwY
            lRow += dLY
            rowIdx += width
        end
    elseif a2 > 0 then
        for _ = minY, maxY do
            local lo = math.max(math.ceil(math.max(-row1 * r1, -row2 * r2) + 1e-7), 0)
            local hi = math.min(math.floor(-row0 * r0 + 1e-7), span)
            if lo <= hi then
                local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                    if iwv > readf32(iwBuf, o) then
                        writef32(iwBuf, o, iwv)
                        writeu32(attrBuf, o, base + lv // 1 * 256)
                    end
                    iwv += dIwX
                    lv += dLX
                end
                written += hi - lo + 1
            end
            row0 += b0
            row1 += b1
            row2 += b2
            iwRow += dIwY
            lRow += dLY
            rowIdx += width
        end
    else
        for _ = minY, maxY do
            local lo = math.max(math.ceil(-row1 * r1 + 1e-7), 0)
            local hi = math.min(math.floor(math.min(-row0 * r0, -row2 * r2) + 1e-7), span)
            if lo <= hi then
                local iwv, lv = iwRow + dIwX * lo, lRow + dLX * lo
                for o = (rowIdx + lo) * 4, (rowIdx + hi) * 4, 4 do
                    if iwv > readf32(iwBuf, o) then
                        writef32(iwBuf, o, iwv)
                        writeu32(attrBuf, o, base + lv // 1 * 256)
                    end
                    iwv += dIwX
                    lv += dLX
                end
                written += hi - lo + 1
            end
            row0 += b0
            row1 += b1
            row2 += b2
            iwRow += dIwY
            lRow += dLY
            rowIdx += width
        end
    end
    t.fragments += written
end

Comic.rasterScreen = raster

-- One clip-space vertex: x, y, w (z is unused: depth is 1/w) and light 0..255.
local function project(t: Target, cx: number, cy: number, cw: number): (number, number, number)
    local iw = 1 / cw
    return (cx * iw + 1) * 0.5 * t.width, (1 - cy * iw) * 0.5 * t.height, iw * t.depthBias
end

local clipPoly = table.create(16, 0)
local clipOut = table.create(16, 0)

-- Clip-space triangle with per-vertex light (0..255) and packed albedo. Back faces
-- (clockwise on screen) are culled; the near plane w = NEAR_W is clipped; side planes
-- are a guard band (screen clamp).
function Comic.triangle(
    t: Target,
    ax: number,
    ay: number,
    aw: number,
    al: number,
    bx: number,
    by: number,
    bw: number,
    bl: number,
    cx: number,
    cy: number,
    cw: number,
    cl: number,
    albedo: number,
    id: number
)
    Comic.triangleMat(
        t,
        ax,
        ay,
        aw,
        al,
        bx,
        by,
        bw,
        bl,
        cx,
        cy,
        cw,
        cl,
        Comic.paletteIndex(t, albedo),
        id
    )
end

-- Same as triangle, with a palette index from Comic.paletteIndex.
function Comic.triangleMat(
    t: Target,
    ax: number,
    ay: number,
    aw: number,
    al: number,
    bx: number,
    by: number,
    bw: number,
    bl: number,
    cx: number,
    cy: number,
    cw: number,
    cl: number,
    mat: number,
    id: number
)
    if (ax > aw and bx > bw and cx > cw) or (ax < -aw and bx < -bw and cx < -cw) then
        return
    end
    if (ay > aw and by > bw and cy > cw) or (ay < -aw and by < -bw and cy < -cw) then
        return
    end
    local near = Comic.NEAR_W
    t.triangles += 1
    if aw >= near and bw >= near and cw >= near then
        local hw, hh, bias = t.width * 0.5, t.height * 0.5, t.depthBias
        local i0, i1, i2 = 1 / aw, 1 / bw, 1 / cw
        raster(
            t,
            (ax * i0 + 1) * hw,
            (1 - ay * i0) * hh,
            i0 * bias,
            al,
            (bx * i1 + 1) * hw,
            (1 - by * i1) * hh,
            i1 * bias,
            bl,
            (cx * i2 + 1) * hw,
            (1 - cy * i2) * hh,
            i2 * bias,
            cl,
            mat,
            id
        )
        return
    end
    if aw < near and bw < near and cw < near then
        return
    end
    -- Sutherland–Hodgman against w >= near on (x, y, w, light) quads.
    local p = clipPoly
    p[1], p[2], p[3], p[4] = ax, ay, aw, al
    p[5], p[6], p[7], p[8] = bx, by, bw, bl
    p[9], p[10], p[11], p[12] = cx, cy, cw, cl
    local n = 0
    for i = 0, 2 do
        local j = (i + 1) % 3
        local oi, oj = i * 4, j * 4
        local wi, wj = p[oi + 3], p[oj + 3]
        local inI, inJ = wi >= near, wj >= near
        if inI then
            clipOut[n * 4 + 1], clipOut[n * 4 + 2], clipOut[n * 4 + 3], clipOut[n * 4 + 4] =
                p[oi + 1], p[oi + 2], wi, p[oi + 4]
            n += 1
        end
        if inI ~= inJ then
            local s = (near - wi) / (wj - wi)
            clipOut[n * 4 + 1] = p[oi + 1] + (p[oj + 1] - p[oi + 1]) * s
            clipOut[n * 4 + 2] = p[oi + 2] + (p[oj + 2] - p[oi + 2]) * s
            clipOut[n * 4 + 3] = near
            clipOut[n * 4 + 4] = p[oi + 4] + (p[oj + 4] - p[oi + 4]) * s
            n += 1
        end
    end
    if n < 3 then
        return
    end
    local q = clipOut
    local x0, y0, i0 = project(t, q[1], q[2], q[3])
    for k = 1, n - 2 do
        local o1, o2 = k * 4, (k + 1) * 4
        local x1, y1, i1 = project(t, q[o1 + 1], q[o1 + 2], q[o1 + 3])
        local x2, y2, i2 = project(t, q[o2 + 1], q[o2 + 2], q[o2 + 3])
        raster(t, x0, y0, i0, q[4], x1, y1, i1, q[o1 + 4], x2, y2, i2, q[o2 + 4], mat, id)
    end
end

-- Shadow caster for the resolve pass: ellipsoid ("sphere") or oriented box.
-- Axes are unit vectors; hx/hy/hz are semi-extents along them.
export type Caster = {
    kind: string,
    id: number,
    px: number,
    py: number,
    pz: number,
    ux: number,
    uy: number,
    uz: number,
    vx: number,
    vy: number,
    vz: number,
    wx: number,
    wy: number,
    wz: number,
    hx: number,
    hy: number,
    hz: number,
    reach: number,
}

export type ResolveParams = {
    eyeX: number,
    eyeY: number,
    eyeZ: number,
    fwdX: number,
    fwdY: number,
    fwdZ: number,
    rightX: number,
    rightY: number,
    rightZ: number,
    upX: number,
    upY: number,
    upZ: number,
    tanX: number,
    tanY: number,
    sunX: number,
    sunY: number,
    sunZ: number, -- unit, toward the sun
    skyUpX: number,
    skyUpY: number,
    skyUpZ: number, -- planet up at the camera
    atmosphere: number, -- 1 on the surface .. 0 in space
    planetRadius: number?, -- m; planet centre is the world origin (atmosphere halo from space)
    sunCos: number, -- cos of the sun disc angular radius
    fogStart: number,
    fogEnd: number,
    casters: { Caster },
    shadowRange: number,
    style: string?, -- "comic" (default) or "cel"
    shading: number?, -- Comic.SHADE_* flags (default Comic.SHADING_ALL)
}

-- Ray (origin p, unit dir L) vs caster: true when the ray toward the sun is blocked.
local function blocks(
    c: Caster,
    x: number,
    y: number,
    z: number,
    lx: number,
    ly: number,
    lz: number
): boolean
    local dx, dy, dz = x - c.px, y - c.py, z - c.pz
    -- Into the caster's local frame.
    local ox = (dx * c.ux + dy * c.uy + dz * c.uz) / c.hx
    local oy = (dx * c.vx + dy * c.vy + dz * c.vz) / c.hy
    local oz = (dx * c.wx + dy * c.wy + dz * c.wz) / c.hz
    local rx = (lx * c.ux + ly * c.uy + lz * c.uz) / c.hx
    local ry = (lx * c.vx + ly * c.vy + lz * c.vz) / c.hy
    local rz = (lx * c.wx + ly * c.wy + lz * c.wz) / c.hz
    if c.kind == "box" then
        local tmin, tmax = 1e-3, math.huge
        for axis = 1, 3 do
            local o = if axis == 1 then ox elseif axis == 2 then oy else oz
            local r = if axis == 1 then rx elseif axis == 2 then ry else rz
            if math.abs(r) < 1e-9 then
                if o < -1 or o > 1 then
                    return false
                end
            else
                local t1, t2 = (-1 - o) / r, (1 - o) / r
                if t1 > t2 then
                    t1, t2 = t2, t1
                end
                tmin = math.max(tmin, t1)
                tmax = math.min(tmax, t2)
                if tmin > tmax then
                    return false
                end
            end
        end
        return true
    end
    local a = rx * rx + ry * ry + rz * rz
    local b = ox * rx + oy * ry + oz * rz
    local cc = ox * ox + oy * oy + oz * oz - 1
    if cc <= 0 then
        return false -- the point is on/in the caster itself
    end
    if b >= 0 then
        return false -- caster behind the point (away from the sun)
    end
    return b * b - a * cc > 0
end

-- Screen-constant tables (depend only on resolution and field of view).
type Tables = {
    tanX: number,
    tanY: number,
    ndcX: { number },
    ndcY: { number },
    invLen: buffer, -- f32 per pixel: 1 / |ray| for the unnormalised view ray
    dot: buffer, -- f32 per pixel: squared distance to the rotated halftone dot centre
    dotLit: buffer, -- u8 per pixel: halftone dot is inked when the light byte is below this
    hatch: buffer, -- u8 per pixel: bit0 "/" line, bit1 "\" line
    patterns: { [number]: Pattern }, -- per pattern-flag set
}

-- Per-pixel shade rows for one set of pattern flags: the shade code of a pixel is
-- lut[row * 256 + l].
type Pattern = {
    row: buffer, -- u32 per pixel: its row base (row * 256) in lut
    rows: number,
    lut: buffer,
    contour: buffer, -- u8 per pixel: bit b set where the pixel is on contour bucket b's lines
}

-- Light byte (0..255) -> tone, the comic band thresholds are on tone.
local function toneOf(l: number): number
    return Comic.AMBIENT + (1 - Comic.AMBIENT) * l / 255
end

local function tablesFor(t: Target, tanX: number, tanY: number): Tables
    local cached = (t :: any).tables :: Tables?
    if cached and cached.tanX == tanX and cached.tanY == tanY then
        return cached
    end
    local W, H = t.width, t.height
    local ndcX, ndcY = table.create(W), table.create(H)
    for x = 0, W - 1 do
        ndcX[x + 1] = ((x + 0.5) / W * 2 - 1) * tanX
    end
    for y = 0, H - 1 do
        ndcY[y + 1] = (1 - (y + 0.5) / H * 2) * tanY
    end
    local rowOff = t.rowOff
    local n = buffer.len(t.iw) // 4
    local invLen, dotBuf, dotLit, hatch =
        buffer.create(n * 4), buffer.create(n * 4), buffer.create(n), buffer.create(n)
    local cellInv = 1 / Comic.HALFTONE_CELL
    local period = Comic.HATCH_PERIOD
    local LIT, HALF, AMB = Comic.LIT, Comic.HALFTONE, Comic.AMBIENT
    for y = rowOff, rowOff + n // W - 1 do
        local ny = ndcY[y + 1]
        for x = 0, W - 1 do
            local idx = (y - rowOff) * W + x
            local nx = ndcX[x + 1]
            writef32(invLen, idx * 4, 1 / math.sqrt(1 + nx * nx + ny * ny))
            local u = (x + y) * 0.7071 * cellInv
            local v = (x - y) * 0.7071 * cellInv
            local du, dv = u - math.floor(u) - 0.5, v - math.floor(v) - 0.5
            local dot = du * du + dv * dv
            writef32(dotBuf, idx * 4, dot)
            -- Dot inked when coverage (LIT - tone) / (LIT - HALF) * 0.7 + 0.12 > dot / 0.318.
            local toneMax = LIT - (dot / 0.318 - 0.12) * (LIT - HALF) / 0.7
            local lMax = (toneMax - AMB) / (1 - AMB) * 255
            writeu8(dotLit, idx, math.clamp(math.ceil(lMax), 0, 255))
            local bits = 0
            if (x + y) % period == 0 then
                bits += 1
            end
            -- The cross-hatch tier gets its own coarser, wider screen (fine 1 px crossings at
            -- `period` alias into static in the darks).
            if (x + y) % (period * 2) < 3 or (x - y) % (period * 2) < 3 then
                bits += 2
            end
            writeu8(hatch, idx, bits)
        end
    end
    local tab = {
        tanX = tanX,
        tanY = tanY,
        ndcX = ndcX,
        ndcY = ndcY,
        invLen = invLen,
        dot = dotBuf,
        dotLit = dotLit,
        hatch = hatch,
        patterns = {},
    }
    (t :: any).tables = tab
    return tab
end

-- Shade codes: 0 highlight, 1 flat lit, 2/3 halftone ink dot on/off, 4/5 hatch on/off,
-- 6/7 cross-hatch on/off, 8 coloured (Ben-Day) dot, 9/10/11 grain specks on 0/1/3,
-- 12 stipple dot, 14/15 contour line off/on (14 is resolved per pixel by the bucket).
local CODE_CONTOUR = 14
local PATTERN_FLAGS = Comic.SHADE_BENDAY
    + Comic.SHADE_STIPPLE
    + Comic.SHADE_CONTOUR
    + Comic.SHADE_GRAIN
-- Pattern rows when any pattern flag is set: quantised dot threshold x (hatch bits, or the
-- stipple rank where no hatch line passes: 3 + STIPPLE_LEVELS) x grain bit.
local DOT_LEVELS, STIPPLE_LEVELS = 24, 8
local MARKS = 3 + STIPPLE_LEVELS
local GRAIN_DENSITY = 0.04
local STIPPLE_MIN, STIPPLE_MAX = 0.05, 0.24

-- Light bytes of the halftone band: [L_DOT_LO, L_DOT_HI].
local L_DOT_LO, L_DOT_HI = 255, 0
for l = 0, 255 do
    local tone = toneOf(l)
    if tone > Comic.HALFTONE and tone <= Comic.LIT then
        L_DOT_LO, L_DOT_HI = math.min(L_DOT_LO, l), math.max(L_DOT_HI, l)
    end
end

-- Shade code for light byte l at a pixel with halftone threshold dotLit (dot inked when
-- l < dotLit), hatch bits, stipple rank (0..1) and grain speck.
local function codeOf(
    l: number,
    dotLit: number,
    bits: number,
    rank: number,
    grain: boolean,
    pf: number
): number
    local tone = toneOf(l)
    if tone > 0.88 then
        return if grain then 9 else 0
    elseif tone > Comic.LIT then
        return if grain then 10 else 1
    elseif tone > Comic.HALFTONE then
        if l < dotLit then
            -- Coloured dots in the lighter half of the band, ink dots in the darker half.
            return if bit32.btest(pf, Comic.SHADE_BENDAY)
                    and tone > (Comic.HALFTONE + Comic.LIT) * 0.5
                then 8
                else 2
        end
        return if grain then 11 else 3
    elseif tone > Comic.HATCH then
        if bit32.btest(pf, Comic.SHADE_CONTOUR) then
            -- Contour lines alone in the lighter half, crossed by "/" in the darker half.
            if tone <= (Comic.HATCH + Comic.HALFTONE) * 0.5 and bit32.btest(bits, 1) then
                return 4
            end
            return CODE_CONTOUR
        end
        return if bit32.btest(bits, 1) then 4 else 5
    end
    if bit32.btest(bits, 2) then
        return 6
    end
    if bits == 0 and bit32.btest(pf, Comic.SHADE_STIPPLE) then
        local k = math.clamp((Comic.HATCH - tone) / (Comic.HATCH - Comic.AMBIENT), 0, 1)
        if rank < STIPPLE_MIN + (STIPPLE_MAX - STIPPLE_MIN) * k then
            return 12
        end
    end
    return 7
end

-- 64x64 void-and-cluster blue noise, ranks quantised to 8 levels (one digit per pixel).
local BLUE_NOISE = table.concat({
    "0562730241430157446120567143623054271616725356125075431720507521",
    "5231553625367236127057412642076262640434057027405241620634263267",
    "2706217070714607051636146027514503135057241621473637275426115403",
    "4463403442503432364241703513512475717236143560326015013105370371",
    "6021756163617175427035253674637103254615072034615246547675064561",
    "7355307250423520165036152140206534602173265717501773024132321023",
    "0711742317645614731674073702543712737406413422435402156054757545",
    "6246206452107036512412360465716051605325017060671635673026103721",
    "3503515703521432507355164231512453441157345534230270423647143164",
    "7217603216635706246207240573034706176274262175076442715713526250",
    "6452357464072417514360471126576252303301407314153051605205047051",
    "1460412032142603306152653640140341657456350266321753432467361373",
    "5027536757530647175371317057327073602017246520547306176114152642",
    "7312601403617313524062407422651562434562017341706225205633074016",
    "4574375212405256016245632351045310717235471306435046730572652730",
    "2025024657624702734701456076372374056140640572516371142310531465",
    "6714605130361414561513701414206053623072315240721642567454710721",
    "3346137275126373203257423635517412524636473615405203061306342650",
    "7502753204457051670460157072164257071715020723736477341721174314",
    "1262046166102135243723652407353016314203754361602515025356356052",
    "5475170532547640761503713245107642356356214052416315276047202176",
    "0315364270713263104614406561362147504260173607427406414160436433",
    "6043023141345073524726502704755370217145361246306363263225715025",
    "7276275760627141563012734131240124665372045712515207405751326741",
    "1451404243503624714653164676416751323016736406437152716040453065",
    "3032715061742506202740740125304237046475102230670451343267601326",
    "7163635316417143635163525230757041527023247575124366027413245740",
    "6247047172035750735204107675123526631154614142636013575056074215",
    "2502126245360324160735743141461740246570366025012574231325330614",
    "0745645036172606141546160260350163704321735173746420561674125753",
    "7136307140251453742720243573746315125064204361407137034206075036",
    "5402436275634720520513737052124725762704572074523526417524421412",
    "2517105341403161367365051246060534034173615522170615256037636470",
    "6374662706176254701447246307457217026251341630653470312351050653",
    "1035301524253061535210371562330166454605270745415203764724172216",
    "4520247437017513207256142351174432317137064320732665260165743173",
    "7166735115642447664537450705626507507246421516160412413403206540",
    "2451026073501603113061026247240271434231176354357370517560361725",
    "3374352431273572527253745313041352156065430072021536572372743206",
    "1050670465461260456041517075675660671370572516746120430241540745",
    "7622316270264147131742603625120423403522426345024646126506126351",
    "3445507315073062376027531404063175124406160714317302740635073062",
    "0717324413452557203453064727334603765717334527615075632747245164",
    "6210670566721130545164215365157245021305507203264241305116132720",
    "3563431622036764162701762012621071437462414156005626156240560445",
    "0272051704154032743255237447043662650217266734741357047037247317",
    "4415763435370251701603640552375203127535033012527104326536151616",
    "3703125071642563056472013710641745740264075275036327511260426302",
    "0562436427137143642134652663501350154613416413617560347424703575",
    "4125710316051607213751734022572636273075720564403145263071164214",
    "3714067525347315276040251471406402154223163212742701705253573176",
    "0637322476206245035153617356371576431660517405605336136137205502",
    "4254054101471571470247305240133213707304734673316574547164031475",
    "1706175634530326143661561705646054261572512025072102024205766323",
    "6254230272615703627130234262712761053142064513644327660361221750",
    "4317367140642464050647267041350435743616370674106564135754354016",
    "0721042451702513723515401656346231027074513620362015471120707365",
    "3546750633536712745036145302071756525320352417571370204364625412",
    "7201432706214305416720734276415204371457617053245645367521312740",
    "6436206417076256310435616031536346016032054641052023610407534063",
    "5075375144530217047622417475206107254361630273617371525266067521",
    "4251052372514763253150352140274532470724472152640540467341232071",
    "7136426030265046172076740635620736513507056471053267131205614635",
    "4370417566172532053543123507145171046253131403746132065473471406",
})

-- Static per-pixel white noise in [0, 1) (grain).
local function hash01(x: number, y: number): number
    local h = bit32.bxor(x * 374761393 % 4294967296, y * 668265263 % 4294967296)
    h = bit32.bxor(h, bit32.rshift(h, 15)) * 112755 % 4294967296
    h = bit32.bxor(h, bit32.rshift(h, 13)) * 797483 % 4294967296
    return bit32.bxor(h, bit32.rshift(h, 16)) / 4294967296
end

-- Cel style: the same tone thresholds as flat bands (no halftone dots or hatching); code * 4.
local CEL_LUT = buffer.create(256)
for l = 0, 255 do
    local tone = toneOf(l)
    local code
    if tone > 0.88 then
        code = 0
    elseif tone > Comic.LIT then
        code = 1
    elseif tone > Comic.HALFTONE then
        code = 5
    elseif tone > Comic.HATCH then
        code = 7
    else
        code = 4
    end
    writeu8(CEL_LUT, l, code * 4)
end

-- Pattern key for the cel style (one row: CEL_LUT).
local PATTERN_CEL = -1

local LUTS: { [number]: { rows: number, lut: buffer } } = {}

-- Shade LUT for a pattern-flag set (shared by every target): code * 4 (a byte offset into a
-- colour LUT row).
local function shadeLutFor(pf: number): (buffer, number)
    local cached = LUTS[pf]
    if cached then
        return cached.lut, cached.rows
    end
    if pf == PATTERN_CEL then
        LUTS[pf] = { rows = 1, lut = CEL_LUT }
        return CEL_LUT, 1
    end
    local rows = if pf == 0 then 1024 else DOT_LEVELS * MARKS * 2
    local lut = buffer.create(rows * 256)
    local span = L_DOT_HI + 1 - L_DOT_LO
    for row = 0, rows - 1 do
        local dotLit, bits, rank, grain
        if pf == 0 then
            dotLit, bits, rank, grain = row // 4, row % 4, 1, false
        else
            local q = row // (MARKS * 2)
            dotLit = L_DOT_LO + q * span / (DOT_LEVELS - 1)
            local mark = row // 2 % MARKS
            bits = if mark < 3 then mark + 1 else 0
            rank = if mark < 3 then 1 else (mark - 3 + 0.5) / STIPPLE_LEVELS
            grain = row % 2 == 1
        end
        for l = 0, 255 do
            writeu8(lut, row * 256 + l, codeOf(l, dotLit, bits, rank, grain, pf) * 4)
        end
    end
    LUTS[pf] = { rows = rows, lut = lut }
    return lut, rows
end

-- Rows (and contour lines) of a target's pixels for a pattern-flag set.
local function patternFor(t: Target, tab: Tables, pf: number): Pattern
    local cached = tab.patterns[pf]
    if cached then
        return cached
    end
    local lut, rows = shadeLutFor(pf)
    local W = t.width
    local n = buffer.len(tab.dotLit)
    local rowBuf = buffer.create(n * 4 + ATTR_PAD) -- padded like attr (misregistered reads)
    local contour = buffer.create(if pf > 0 and bit32.btest(pf, Comic.SHADE_CONTOUR) then n else 1)
    if pf == PATTERN_CEL then
        -- Every pixel on the one cel row.
        local p = { row = rowBuf, rows = rows, lut = lut, contour = contour }
        tab.patterns[pf] = p
        return p
    end
    local span = L_DOT_HI + 1 - L_DOT_LO
    local period = Comic.HATCH_PERIOD
    local cosB, sinB = table.create(8, 0), table.create(8, 0)
    for b = 0, 7 do
        cosB[b + 1], sinB[b + 1] = math.cos(b * math.pi / 8), math.sin(b * math.pi / 8)
    end
    for idx = 0, n - 1 do
        local x, y = idx % W, idx // W + t.rowOff
        local dotLit, bits = readu8(tab.dotLit, idx), readu8(tab.hatch, idx)
        local row
        if pf == 0 then
            row = dotLit * 4 + bits
        else
            local q = math.clamp(
                math.floor(
                    (math.clamp(dotLit, L_DOT_LO, L_DOT_HI + 1) - L_DOT_LO)
                            / span
                            * (DOT_LEVELS - 1)
                        + 0.5
                ),
                0,
                DOT_LEVELS - 1
            )
            -- Stipple in 2x2 clumps, so the darks never get single-pixel specks.
            local rank = string.byte(BLUE_NOISE, y // 2 % 64 * 64 + x // 2 % 64 + 1) - 48
            local grain = if bit32.btest(pf, Comic.SHADE_GRAIN)
                    and hash01(x, y) < GRAIN_DENSITY
                then 1
                else 0
            local mark = if bits ~= 0 then bits - 1 else 3 + rank
            row = (q * MARKS + mark) * 2 + grain
            if bit32.btest(pf, Comic.SHADE_CONTOUR) then
                local m = 0
                for b = 0, 7 do
                    if (x * cosB[b + 1] + y * sinB[b + 1]) % period < 1 then
                        m += bit32.lshift(1, b)
                    end
                end
                writeu8(contour, idx, m)
            end
        end
        writeu32(rowBuf, idx * 4, row * 256)
    end
    local p = { row = rowBuf, rows = rows, lut = lut, contour = contour }
    tab.patterns[pf] = p
    return p
end

local EDGE_BITS = { 1, 2, 4 }
-- Rim light where the neighbour above / left is at least twice as far (or sky).
local RIM_FAR = 0.5
-- Shadow spans ignore the part of a caster's volume nearer than this (no pixel is).
local CUT_NEAR = Comic.NEAR_W * 0.5

local FOG_BUCKETS = 48
local SKY_STEPS = 64

local ATMO_SHELL = 1.1 -- atmosphere top, in planet radii
local HALO_R, HALO_G, HALO_B = 110, 175, 255
local HALO_LEVELS = 24 -- halo strength steps (mixed colours are cached per step)

local function rgb(r: number, g: number, b: number): number
    return math.clamp(r, 0, 255) // 1
        + (math.clamp(g, 0, 255) // 1) * 256
        + (math.clamp(b, 0, 255) // 1) * 65536
        + 0xFF000000
end

-- Mix a packed colour toward the atmosphere blue by k (0..1).
local function blendHalo(c: number, k: number): number
    if k <= 0.004 then
        return c
    end
    if k > 1 then
        k = 1
    end
    local r, g, b = c % 256, (c // 256) % 256, (c // 65536) % 256
    return rgb(r + (HALO_R - r) * k, g + (HALO_G - g) * k, b + (HALO_B - b) * k)
end

-- Misregistered plates. Two colour plates print off register: next to every ink edge plate 1
-- shows up and right of the line, plate 2 down and left (one 2x2 ink block over); inside
-- surfaces the plates are printed 2 px right and 1 px down, so every halftone dot, hatch line,
-- tone band and shadow edge gets plate 1 where the offset plate prints darker than the key
-- and plate 2 where it prints lighter. Plate colours are the surface's complementary hue.
-- Edge fringe strength is quantised to levels (PLATE_K_STEP each); 1 unit (frame centre,
-- standing still) is PLATE_LEVELS_PER_UNIT levels, growing toward the corners and with speed.
local PLATE_K_STEP = 0.07
local PLATE_LEVELS_PER_UNIT = 6
local PLATE_LEVEL_MAX = 10
local PLATE_RADIAL = 0.35
local PLATE_SPEED = 0.3
local PLATE_CACHE_MAX = 8192
-- Plate 1 / plate 2 mix on tone, dot, hatch and shadow edges (before MISREG_STRENGTH).
local PLATE_GHOST_K, PLATE_EDGE_K = 0.6, 0.5
-- Per shade code: dense dark hatching gets a lighter touch so shadows stay calm.
local PLATE_CODE_K = { 1, 1, 0.8, 1, 0.55, 0.75, 0.35, 0.5, 1, 1, 1, 1, 0.35, 0.5, 0.75, 0.55 }
-- The two plates sit this many degrees either side of the complementary hue.
local PLATE_SPLIT = 30
local PLATE_SAT, PLATE_VAL = 0.85, 0.95
-- Near-grey surfaces (saturation below ~0.1, full complement from ~0.3) use a gentle pair.
local PLATE_DEFAULT_HUE = { 185, 330 }
local PLATE_DEFAULT_SAT = 0.55

-- Every misregistration plate (edge fringes, surface plates, sun glow) is mixed in at this
-- fraction of its full strength; 1 is the original full-strength fringe.
Comic.MISREG_STRENGTH = 0.425
-- Extra factor on the fringes along outlines only (on top of MISREG_STRENGTH).
Comic.MISREG_OUTLINE_STRENGTH = 0.5

local function hsv(h: number, s: number, v: number): (number, number, number)
    h = h % 360 / 60
    local i = h // 1
    local f = h - i
    local p, q, u = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
    local r, g, b
    if i == 0 then
        r, g, b = v, u, p
    elseif i == 1 then
        r, g, b = q, v, p
    elseif i == 2 then
        r, g, b = p, v, u
    elseif i == 3 then
        r, g, b = p, q, v
    elseif i == 4 then
        r, g, b = u, p, v
    else
        r, g, b = v, p, q
    end
    return r * 255, g * 255, b * 255
end

-- Plate 1 or 2 colour (0..255 channels) for a surface colour: its complementary hue, split
-- PLATE_SPLIT degrees either way (red -> green-cyan / azure, green -> rose / orange-red, blue
-- -> amber / chartreuse...).
local function plateColour(r: number, g: number, b: number, plate: number): (number, number, number)
    local mx, mn = math.max(r, g, b), math.min(r, g, b)
    local sat = if mx > 0 then (mx - mn) / mx else 0
    local w = math.clamp((sat - 0.08) / 0.22, 0, 1)
    local dr, dg, db = hsv(PLATE_DEFAULT_HUE[plate], PLATE_DEFAULT_SAT, PLATE_VAL)
    if w <= 0 then
        return dr, dg, db
    end
    local d = mx - mn
    local h
    if mx == r then
        h = 60 * ((g - b) / d)
    elseif mx == g then
        h = 60 * ((b - r) / d + 2)
    else
        h = 60 * ((r - g) / d + 4)
    end
    local cr, cg, cb =
        hsv(h + 180 + (if plate == 1 then PLATE_SPLIT else -PLATE_SPLIT), PLATE_SAT, PLATE_VAL)
    return dr + (cr - dr) * w, dg + (cg - dg) * w, db + (cb - db) * w
end

-- Mixes a colour toward a plate colour by k, keeping chroma (the hue swings toward the plate
-- instead of greying out between opposite hues) and most of the lightness.
local function plateMix(
    r: number,
    g: number,
    b: number,
    pr: number,
    pg: number,
    pb: number,
    k: number
): (number, number, number)
    local lum = r * 0.3 + g * 0.59 + b * 0.11
    local plum = pr * 0.3 + pg * 0.59 + pb * 0.11
    local cr, cg, cb = r - lum, g - lum, b - lum
    local qr, qg, qb = pr - plum, pg - plum, pb - plum
    local vr, vg, vb = cr + (qr - cr) * k, cg + (qg - cg) * k, cb + (qb - cb) * k
    local m = math.sqrt(vr * vr + vg * vg + vb * vb)
    if m > 1e-3 then
        local m0 = math.sqrt(cr * cr + cg * cg + cb * cb)
        local s = (m0 + (math.sqrt(qr * qr + qg * qg + qb * qb) - m0) * k) / m
        vr, vg, vb = vr * s, vg * s, vb * s
    end
    local L = lum + (plum - lum) * k * 0.5
    return math.clamp(L + vr, 0, 255), math.clamp(L + vg, 0, 255), math.clamp(L + vb, 0, 255)
end

local function plateTint(c: number, plate: number, k: number): number
    local r, g, b = c % 256, (c // 256) % 256, (c // 65536) % 256
    local pr, pg, pb = plateColour(r, g, b, plate)
    return rgb(plateMix(r, g, b, pr, pg, pb, k))
end

local SUN_PLATE_R, SUN_PLATE_G, SUN_PLATE_B = plateColour(255, 214, 110, 1)

-- Tone tier per light byte (at l + 1; 1 highlight .. 5 cross-hatch): plates on tone and shadow
-- edges.
local PLATE_TIER = table.create(256, 0)
-- Colour dot plates: each prints its own dot screen (PLATE_CELL px, at PLATE_ANGLE degrees,
-- like CMY plates against the key's 45 degree screen), decided per 2x2 block from the
-- misregistered light. One plate prints per tone tier: plate 1 in highlights and halftone, plate
-- 2 in the hatching (the darks get the least); flat lit areas (PLATE_CLEAN) stay clean.
local PLATE_CELL = 8
local PLATE_ANGLE = { 15, 75 }
local PLATE_CLEAN = 2
local PLATE_ON = { 0, 0, 0, 1, 1 } -- plate - 1
local PLATE_COVER = { 0.12, 0, 0.22, 0.22, 0.1 }
-- Dot threshold per tier (a block is inked where the plate's screen value is lower): a dot of
-- area `cover` (in cells) has squared radius cover / pi; screen values are squared distances
-- scaled so 0.5 (a cell corner) is 255.
local PLATE_DOT = table.create(5, 0)
for tier, cover in PLATE_COVER do
    PLATE_DOT[tier] = math.min(math.ceil(cover / math.pi / 0.5 * 255), 255)
end
for l = 0, 255 do
    local tone = toneOf(l)
    PLATE_TIER[l + 1] = if tone > 0.88
        then 1
        elseif tone > Comic.LIT then 2
        elseif tone > Comic.HALFTONE then 3
        elseif tone > Comic.HATCH then 4
        else 5
end

-- Conservative screen box of a caster's shadow volume (caster to reach along -sun).
local function casterBox(
    c: Caster,
    P: ResolveParams,
    W: number,
    H: number
): (number, number, number, number)
    local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
    local rad = math.max(c.hx, c.hy, c.hz) * 1.8
    for k = 0, 1 do
        local px = c.px - P.sunX * c.reach * k
        local py = c.py - P.sunY * c.reach * k
        local pz = c.pz - P.sunZ * c.reach * k
        local dx, dy, dz = px - P.eyeX, py - P.eyeY, pz - P.eyeZ
        local vw = dx * P.fwdX + dy * P.fwdY + dz * P.fwdZ
        local r = rad + c.reach * k * 0.35
        if vw <= r + 0.5 then
            return 0, 0, W - 1, H - 1
        end
        local vx = (dx * P.rightX + dy * P.rightY + dz * P.rightZ) / (vw * P.tanX)
        local vy = (dx * P.upX + dy * P.upY + dz * P.upZ) / (vw * P.tanY)
        local sx, sy = (vx + 1) * 0.5 * W, (1 - vy) * 0.5 * H
        local srx, sry = r / (vw * P.tanX) * 0.5 * W * 1.5, r / (vw * P.tanY) * 0.5 * H * 1.5
        minX, maxX = math.min(minX, sx - srx), math.max(maxX, sx + srx)
        minY, maxY = math.min(minY, sy - sry), math.max(maxY, sy + sry)
    end
    return math.max(math.floor(minX), 0),
        math.max(math.floor(minY), 0),
        math.min(math.ceil(maxX), W - 1),
        math.min(math.ceil(maxY), H - 1)
end

-- Final colours for (distance bucket, ink, palette index, shade code), rebuilt only when
-- the palette, atmosphere or fog range changes.
type ColourLut = {
    key: string,
    nm: number,
    codes: number, -- shade codes per material
    inks: number, -- ink slots: 0 paint, 1 ink, 2 rim, then the two misregistration plates
    plate: number, -- slot of plate 1 (plate 2 follows), -1 without misregistration
    bucketInv: number,
    colours: buffer, -- u32 colours; byte offset ((slot * nm + mat) * codes + code) * 4
    fill: (bucket: number) -> (), -- writes one bucket's colours
    built: buffer, -- u8 per bucket: 1 once filled
    sky: { number }, -- SKY_STEPS gradient colours, then SKY_STEPS hazed ones
    halo: { [number]: number }, -- lazily filled: (lut index, halo level) -> mixed colour
}

-- Halo strength from the quantised atmosphere value: 0 in the air, 1 well out in space.
local function haloStrength(atmo: number): number
    return math.clamp((1 - atmo) * 1.6 - 0.1, 0, 1)
end

-- Tone multipliers per shade code (index code + 1).
local SHADE_MUL = {
    { 1.1, 1.1, 1.1 },
    { 1, 1, 1 },
    { 0.46, 0.46, 0.56 },
    { 0.9, 0.9, 0.92 },
    { 0.28, 0.28, 0.36 },
    { 0.66, 0.66, 0.74 },
    { 0.27, 0.27, 0.35 },
    { 0.46, 0.46, 0.56 },
    { 0.72, 0.72, 0.72 }, -- 8 coloured dot (saturated below)
    { 1.1, 1.1, 1.1 }, -- 9..11 grain specks (lightened toward paper below)
    { 1, 1, 1 },
    { 0.9, 0.9, 0.92 },
    { 0.36, 0.36, 0.45 }, -- 12 stipple dot
    { 0.46, 0.46, 0.56 },
    { 0.66, 0.66, 0.74 }, -- 14 contour gap
    { 0.3, 0.3, 0.4 }, -- 15 contour line
}
-- How far each code sits in shadow (-1 warm highlight .. 1 deepest shadow), for the hue shift.
local SHADOWNESS =
    { -0.8, -0.25, 0.6, 0.15, 0.8, 0.4, 1, 0.6, 0.3, -0.8, -0.25, 0.15, 1, 0.6, 0.4, 0.8 }
-- Rim brightness per code (lit surfaces catch the most).
local RIM_K =
    { 0.8, 0.75, 0.55, 0.6, 0.42, 0.45, 0.32, 0.35, 0.6, 0.8, 0.75, 0.6, 0.32, 0.35, 0.45, 0.42 }
local RIM_R, RIM_G, RIM_B = 255, 247, 226
local PAPER_R, PAPER_G, PAPER_B = Comic.PAPER % 256, Comic.PAPER // 256 % 256, Comic.PAPER // 65536

-- Albedo (0..255 channels) under shade code `code` with the effect flags `fl`.
local function toned(
    ar: number,
    ag: number,
    ab: number,
    code: number,
    fl: number
): (number, number, number)
    local mul = SHADE_MUL[code + 1]
    local cr, cg, cb = ar * mul[1], ag * mul[2], ab * mul[3]
    if code == 8 then
        -- Ben-Day dot: the surface's own colour as a saturated ink.
        local lum = cr * 0.3 + cg * 0.59 + cb * 0.11
        cr, cg, cb = lum + (cr - lum) * 1.8, lum + (cg - lum) * 1.8, lum + (cb - lum) * 1.8
    elseif code >= 9 and code <= 11 then
        cr += (PAPER_R - cr) * 0.16
        cg += (PAPER_G - cg) * 0.16
        cb += (PAPER_B - cb) * 0.16
    end
    if bit32.btest(fl, Comic.SHADE_HUE) then
        local s = SHADOWNESS[code + 1]
        if s > 0 then
            -- Toward a violet-blue of the same lightness.
            local lum = cr * 0.3 + cg * 0.59 + cb * 0.11
            local k = 0.42 * s
            cr += (lum * 0.66 + 4 - cr) * k
            cg += (lum * 0.76 + 6 - cg) * k
            cb += (lum * 1.25 + 22 - cb) * k
        else
            local w = -s
            cr *= 1 + 0.08 * w
            cg *= 1 + 0.02 * w
            cb *= 1 - 0.12 * w
        end
    end
    return math.clamp(cr, 0, 255), math.clamp(cg, 0, 255), math.clamp(cb, 0, 255)
end

local function colourLut(
    t: Target,
    atmo: number,
    fogStart: number,
    fogEnd: number,
    veil: boolean,
    fl: number
): ColourLut
    local nm = math.max(#t.palette, 1)
    local strength = math.clamp(Comic.MISREG_STRENGTH, 0, 1)
    local key = string.format(
        "%d|%.3f|%.1f|%.1f|%s|%d|%.3f",
        nm,
        atmo,
        fogStart,
        fogEnd,
        tostring(veil),
        fl,
        strength
    )
    local veilK = if veil then haloStrength(atmo) * 0.16 else 0
    local cached = (t :: any).lut :: ColourLut?
    if cached and cached.key == key then
        return cached
    end
    local codes = if bit32.btest(fl, PATTERN_FLAGS) then 16 else 8
    local plates = bit32.btest(fl, Comic.SHADE_MISREG)
    -- Ink slots: 0 paint, 1 ink, (2 rim), then plate 1 and plate 2 with misregistration.
    local plateSlot = if bit32.btest(fl, Comic.SHADE_RIM) then 3 else 2
    local inks = if plates then plateSlot + 2 else plateSlot
    local plain = fl == 0
    -- Ink-free colours, rims and plates per (material, code); ink and fog are applied per
    -- bucket. They only depend on the palette and flags, so atmosphere / fog changes reuse them.
    local baseKey = nm * 128 + fl + (strength * 1000 // 1) * 65536
    local bc = (t :: any).lutBase
    if not bc or bc.key ~= baseKey then
        local n = nm * codes
        bc = {
            key = baseKey,
            r = table.create(n),
            g = table.create(n),
            b = table.create(n),
            rimR = table.create(n),
            rimG = table.create(n),
            rimB = table.create(n),
            plate = table.create(n * 6),
        }
        (t :: any).lutBase = bc
        local baseR, baseG, baseB, rimR, rimG, rimB = bc.r, bc.g, bc.b, bc.rimR, bc.rimG, bc.rimB
        local plateRGB = bc.plate
        for m = 0, nm - 1 do
            local albedo = t.palette[m + 1] or 0
            local ar, ag, ab = albedo % 256, (albedo // 256) % 256, (albedo // 65536) % 256
            local lr, lg, lb = toned(ar, ag, ab, 1, fl)
            local p1r, p1g, p1b = plateColour(ar, ag, ab, 1)
            local p2r, p2g, p2b = plateColour(ar, ag, ab, 2)
            for code = 0, codes - 1 do
                local k = m * codes + code + 1
                if plain then
                    local mul = SHADE_MUL[code + 1]
                    baseR[k], baseG[k], baseB[k] = ar * mul[1], ag * mul[2], ab * mul[3]
                else
                    baseR[k], baseG[k], baseB[k] = toned(ar, ag, ab, code, fl)
                end
                local rk = RIM_K[code + 1]
                rimR[k], rimG[k], rimB[k] =
                    lr + (RIM_R - lr) * rk, lg + (RIM_G - lg) * rk, lb + (RIM_B - lb) * rk
                if plates then
                    local br, bg, bb = baseR[k], baseG[k], baseB[k]
                    local j = (k - 1) * 6
                    local ck = PLATE_CODE_K[code + 1]
                    plateRGB[j + 1], plateRGB[j + 2], plateRGB[j + 3] =
                        plateMix(br, bg, bb, p1r, p1g, p1b, PLATE_GHOST_K * strength * ck)
                    plateRGB[j + 4], plateRGB[j + 5], plateRGB[j + 6] =
                        plateMix(br, bg, bb, p2r, p2g, p2b, PLATE_EDGE_K * strength * ck)
                end
            end
        end
    end
    local baseR, baseG, baseB, rimR, rimG, rimB = bc.r, bc.g, bc.b, bc.rimR, bc.rimG, bc.rimB
    local plateRGB = bc.plate
    local skyTopR, skyTopG, skyTopB = 60 * atmo + 6, 132 * atmo + 6, 220 * atmo + 16
    local skyHorR, skyHorG, skyHorB = 196 * atmo + 10, 228 * atmo + 10, 250 * atmo + 22
    local step = fogEnd / (FOG_BUCKETS - 1)
    local fogInv = 1 / math.max(fogEnd - fogStart, 1e-3)
    -- Buckets are filled on first use (resolve asks for the depth range the band drew).
    local size = FOG_BUCKETS * inks * nm * codes * 4
    local colours = if cached and buffer.len(cached.colours) == size
        then cached.colours
        else buffer.create(size)
    local perInk = nm * codes
    local function fill(b: number)
        if not plain then
            -- Effects on: toned colours are already in 0..255 and every step below is a blend
            -- toward a colour in range, so each channel is base * k + c (no clamping).
            local d = (b + 0.5) * step
            local fade = math.clamp((d - 60) / 220, 0, 0.75)
            local f = if atmo > 0.02 then math.clamp((d - fogStart) * fogInv, 0, 0.85) * atmo else 0
            local v = veilK * math.clamp((d - 40) / 120, 0, 1)
            local keep = (1 - f) * (1 - v)
            local cR = skyHorR * f * (1 - v) + HALO_R * v
            local cG = skyHorG * f * (1 - v) + HALO_G * v
            local cB = skyHorB * f * (1 - v) + HALO_B * v
            local o = b * inks * perInk * 4
            for k = 1, perInk do
                writeu32(
                    colours,
                    o,
                    (baseR[k] * keep + cR) // 1
                        + (baseG[k] * keep + cG) // 1 * 256
                        + (baseB[k] * keep + cB) // 1 * 65536
                        + 0xFF000000
                )
                o += 4
            end
            local kf, ki = fade * keep, (1 - fade) * keep
            local iR, iG, iB = 18 * ki + cR, 14 * ki + cG, 26 * ki + cB
            for k = 1, perInk do
                writeu32(
                    colours,
                    o,
                    (baseR[k] * kf + iR) // 1
                        + (baseG[k] * kf + iG) // 1 * 256
                        + (baseB[k] * kf + iB) // 1 * 65536
                        + 0xFF000000
                )
                o += 4
            end
            if plates then
                -- Plates fade into the surface with distance like the ink.
                for p = 0, 1 do
                    local s = o + (plateSlot + p - 2) * perInk * 4
                    for k = 1, perInk do
                        local j = (k - 1) * 6 + p * 3
                        writeu32(
                            colours,
                            s,
                            (baseR[k] * kf + plateRGB[j + 1] * ki + cR) // 1
                                + (baseG[k] * kf + plateRGB[j + 2] * ki + cG) // 1 * 256
                                + (baseB[k] * kf + plateRGB[j + 3] * ki + cB) // 1 * 65536
                                + 0xFF000000
                        )
                        s += 4
                    end
                end
            end
            if plateSlot == 3 then
                for k = 1, perInk do
                    writeu32(
                        colours,
                        o,
                        (baseR[k] * kf + rimR[k] * ki + cR) // 1
                            + (baseG[k] * kf + rimG[k] * ki + cG) // 1 * 256
                            + (baseB[k] * kf + rimB[k] * ki + cB) // 1 * 65536
                            + 0xFF000000
                    )
                    o += 4
                end
            end
            return
        end
        local d = (b + 0.5) * step
        local fade = math.clamp((d - 60) / 220, 0, 0.75)
        local f = if atmo > 0.02 then math.clamp((d - fogStart) * fogInv, 0, 0.85) * atmo else 0
        -- Seen from space, distant ground sits under a thin blue veil (the ship up close doesn't).
        local v = veilK * math.clamp((d - 40) / 120, 0, 1)
        for ink = 0, inks - 1 do
            for m = 0, nm - 1 do
                for code = 0, codes - 1 do
                    local k = m * codes + code + 1
                    local cr, cg, cb = baseR[k], baseG[k], baseB[k]
                    if ink == 1 then
                        cr = 18 + (cr - 18) * fade
                        cg = 14 + (cg - 14) * fade
                        cb = 26 + (cb - 26) * fade
                    elseif ink == 2 then
                        -- Rim light, fading into the surface with distance like the ink.
                        cr = rimR[k] + (cr - rimR[k]) * fade
                        cg = rimG[k] + (cg - rimG[k]) * fade
                        cb = rimB[k] + (cb - rimB[k]) * fade
                    end
                    cr += (skyHorR - cr) * f
                    cg += (skyHorG - cg) * f
                    cb += (skyHorB - cb) * f
                    cr += (HALO_R - cr) * v
                    cg += (HALO_G - cg) * v
                    cb += (HALO_B - cb) * v
                    writeu32(
                        colours,
                        (((b * inks + ink) * nm + m) * codes + code) * 4,
                        rgb(cr, cg, cb)
                    )
                end
            end
        end
    end
    local sky = table.create(SKY_STEPS * 2, 0)
    for i = 0, SKY_STEPS - 1 do
        local h = math.sqrt(i / (SKY_STEPS - 1))
        local cr = skyHorR + (skyTopR - skyHorR) * h
        local cg = skyHorG + (skyTopG - skyHorG) * h
        local cb = skyHorB + (skyTopB - skyHorB) * h
        sky[i + 1] = rgb(cr, cg, cb)
        sky[SKY_STEPS + i + 1] = rgb(cr * 0.86 + 34, cg * 0.86 + 34, cb * 0.86 + 34)
    end
    local lut = {
        key = key,
        nm = nm,
        codes = codes,
        inks = inks,
        plate = if plates then plateSlot else -1,
        bucketInv = 1 / step,
        colours = colours,
        sky = sky,
        halo = {},
        fill = fill,
        built = buffer.create(FOG_BUCKETS),
    }
    (t :: any).lut = lut
    return lut
end

-- Per 2x2 block of the band, the two colour plates' screen values (u8 each, interleaved).
local function plateScreenFor(t: Target): buffer
    local cached = (t :: any).plateScreen :: buffer?
    local bw, bh = t.width // 2 + 1, (t.bandY1 - t.bandY0) // 2 + 1
    if cached and buffer.len(cached) == bw * bh * 2 then
        return cached
    end
    local scr = buffer.create(bw * bh * 2)
    local cs, sn = {}, {}
    for plate = 1, 2 do
        local a = math.rad(PLATE_ANGLE[plate])
        cs[plate], sn[plate] = math.cos(a) / PLATE_CELL, math.sin(a) / PLATE_CELL
    end
    for by = 0, bh - 1 do
        local y = t.bandY0 + by * 2 + 1
        for bx = 0, bw - 1 do
            local x = bx * 2 + 1
            for plate = 1, 2 do
                local u = x * cs[plate] + y * sn[plate]
                local v = y * cs[plate] - x * sn[plate]
                local du, dv = u - math.floor(u) - 0.5, v - math.floor(v) - 0.5
                writeu8(
                    scr,
                    (by * bw + bx) * 2 + plate - 1,
                    math.min((du * du + dv * dv) / 0.5 * 255 // 1, 255)
                )
            end
        end
    end
    (t :: any).plateScreen = scr
    return scr
end

-- Fast ground runs (misregistration on). Most 2x2 blocks are smooth ground inside one tone
-- tier and one material, so `groundRun` colours runs of them with a few folded tests and hands
-- every other block back to the general loop in Comic.resolve.

-- Per tone tier and light byte (at l): 0 inside the tier, else 1, or 8 inside the contour tier.
local CONTOUR_TIER = 4
local OUTSIDE_TIER: { { number } } = {}
for tier = 1, 5 do
    local outside = table.create(256, 0)
    for l = 0, 255 do
        local other = PLATE_TIER[l + 1]
        outside[l] = if other == tier then 0 elseif other == CONTOUR_TIER then 8 else 1
    end
    OUTSIDE_TIER[tier] = outside
end

-- Neighbours of a block all within this share of one 1/w cannot ink it: the largest ratio
-- between two of them, (1 + k) / (1 - k) < 1.05, stays under the 1.055 a jump needs, and the
-- largest second difference, 4k, stays under the 0.16 a crease needs.
local SMOOTH = 0.024

-- Per 2x2 block of the band: which of its pixels carry grain (bits 1, 2, 4, 8) and, per tone
-- tier, the ink slot its colour plate dot prints (0 for none).
type GroundBlocks = {
    y0: number,
    y1: number,
    plate: number,
    grain: buffer,
    dots: { buffer },
}

local function groundBlocksFor(
    t: Target,
    pat: Pattern,
    pf: number,
    screen: buffer,
    plate: number
): GroundBlocks
    local y0, y1 = t.bandY0, t.bandY1
    local cached = (pat :: any).blocks :: GroundBlocks?
    if cached and cached.y0 == y0 and cached.y1 == y1 and cached.plate == plate then
        return cached
    end
    local W = t.width
    local bw, bh = W // 2, (y1 - y0 + 1) // 2
    local n = math.max(bw * bh, 1)
    local grain = buffer.create(n)
    if pf > 0 and bit32.btest(pf, Comic.SHADE_GRAIN) then
        -- With pattern flags, odd shade rows are the grained ones.
        local rows, stride = pat.row, W * 4
        for by = 0, bh - 1 do
            local o = (y0 + by * 2 - t.rowOff) * stride
            for bx = 0, bw - 1 do
                local g = bit32.band(readu8(rows, o + 1), 1)
                    + bit32.band(readu8(rows, o + 5), 1) * 2
                    + bit32.band(readu8(rows, o + stride + 1), 1) * 4
                    + bit32.band(readu8(rows, o + stride + 5), 1) * 8
                if g ~= 0 then
                    writeu8(grain, by * bw + bx, g)
                end
                o += 8
            end
        end
    end
    local dots = table.create(5)
    local screenRow = (W // 2 + 1) * 2
    local made: { [number]: buffer } = {}
    for tier = 1, 5 do
        local on, cover = PLATE_ON[tier], if tier == PLATE_CLEAN then 0 else PLATE_DOT[tier]
        local key = on * 256 + cover
        local d = made[key]
        if not d then
            d = buffer.create(n)
            made[key] = d
            if cover > 0 then
                for by = 0, bh - 1 do
                    local s = by * screenRow + on
                    for bx = 0, bw - 1 do
                        if readu8(screen, s + bx * 2) < cover then
                            writeu8(d, by * bw + bx, plate + on)
                        end
                    end
                end
            end
        end
        dots[tier] = d
    end
    local built = { y0 = y0, y1 = y1, plate = plate, grain = grain, dots = dots }
    (pat :: any).blocks = built
    return built
end

local F32_PROBE = buffer.create(4)

-- What groundRun reads and writes during one resolve.
type GroundRun = {
    iw: buffer,
    attr: buffer,
    out: buffer,
    pattern: buffer,
    shade: buffer,
    contour: buffer,
    colours: buffer,
    mask: buffer,
    blocks: GroundBlocks,
    rowBytes: number,
    codes4: number,
    inkStep: number,
    bucketStep: number,
    plateAt: number,
    bucketInv: number,
    contourBias: number,
}

-- Colours the 2x2 blocks from x on (x even, stopping before `stop`) of the row pair at byte
-- offset `so`, for as long as each is uninked ground in one distance bucket. Returns the x of
-- the first block left to the general loop. `k` is the block index of x in GroundBlocks.
local function groundRun(
    G: GroundRun,
    x: number,
    stop: number,
    so: number,
    k: number,
    upBytes: number,
    misOff: number,
    shadowed: boolean
): number
    local iwBuf, attrBuf, out = G.iw, G.attr, G.out
    local from = so + x * 4
    local first = readf32(iwBuf, from)
    if not (first > 0) then
        return x
    end
    -- The distance bucket of the run, with the 1/w range that surely stays in it.
    local bucketInv = G.bucketInv
    local bucket = bucketInv / first // 1
    local bucketLo, bucketHi
    if bucket >= FOG_BUCKETS - 1 then
        bucket = FOG_BUCKETS - 1
        bucketLo, bucketHi = 1e-30, bucketInv / bucket * (1 - 1e-9)
    else
        bucketLo = bucketInv / (bucket + 1) * (1 + 1e-9)
        bucketHi = if bucket > 0 then bucketInv / bucket * (1 - 1e-9) else math.huge
    end
    if first < bucketLo or first > bucketHi then
        return x
    end
    local bucketAt = bucket * G.bucketStep
    local patternBuf, shadeLut, contourBuf = G.pattern, G.shade, G.contour
    local colours, mask = G.colours, G.mask
    local grain, dotsOf = G.blocks.grain, G.blocks.dots
    local rowBytes, codes4, inkStep, plateAt = G.rowBytes, G.codes4, G.inkStep, G.plateAt
    local contourBias = G.contourBias
    local misAt = rowBytes + misOff
    local maskShift = 2 - so // 4
    local CONTOUR = CODE_CONTOUR * 4

    -- Smooth window: centre and squared radius (-1: none yet).
    local centre, reach2 = 0, -1
    local ql = if x > 0 then readf32(iwBuf, from - 4) else first
    -- Tone tier and material in use.
    local tier, mat, base = 0, -1000, 0
    local outside, dots = OUTSIDE_TIER[PLATE_CLEAN], dotsOf[PLATE_CLEAN]
    local flatBias, tierBias = 1, 0
    local colour, speck = 0, 0

    for po = from, so + stop * 4 - 8, 8 do
        local pd = po + rowBytes
        local p, qr = readf32(iwBuf, po), readf32(iwBuf, po + 4)
        local qu = readf32(iwBuf, po - upBytes)
        local qd, qx = readf32(iwBuf, pd), readf32(iwBuf, pd + 4)
        -- One test for all five: a sum of squared distances within reach2 keeps each inside.
        if
            not (
                (p - centre) ^ 2 + (qr - centre) ^ 2 + (qu - centre) ^ 2 + (qd - centre) ^ 2 + (qx - centre) ^ 2
                <= reach2
            )
        then
            local r = math.min(p * SMOOTH, (p - bucketLo) * 0.999, (bucketHi - p) * 0.999)
            centre, reach2 = p, r * r
            if
                not (
                    r > 0
                    and (ql - p) ^ 2 + (qr - p) ^ 2 + (qu - p) ^ 2 + (qd - p) ^ 2 + (qx - p) ^ 2 <= reach2
                )
            then
                -- Rougher ground: the exact tests of the general loop.
                reach2 = -1
                if not (p > 0) then
                    return (po - so) // 4
                end
                local qmin, qmax = math.min(ql, qr, qu, qd), math.max(ql, qr, qu, qd)
                if p > qmin * (1.055 + 0.3 * p) or qmax > p * (1.055 + 0.3 * qmax) then
                    return (po - so) // 4
                end
                if
                    p > 1 / 90
                    and qmin > 0
                    and readu32(attrBuf, po) < 1048576
                    and math.max(math.abs(ql + qr - 2 * p), math.abs(qu + qd - 2 * p))
                        > p * (0.16 + 0.4 * p)
                then
                    return (po - so) // 4
                end
                if
                    not (
                        p >= bucketLo
                        and p <= bucketHi
                        and qr >= bucketLo
                        and qr <= bucketHi
                        and qd >= bucketLo
                        and qd <= bucketHi
                        and qx >= bucketLo
                        and qx <= bucketHi
                    )
                then
                    return (po - so) // 4
                end
            end
        end
        local aa = readu32(attrBuf, po)
        if aa >= 1048576 then
            -- A prop: its outline goes to the general loop.
            local id = aa // 524288
            if
                bit32.bor(
                        readu32(attrBuf, po + 4) // 524288 - id,
                        readu32(attrBuf, pd) // 524288 - id,
                        readu32(attrBuf, po - upBytes) // 524288 - id
                    )
                    ~= 0
                or (po > so and readu32(attrBuf, po - 4) // 524288 ~= id)
            then
                return (po - so) // 4
            end
        end
        local la = bit32.extract(aa, 8, 8)
        local nc = readu32(attrBuf, pd + 8)
        local ln = bit32.extract(nc, 8, 8)
        if shadowed and readu8(mask, po // 4 + maskShift) ~= 0 then
            ln = 0
        end
        local m = bit32.band(nc, 255)
        if (m - mat) ^ 2 + outside[la] ~= 0 then
            tier, mat = PLATE_TIER[la + 1], m
            outside, dots = OUTSIDE_TIER[tier], dotsOf[tier]
            base = bucketAt + m * codes4
            tierBias = if tier == CONTOUR_TIER then 8 else 0
            if tier <= PLATE_CLEAN then
                -- Highlight and flat lit: one colour, and one for grain specks.
                flatBias = 0
                colour = readu32(colours, base + (tier - 1) * 4)
                speck = if codes4 == 64 then readu32(colours, base + (tier + 8) * 4) else colour
            else
                flatBias = 1
            end
        end
        local pm = po + misAt
        local mixed = bit32.bor(
            readu8(attrBuf, pd + 12) - m,
            readu8(attrBuf, pm) - m,
            readu8(attrBuf, pm + 4) - m
        )
        local slotAt = readu8(dots, k) * inkStep
        if outside[ln] ~= 0 then
            -- Darker tier on the plate (higher tier, lower light): plate 1, else plate 2.
            slotAt = if ln < la then plateAt else plateAt + inkStep
        end
        local lb = readu8(attrBuf, po + 5)
        local lc, ld = readu8(attrBuf, pd + 1), readu8(attrBuf, pd + 5)
        local spread = outside[lb] + outside[lc] + outside[ld]
        if flatBias + slotAt + mixed + spread == 0 then
            local g = readu8(grain, k)
            if g == 0 then
                writeu32(out, po, colour)
                writeu32(out, po + 4, colour)
                writeu32(out, pd, colour)
                writeu32(out, pd + 4, colour)
            else
                writeu32(out, po, if bit32.btest(g, 1) then speck else colour)
                writeu32(out, po + 4, if bit32.btest(g, 2) then speck else colour)
                writeu32(out, pd, if bit32.btest(g, 4) then speck else colour)
                writeu32(out, pd + 4, if g >= 8 then speck else colour)
            end
        else
            local at = base + slotAt
            local bt, ct, dt = at, at, at
            if mixed ~= 0 then
                bt = at + (readu8(attrBuf, pd + 12) - m) * codes4
                ct = at + (readu8(attrBuf, pm) - m) * codes4
                dt = at + (readu8(attrBuf, pm + 4) - m) * codes4
            end
            local sa = readu8(shadeLut, readu32(patternBuf, po) + la)
            local sb = readu8(shadeLut, readu32(patternBuf, po + 4) + lb)
            local sc = readu8(shadeLut, readu32(patternBuf, pd) + lc)
            local sd = readu8(shadeLut, readu32(patternBuf, pd + 4) + ld)
            if spread + tierBias + contourBias >= 8 then
                if sa >= CONTOUR then
                    sa += bit32.extract(readu8(contourBuf, po // 4), bit32.extract(aa, 16, 3)) * 4
                end
                if sb >= CONTOUR then
                    sb += bit32.extract(
                        readu8(contourBuf, po // 4 + 1),
                        bit32.band(readu8(attrBuf, po + 6), 7)
                    ) * 4
                end
                if sc >= CONTOUR then
                    sc += bit32.extract(
                        readu8(contourBuf, pd // 4),
                        bit32.band(readu8(attrBuf, pd + 2), 7)
                    ) * 4
                end
                if sd >= CONTOUR then
                    sd += bit32.extract(
                        readu8(contourBuf, pd // 4 + 1),
                        bit32.band(readu8(attrBuf, pd + 6), 7)
                    ) * 4
                end
            end
            writeu32(out, po, readu32(colours, at + sa))
            writeu32(out, po + 4, readu32(colours, bt + sb))
            writeu32(out, pd, readu32(colours, ct + sc))
            writeu32(out, pd + 4, readu32(colours, dt + sd))
        end
        ql = qr
        k += 1
    end
    return stop
end

-- Resolve the G-buffer into the final RGBA frame (alpha 255).
function Comic.resolve(t: Target, P: ResolveParams)
    local W, H = t.width, t.height
    local iwBuf, attrBuf, out = t.iw, t.attr, t.rgba
    local tab = tablesFor(t, P.tanX, P.tanY)
    local ndcXs, ndcYs, invLenBuf, dotBuf = tab.ndcX, tab.ndcY, tab.invLen, tab.dot
    -- "cel": flat tone bands and a plain sky (no halftone dots or hatching).
    local cel = P.style == "cel"
    local fl = P.shading or Comic.SHADING_ALL
    local pat = patternFor(t, tab, if cel then PATTERN_CEL else bit32.band(fl, PATTERN_FLAGS))
    local patternBuf, shadeLut, contourBuf = pat.row, pat.lut, pat.contour
    local misOn = bit32.btest(fl, Comic.SHADE_MISREG)
    local rimOn = bit32.btest(fl, Comic.SHADE_RIM)
    local fx, fy, fz = P.fwdX, P.fwdY, P.fwdZ
    local rx, ry, rz = P.rightX, P.rightY, P.rightZ
    local ux, uy, uz = P.upX, P.upY, P.upZ
    local ex, ey, ez = P.eyeX, P.eyeY, P.eyeZ
    local lx, ly, lz = P.sunX, P.sunY, P.sunZ
    local fU = fx * P.skyUpX + fy * P.skyUpY + fz * P.skyUpZ
    local rU = rx * P.skyUpX + ry * P.skyUpY + rz * P.skyUpZ
    local uU = ux * P.skyUpX + uy * P.skyUpY + uz * P.skyUpZ
    local fL = fx * lx + fy * ly + fz * lz
    local rL = rx * lx + ry * ly + rz * lz
    local uL = ux * lx + uy * ly + uz * lz
    local atmo = math.floor(P.atmosphere * 200 + 0.5) / 200
    local sunCos = P.sunCos
    local glowCos = math.cos(math.acos(math.clamp(sunCos, -1, 1)) * 3.2)
    local glowSin = if glowCos <= 0 then 2 else math.sqrt(1 - glowCos * glowCos) * 1.01 + 1e-4
    local R = P.planetRadius or 0
    local lut = colourLut(t, atmo, math.floor(P.fogStart), math.floor(P.fogEnd), R > 0, fl)
    local colours, skyLut, nm, bucketInv = lut.colours, lut.sky, lut.nm, lut.bucketInv
    local codes4, inks, plateA = lut.codes * 4, lut.inks, lut.plate
    local strength = math.clamp(Comic.MISREG_STRENGTH, 0, 1)
    local plateScreen = if misOn then plateScreenFor(t) else tab.hatch
    local plateScreenRow = (W // 2 + 1) * 2
    local haloCache = lut.halo
    local lastBucket = FOG_BUCKETS - 1
    -- Pixels are interpolated between their triangle's vertices, so their buckets lie within
    -- the drawn 1/w range (padded a bucket for rounding).
    if t.iwMax > 0 then
        local built, fill = lut.built, lut.fill
        local b0 = math.max(math.floor(bucketInv / t.iwMax) - 1, 0)
        local b1 = math.min(math.floor(bucketInv / math.max(t.iwMin, 1e-9)) + 1, lastBucket)
        for b = b0, b1 do
            if readu8(built, b) == 0 then
                writeu8(built, b, 1)
                fill(b)
            end
        end
    end
    local skyMax = SKY_STEPS - 1
    local haze = atmo > 0.05 and not cel
    local stars = atmo < 0.6
    -- Atmosphere halo seen from above it: a blue shell around the planet, brightest at the limb
    -- and on the day side. It fades in as the in-atmosphere sky fades out, costs nothing below.
    local haloK = if R > 0 then haloStrength(atmo) else 0
    local halo = haloK > 0.01
    local RA = R * ATMO_SHELL
    local RA2, shellInv = RA * RA, 1 / math.max(RA - R, 1e-3)
    -- Ground pixels whose ray passes this close to the limb get extra veil (more air there).
    local limbB2, limbInv = R * R * 0.6, 1 / math.max(R * R * 0.4, 1e-3)
    local eE = ex * ex + ey * ey + ez * ez
    local eF, eR, eU =
        ex * fx + ey * fy + ez * fz, ex * rx + ey * ry + ez * rz, ex * ux + ey * uy + ez * uz
    -- Per row, the halo only reaches columns whose ray satisfies a quadratic in ndcX (ed^2 =
    -- (eRow + ndcX eR)^2 / (1 + ndcY^2 + ndcX^2) against a threshold). Those columns, padded by
    -- 2 px and solved with a loose threshold, are the only ones where a level can be non-zero;
    -- elsewhere the per-pixel test would give 0, so it is skipped (same pixels).
    local haloMargin = eE * 1e-4 + 1e-6
    -- Ground: level > 0 needs q >= q0, i.e. ed^2 <= eE - limbB2 - q0 / limbInv.
    local gndT = if halo
        then eE - limbB2 - math.sqrt(1 / (haloK * 0.42 * HALO_LEVELS)) / limbInv + haloMargin
        else -1
    -- Sky: ed < 0 and b^2 < RA2, i.e. ed^2 > eE - RA2.
    local skyT = eE - RA2 - haloMargin
    local tanXInv, pxHalf = 1 / P.tanX, W * 0.5
    local lastCol = W - 1
    local function col(n: number, up: boolean): number
        local x = (n * tanXInv + 1) * pxHalf - 0.5
        if x ~= x then
            return if up then lastCol else 0
        end
        x = if up then math.ceil(x) + 2 else math.floor(x) - 2
        return if x < 0 then 0 elseif x > lastCol then lastCol else x
    end
    -- Columns where qa n^2 + qb n + qc <= 0 (n = ndcX), as up to two padded spans
    -- [a1, b1], [a2, b2] (empty when a > b). Ill-conditioned rows get the whole row.
    local function quadSpans(qa: number, qb: number, qc: number): (number, number, number, number)
        local scale = math.abs(qa) + math.abs(qb) + math.abs(qc)
        if scale == 0 then
            return 0, lastCol, 1, 0
        end
        if math.abs(qa) <= scale * 1e-9 then
            return 0, lastCol, 1, 0
        end
        local disc = qb * qb - 4 * qa * qc
        if disc < 0 then
            if qa > 0 then
                return 1, 0, 1, 0
            end
            return 0, lastCol, 1, 0
        end
        local sq = math.sqrt(disc)
        local r1, r2 = (-qb - sq) / (2 * qa), (-qb + sq) / (2 * qa)
        if r1 > r2 then
            r1, r2 = r2, r1
        end
        if qa > 0 then
            return col(r1, false), col(r2, true), 1, 0
        end
        return 0, col(r1, true), col(r2, false), lastCol
    end
    local casters = P.casters
    local nCasters = #casters
    local shadowIw = if P.shadowRange > 0 then 1 / P.shadowRange else math.huge
    local boxes = table.create(nCasters * 4)
    -- Bounding sphere per caster (squared, padded): a sun ray that misses it cannot hit the caster.
    local bound2 = table.create(nCasters)
    -- 1/w window per caster: a point within `reach` of the caster lies between dist - reach and
    -- dist + reach from the eye, and its view depth is that distance over |ray| (1..rayMax).
    local iwLo, iwHi = table.create(nCasters), table.create(nCasters)
    local rayMax = math.sqrt(1 + P.tanX * P.tanX + P.tanY * P.tanY)
    local axA, ayA, azA = table.create(nCasters), table.create(nCasters), table.create(nCasters)
    local axC, ayC, azC = table.create(nCasters), table.create(nCasters), table.create(nCasters)
    local axis2 = table.create(nCasters)
    -- (fwd x L) and (up x L): a row's ray cross product is fL + ndcY uL + ndcX rL.
    local fLx, fLy, fLz = fy * lz - fz * ly, fz * lx - fx * lz, fx * ly - fy * lx
    local uLx, uLy, uLz = uy * lz - uz * ly, uz * lx - ux * lz, ux * ly - uy * lx
    for ci = 1, nCasters do
        local c = casters[ci]
        local x0, y0, x1, y1 = casterBox(c, P, W, H)
        boxes[ci * 4 - 3], boxes[ci * 4 - 2], boxes[ci * 4 - 1], boxes[ci * 4] = x0, y0, x1, y1
        local dx, dy, dz = c.px - ex, c.py - ey, c.pz - ez
        local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        local reach = c.reach * 1.001 + 1e-3
        iwLo[ci] = 1 / (dist + reach) * 0.999
        iwHi[ci] = if dist > reach then rayMax / (dist - reach) * 1.001 else math.huge
        local br = if c.kind == "box"
            then math.sqrt(c.hx * c.hx + c.hy * c.hy + c.hz * c.hz)
            else math.max(c.hx, c.hy, c.hz)
        br = br * 1.001 + 1e-3
        bound2[ci] = br * br
        -- (eye - c) x L, and right x L (per-pixel slope of the ray's cross product).
        local ox, oy, oz = -dx, -dy, -dz
        axA[ci], ayA[ci], azA[ci] = oy * lz - oz * ly, oz * lx - ox * lz, ox * ly - oy * lx
        axC[ci], ayC[ci], azC[ci] = ry * lz - rz * ly, rz * lx - rx * lz, rx * ly - ry * lx
        axis2[ci] = bound2[ci] * 1.02 + 0.02
    end
    -- Per caster: the 8 corners of a box around its shadow volume (sunward br .. reach down
    -- the sun axis, 2br across), as (forward, right, up) coordinates relative to the eye. A row
    -- of pixels is a plane of rays through the eye; where it cuts that convex box bounds the
    -- row's shadowable pixels.
    local corners = table.create(nCasters * 24, 0)
    local eyeInside = table.create(nCasters, false)
    for ci = 1, nCasters do
        local c = casters[ci]
        local br = math.sqrt(bound2[ci]) * 1.01 + 0.01
        -- Two unit axes across the sun direction.
        local ax, ay, az = 0, 1, 0
        if math.abs(ly) > 0.9 then
            ax, ay, az = 1, 0, 0
        end
        local p1x, p1y, p1z = ay * lz - az * ly, az * lx - ax * lz, ax * ly - ay * lx
        local m1 = math.sqrt(p1x * p1x + p1y * p1y + p1z * p1z)
        p1x, p1y, p1z = p1x / m1, p1y / m1, p1z / m1
        local p2x, p2y, p2z = ly * p1z - lz * p1y, lz * p1x - lx * p1z, lx * p1y - ly * p1x
        local reach = c.reach * 1.01 + 0.01
        local ox, oy, oz = c.px - ex, c.py - ey, c.pz - ez
        -- Eye inside the box: every row may be shadowed.
        local eAlong = -(ox * lx + oy * ly + oz * lz)
        local e1 = -(ox * p1x + oy * p1y + oz * p1z)
        local e2 = -(ox * p2x + oy * p2y + oz * p2z)
        eyeInside[ci] = eAlong <= br
            and eAlong >= -reach
            and math.abs(e1) <= br
            and math.abs(e2) <= br
        local k = (ci - 1) * 24
        for corner = 0, 7 do
            local along = if corner % 2 == 0 then br else -reach
            local s1 = if (corner // 2) % 2 == 0 then br else -br
            local s2 = if corner // 4 == 0 then br else -br
            local qx = ox + lx * along + p1x * s1 + p2x * s2
            local qy = oy + ly * along + p1y * s1 + p2y * s2
            local qz = oz + lz * along + p1z * s1 + p2z * s2
            corners[k + corner * 3 + 1] = qx * fx + qy * fy + qz * fz
            corners[k + corner * 3 + 2] = qx * rx + qy * ry + qz * rz
            corners[k + corner * 3 + 3] = qx * ux + qy * uy + qz * uz
        end
    end
    -- Per row and caster: pixel range [s, e] that can be shadowed (empty when s > e).
    local spans = table.create(nCasters * 2, 0)
    local rowIwLo, rowIwHi = table.create(nCasters, 0), table.create(nCasters, 0)
    local xScale, xHalf = W * 0.5 / P.tanX, W * 0.5 - 0.5
    local planeDist = table.create(8, 0)
    -- Where the row plane cuts the box edges: forward and right coordinates.
    local cutF, cutR = table.create(12, 0), table.create(12, 0)
    local function rowSpan(ci: number, y: number, ndcY: number)
        local k2 = ci * 2
        local b = ci * 4
        if y < boxes[b - 2] or y > boxes[b] then
            spans[k2 - 1], spans[k2] = 1, 0
            return
        end
        local bx0, bx1 = boxes[b - 3], boxes[b - 1]
        rowIwLo[ci], rowIwHi[ci] = 0, math.huge
        if eyeInside[ci] then
            spans[k2 - 1], spans[k2] = bx0, bx1
            return
        end
        local k = (ci - 1) * 24
        local pos, neg = false, false
        for corner = 0, 7 do
            local d = corners[k + corner * 3 + 3] - ndcY * corners[k + corner * 3 + 1]
            planeDist[corner + 1] = d
            if d >= 0 then
                pos = true
            end
            if d <= 0 then
                neg = true
            end
        end
        if not (pos and neg) then
            spans[k2 - 1], spans[k2] = 1, 0
            return
        end
        local lo, hi = math.huge, -math.huge
        local nearF, farF = math.huge, 0
        -- Box edges join corners that differ in one bit.
        local n, behind = 0, false
        for i = 0, 7 do
            for _, bit in EDGE_BITS do
                if bit32.band(i, bit) == 0 then
                    local j = i + bit
                    local di, dj = planeDist[i + 1], planeDist[j + 1]
                    if (di >= 0 and dj <= 0) or (di <= 0 and dj >= 0) then
                        local lam = if di == dj then 0 else di / (di - dj)
                        local ci3, cj3 = k + i * 3, k + j * 3
                        local pf = corners[ci3 + 1] + (corners[cj3 + 1] - corners[ci3 + 1]) * lam
                        local pr = corners[ci3 + 2] + (corners[cj3 + 2] - corners[ci3 + 2]) * lam
                        n += 1
                        cutF[n], cutR[n] = pf, pr
                        if pf <= 1e-3 then
                            behind = true
                        end
                    end
                end
            end
        end
        if behind then
            -- The cut reaches behind the eye. No pixel is nearer than NEAR_W, so only the part
            -- at depth >= CUT_NEAR (its points, plus where its edges cross that depth) counts.
            for i = 1, n do
                local pf = cutF[i]
                if pf >= CUT_NEAR then
                    nearF, farF = math.min(nearF, pf), math.max(farF, pf)
                    local x = cutR[i] / pf * xScale + xHalf
                    lo, hi = math.min(lo, x), math.max(hi, x)
                end
                for j = i + 1, n do
                    local qf = cutF[j]
                    if (pf < CUT_NEAR) ~= (qf < CUT_NEAR) then
                        local pr = cutR[i] + (cutR[j] - cutR[i]) * ((CUT_NEAR - pf) / (qf - pf))
                        nearF, farF = CUT_NEAR, math.max(farF, CUT_NEAR)
                        local x = pr / CUT_NEAR * xScale + xHalf
                        lo, hi = math.min(lo, x), math.max(hi, x)
                    end
                end
            end
            if lo > hi then
                spans[k2 - 1], spans[k2] = 1, 0
                return
            end
        else
            for i = 1, n do
                local pf = cutF[i]
                if pf < nearF then
                    nearF = pf
                end
                if pf > farF then
                    farF = pf
                end
                local x = cutR[i] / pf * xScale + xHalf
                if x < lo then
                    lo = x
                end
                if x > hi then
                    hi = x
                end
            end
        end
        spans[k2 - 1], spans[k2] = math.max(lo - 2, bx0), math.min(hi + 2, bx1)
        -- Depth is linear across the (convex) cut, so its corners bound the 1/w of any point in it.
        rowIwLo[ci] = 1 / (farF * 1.01 + 0.01)
        rowIwHi[ci] = 1 / (nearF * 0.99)
    end
    local shadowMask = (t :: any).shadowMask :: buffer?
    if not shadowMask or buffer.len(shadowMask) ~= W then
        shadowMask = buffer.create(W);
        (t :: any).shadowMask = shadowMask
    end
    -- Shadows are sampled on even pixels of even rows. Marks shadowMask[x] = 1 for sampled lit
    -- geometry in [s0, s1] of the row at byte offset rowO that caster ci blocks from the sun
    -- (and 2 on its right neighbour, which inherits it); true when it marked any.
    local lastMaskX = W - 1
    local markLo, markHi = 0, -1
    -- The smallest stored (f32) 1/w above shadowIw, so one comparison covers both limits.
    local shadowFrom = math.huge
    if nCasters > 0 and shadowIw < 1e38 then
        writef32(F32_PROBE, 0, shadowIw)
        if readf32(F32_PROBE, 0) <= shadowIw then
            writeu32(F32_PROBE, 0, readu32(F32_PROBE, 0) + 1)
        end
        shadowFrom = readf32(F32_PROBE, 0)
    end
    -- Per caster: the sun direction in its own frame, which every sample shares.
    local sunIn = table.create(nCasters * 4, 0)
    for ci = 1, nCasters do
        local c = casters[ci]
        local sx = (lx * c.ux + ly * c.uy + lz * c.uz) / c.hx
        local sy = (lx * c.vx + ly * c.vy + lz * c.vz) / c.hy
        local sz = (lx * c.wx + ly * c.wy + lz * c.wz) / c.hz
        sunIn[ci * 4 - 3], sunIn[ci * 4 - 2], sunIn[ci * 4 - 1] = sx, sy, sz
        sunIn[ci * 4] = sx * sx + sy * sy + sz * sz
    end
    local function shadeRow(ci: number, ndcY: number, rowO: number, s0: number, s1: number): boolean
        local c = casters[ci]
        local cid = c.id
        local lo, hi = math.max(iwLo[ci], rowIwLo[ci]), math.min(iwHi[ci], rowIwHi[ci])
        if lo < shadowFrom then
            lo = shadowFrom
        end
        if lo > hi then
            return false
        end
        local aX, aY, aZ = axA[ci], ayA[ci], azA[ci]
        local cX, cY, cZ = axC[ci], ayC[ci], azC[ci]
        local vX, vY, vZ = fLx + ndcY * uLx, fLy + ndcY * uLy, fLz + ndcY * uLz
        local a2, br2, reach2 = axis2[ci], bound2[ci], c.reach * c.reach
        local cpx, cpy, cpz = c.px, c.py, c.pz
        local mask = shadowMask
        local cux, cuy, cuz, cvx, cvy, cvz, cwx, cwy, cwz =
            c.ux, c.uy, c.uz, c.vx, c.vy, c.vz, c.wx, c.wy, c.wz
        local hx, hy, hz = c.hx, c.hy, c.hz
        local sx, sy, sz, sa =
            sunIn[ci * 4 - 3], sunIn[ci * 4 - 2], sunIn[ci * 4 - 1], sunIn[ci * 4]
        local box = c.kind == "box"
        local first, last = -1, -1
        for x = s0 - s0 % 2, s1, 2 do
            local o = rowO + x * 4
            local iwv = readf32(iwBuf, o)
            if iwv >= lo and iwv <= hi then
                local d = 1 / iwv
                local ndcX = ndcXs[x + 1]
                -- Distance to the caster's sun axis: ((eye - c) + d ray) x L.
                local ax = aX + d * (vX + ndcX * cX)
                local ay = aY + d * (vY + ndcX * cY)
                local az = aZ + d * (vZ + ndcX * cZ)
                if ax * ax + ay * ay + az * az < a2 then
                    local attr = readu32(attrBuf, o)
                    if
                        bit32.extract(attr, 8, 8) > 5
                        and bit32.rshift(attr, 19) ~= cid
                        and readu8(mask, x) == 0
                    then
                        local wx = ex + (fx + ndcX * rx + ndcY * ux) * d
                        local wy = ey + (fy + ndcX * ry + ndcY * uy) * d
                        local wz = ez + (fz + ndcX * rz + ndcY * uz) * d
                        local qx, qy, qz = wx - cpx, wy - cpy, wz - cpz
                        local q2 = qx * qx + qy * qy + qz * qz
                        local along = -(qx * lx + qy * ly + qz * lz)
                        if
                            q2 < reach2
                            and (along > 0 or along * along < br2)
                            and q2 - along * along < br2
                        then
                            -- `blocks`, with the sun's side worked out once per caster.
                            local hit
                            if box then
                                hit = blocks(c, wx, wy, wz, lx, ly, lz)
                            else
                                local ox = (qx * cux + qy * cuy + qz * cuz) / hx
                                local oy = (qx * cvx + qy * cvy + qz * cvz) / hy
                                local oz = (qx * cwx + qy * cwy + qz * cwz) / hz
                                local b = ox * sx + oy * sy + oz * sz
                                local cc = ox * ox + oy * oy + oz * oz - 1
                                hit = not (cc <= 0 or b >= 0) and b * b - sa * cc > 0
                            end
                            if hit then
                                writeu8(mask, x, 1)
                                if x < lastMaskX then
                                    writeu8(mask, x + 1, 2)
                                end
                                if first < 0 then
                                    first = x
                                end
                                last = x
                            end
                        end
                    end
                end
            end
        end
        markLo, markHi = first, last
        return first >= 0
    end
    local rowBytes = W * 4
    local creaseMin = 1 / 90
    local maskFrom, maskTo = 0, -1 -- pixels a shadow may be marked on in this row pair
    -- Ink is decided per 2x2 block (bold 2 px lines, a quarter of the tests): the block's
    -- top-left pixel is tested against its four neighbours in both directions, so an edge on
    -- either side of the sample still inks the block. Odd rows reuse the even row's mask,
    -- except with rim light, which splits blocks on silhouettes into ink and rim pixels.
    -- Misregistration fringes: ink blocks found by the mask pass seed them (x, row pair, 1/w
    -- of the geometry), and after the band is resolved only the pixels one block over from a
    -- seed are recoloured. The band's ink masks are kept per row so those skip drawn ink.
    local seedX, seedY, seedW, nSeeds =
        nil :: { number }?, nil :: { number }?, nil :: { number }?, 0
    local bandMask = nil :: buffer?
    if misOn then
        seedX, seedY, seedW = (t :: any).misSeedX, (t :: any).misSeedY, (t :: any).misSeedW
        if not seedX then
            seedX, seedY, seedW = {}, {}, {}
            (t :: any).misSeedX, (t :: any).misSeedY, (t :: any).misSeedW = seedX, seedY, seedW
        end
        local size = W * (t.bandY1 - t.bandY0)
        bandMask = (t :: any).misMask
        if not bandMask or buffer.len(bandMask) ~= size then
            bandMask = buffer.create(size);
            (t :: any).misMask = bandMask
        end
        buffer.fill(bandMask, 0, 0)
    end
    local storedLast = t.rowOff + buffer.len(iwBuf) // rowBytes - 1
    local skySi, skyHaze = 0, -1
    -- Last halo cache entry (neighbouring pixels mostly share one).
    local memoKey, memoColour = 0, 0
    -- The distance bucket in use: 1/w range [bucketLo, bucketHi] and byte offset in `colours`.
    local bucketLo, bucketHi, bucketAt = math.huge, 1e-30, 0
    local inkStep = nm * codes4
    local CONTOUR = CODE_CONTOUR * 4
    local runs = (t :: any).runs
    if not runs then
        runs = {}
        (t :: any).runs = runs
    end
    -- Contour tier: on where the pixel lies on its triangle's bucket lines.
    local function contourOf(o: number, attr: number): number
        return bit32.extract(readu8(contourBuf, o // 4), bit32.extract(attr, 16, 3)) * 4
    end
    -- One ground pixel, with the distance bucket looked up. `misAttr` holds its colour plate.
    local function paint(o: number, iwv: number, slot: number, misAttr: number)
        if iwv < bucketLo or iwv > bucketHi then
            -- Another bucket: its colours, and the 1/w range that surely stays in it.
            local bucket = bucketInv / iwv // 1
            if bucket >= lastBucket then
                bucket = lastBucket
                bucketLo, bucketHi = 1e-30, bucketInv / bucket * (1 - 1e-9)
            else
                bucketLo = bucketInv / (bucket + 1) * (1 + 1e-9)
                bucketHi = if bucket > 0 then bucketInv / bucket * (1 - 1e-9) else math.huge
            end
            if iwv < bucketLo or iwv > bucketHi then
                bucketLo, bucketHi = iwv, iwv
            end
            bucketAt = bucket * inks * inkStep
        end
        local attr = readu32(attrBuf, o)
        local shade = readu8(shadeLut, readu32(patternBuf, o) + bitExtract(attr, 8, 8))
        if shade >= CONTOUR then
            shade += contourOf(o, attr)
        end
        writeu32(
            out,
            o,
            readu32(colours, bucketAt + slot * inkStep + bitBand(misAttr, 255) * codes4 + shade)
        )
    end
    -- Stars: one in 211 cells of the view direction. A cell is several pixels wide, so its hash is
    -- kept until the direction leaves it.
    local starX, starY, starZ, star = math.huge, 0, 0, false
    local function isStar(cx: number, cy: number, cz: number): boolean
        return bit32.bxor(
            cx * 73856093 % 4294967296,
            cy * 19349663 % 4294967296,
            cz * 83492791 % 4294967296
        ) % 211 == 0
    end
    local function starOver(colour: number): number
        local st = 255 * (1 - atmo / 0.6)
        local cr, cg, cb = colour % 256, (colour // 256) % 256, (colour // 65536) % 256
        return rgb(math.max(cr, st), math.max(cg, st), math.max(cb, st * 0.92))
    end
    -- Stars over a finished run of plain sky.
    local function starRow(rowO: number, x0: number, x1: number, ndcY: number)
        local upX, upY, upZ = ndcY * ux, ndcY * uy, ndcY * uz
        local lastX, lastY, lastZ, on = math.huge, 0, 0, false
        for x = x0, x1 do
            local o = rowO + x * 4
            local ndcX, invLen = ndcXs[x + 1], readf32(invLenBuf, o)
            local cx = (fx + ndcX * rx + upX) * invLen * 90 // 1
            local cy = (fy + ndcX * ry + upY) * invLen * 90 // 1
            local cz = (fz + ndcX * rz + upZ) * invLen * 90 // 1
            if cx ~= lastX or cy ~= lastY or cz ~= lastZ then
                lastX, lastY, lastZ = cx, cy, cz
                on = isStar(cx, cy, cz)
            end
            if on then
                writeu32(out, o, starOver(readu32(out, o)))
            end
        end
    end
    -- Whole pixel pairs of sky away from the sun and the halo: gradient, haze dots and stars.
    local function skyRow(rowO: number, x0: number, x1: number, ndcY: number, upRow: number)
        for x = x0, x1, 2 do
            local o = rowO + x * 4
            local upness = (upRow + ndcXs[x + 1] * rU) * readf32(invLenBuf, o)
            local si = if upness > 0 then upness * skyMax // 1 else 0
            if si > skyMax then
                si = skyMax
            end
            local colour = skyLut[si + 1]
            if haze and upness < 0.35 then
                local density = (0.35 - (if upness > 0 then upness else 0))
                    * 1.5714
                    * 0.55
                    * atmo
                    * 0.318
                local dotColour = skyLut[SKY_STEPS + si + 1]
                writeu32(
                    out,
                    o,
                    if readf32(dotBuf, o) < density then dotColour else colour
                )
                writeu32(
                    out,
                    o + 4,
                    if readf32(dotBuf, o + 4) < density then dotColour else colour
                )
            else
                writeu32(out, o, colour)
                writeu32(out, o + 4, colour)
            end
        end
        if stars then
            starRow(rowO, x0, x1, ndcY)
        end
    end
    -- Halo over ground, drawn on the finished row's pixels [x0, x1]: a thicker veil toward the
    -- limb, where the line of sight crosses more air. Sampled on even pixels.
    local function veilRow(eRow: number, rowO: number, x0: number, x1: number)
        local at, lvl = -2, 0
        for x = x0, x1 do
            local o = rowO + x * 4
            if bitRshift(readu32(attrBuf, o), 19) ~= 1 then
                continue
            end
            if bit32.band(x, 1) == 0 or at ~= x - 1 then
                at = x
                local ed = (eRow + ndcXs[x + 1] * eR) * readf32(invLenBuf, o)
                local q = (eE - ed * ed - limbB2) * limbInv
                lvl = if q > 0 then math.floor(haloK * 0.42 * q * q * HALO_LEVELS) else 0
            end
            if lvl > 0 then
                local colour = readu32(out, o)
                local hk = colour * 32 + lvl
                if hk ~= memoKey then
                    local c = haloCache[hk]
                    if not c then
                        c = blendHalo(colour, lvl / HALO_LEVELS)
                        haloCache[hk] = c
                    end
                    memoKey, memoColour = hk, c
                end
                writeu32(out, o, memoColour)
            end
        end
    end
    -- Shadows on the row pair at `o`: marked pixels lose their light before it is coloured.
    local function inherit(po: number, siw: number, sid: number)
        if readu8(attrBuf, po + 1) > 5 then
            -- Inherited from the sampled pixel: only onto the same surface.
            local iwv = readf32(iwBuf, po)
            if
                siw > iwv * 0.8
                and siw < iwv * 1.25
                and bit32.rshift(readu32(attrBuf, po), 19) == sid
            then
                writeu8(attrBuf, po + 1, 0)
            end
        end
    end
    local function darkenPair(o: number)
        local mask = shadowMask :: buffer
        for x = maskFrom, maskTo, 2 do
            if readu8(mask, x) ~= 0 then
                local so = o + x * 4
                writeu8(attrBuf, so + 1, 0)
                local siw = readf32(iwBuf, so)
                local sid = bit32.rshift(readu32(attrBuf, so), 19)
                inherit(so + rowBytes, siw, sid)
                if x < lastMaskX then
                    inherit(so + 4, siw, sid)
                    inherit(so + rowBytes + 4, siw, sid)
                end
            end
        end
    end

    -- Row pairs, in 2x2 blocks: shadows, then ink, plates and paint of the ground together (they
    -- need the same pixels), then the sky and the ground halo row by row.
    -- Every picture size is even, and so are the bands' edges.
    local lastX = W - 1
    local stored = buffer.len(iwBuf)
    -- Runs of plain ground take the short way (groundRun) when the colour plates are on.
    local ground: GroundRun? = nil
    local groundRow = W // 2
    if misOn and W >= 8 then
        local pf = if cel then PATTERN_CEL else bit32.band(fl, PATTERN_FLAGS)
        local G = (t :: any).ground or {};
        (t :: any).ground = G
        G.iw, G.attr, G.out, G.mask = iwBuf, attrBuf, out, shadowMask
        G.pattern, G.shade, G.contour, G.colours = patternBuf, shadeLut, contourBuf, colours
        G.blocks = groundBlocksFor(t, pat, pf, plateScreen, plateA)
        G.rowBytes, G.codes4, G.inkStep = rowBytes, codes4, inkStep
        G.bucketStep, G.plateAt, G.bucketInv = inks * inkStep, plateA * inkStep, bucketInv
        G.contourBias = if pf > 0 and bit32.btest(pf, Comic.SHADE_CONTOUR) then 0 else -100
        ground = G
    end
    for iy = t.bandY0, t.bandY1 - 1, 2 do
        local so = (iy - t.rowOff) * rowBytes
        local anyShadow = false
        if nCasters > 0 then
            -- Each caster walks only the pixels its shadow volume can reach on the even row and
            -- marks the lit ones it blocks; both rows take their shadows from those marks.
            local sNdcY = ndcYs[iy + 1]
            maskFrom, maskTo = W, -1
            buffer.fill(shadowMask, 0, 0, W)
            for ci = 1, nCasters do
                rowSpan(ci, iy, sNdcY)
                local s0 = math.max(math.ceil(spans[ci * 2 - 1]), 0)
                local s1 = math.min(math.floor(spans[ci * 2]), lastX)
                if s0 <= s1 and shadeRow(ci, sNdcY, so, s0, s1) then
                    anyShadow = true
                    maskFrom = math.min(maskFrom, markLo)
                    maskTo = math.max(maskTo, math.min(markHi + 1, lastX))
                end
            end
            if anyShadow then
                darkenPair(so)
            end
        end
        -- Runs of blocks with sky in them: first pixel, last pixel, 1 when all of it is sky.
        local nRuns, inSky, allSky = 0, false, false
        -- The pair and its neighbours all sky: nothing to ink or paint.
        local clear = iy + 1 < t.geoTop or iy - 1 > t.geoBottom
        if clear then
            nRuns = 1
            runs[1], runs[2], runs[3] = 0, lastX, 1
        else
            -- Missing neighbours (frame or stored-row edges) read the pixel itself, as if equal.
            local upBytes = if iy - 1 >= t.rowOff then rowBytes else 0
            local scrRow = (iy - t.bandY0) // 2 * plateScreenRow
            local maskAt = (iy - t.bandY0) * W
            -- Misregistration: the colour plate is read 2 px right and 1 px down of the pixel, so
            -- the upper row takes it from the next block's lower row. The lower row takes it from
            -- the row below, whose last two reads would wrap: they hold the row's last pixel for
            -- now (restored after the pair).
            local below = if so + 2 * rowBytes < stored then rowBytes else 0
            local misOff = below + 8
            local misAt = so + rowBytes * 2 + below
            local wrapLight = readu8(attrBuf, so + rowBytes * 2 + 1)
            local saved0, saved1 =
                readu32(attrBuf, misAt), readu32(attrBuf, misAt + 4)
            local src = readu32(attrBuf, misAt - 4)
            writeu32(attrBuf, misAt, src)
            writeu32(attrBuf, misAt + 4, src)
            -- Attrs of the next block's lower row (-1: not read yet).
            local nc, nd = -1, -1
            -- The left neighbour of a block is the right neighbour of the block before.
            local ql = readf32(iwBuf, so)
            local x, retry = -2, 0
            local blockRow = (iy - t.bandY0) // 2 * groundRow
            while x + 2 <= lastX do
                x += 2
                if ground and x >= retry and x < lastX - 1 then
                    -- The last block of the row stays with the general loop (wrapLight).
                    local nx = groundRun(
                        ground,
                        x,
                        lastX - 1,
                        so,
                        blockRow + x // 2,
                        upBytes,
                        misOff,
                        anyShadow and x <= maskTo
                    )
                    if nx > x then
                        x = nx
                        ql = readf32(iwBuf, so + x * 4 - 4)
                        nc = -1
                        inSky = false
                        retry = x + 2
                    else
                        retry = x + 8
                    end
                end
                local po = so + x * 4
                local pd = po + rowBytes
                local p, qr = readf32(iwBuf, po), readf32(iwBuf, po + 4)
                local qd, qx = readf32(iwBuf, pd), readf32(iwBuf, pd + 4)
                local qu = readf32(iwBuf, po - upBytes)
                if p <= 0 and qr <= 0 and qd <= 0 and qx <= 0 and ql <= 0 and qu <= 0 then
                    if not (inSky and allSky) then
                        inSky, allSky = true, true
                        nRuns += 1
                        runs[nRuns * 3 - 2], runs[nRuns * 3] = x, 1
                    end
                    runs[nRuns * 3 - 1] = x + 1
                    ql = qr
                    nc = -1
                    continue
                end
                if nc < 0 then
                    nc, nd = readu32(attrBuf, pd), readu32(attrBuf, pd + 4)
                end
                local ac, ad = nc, nd
                local nextLight
                if x + 2 < lastX then
                    nc, nd = readu32(attrBuf, pd + 8), readu32(attrBuf, pd + 12)
                    nextLight = bitExtract(nc, 8, 8)
                else
                    nc, nd = ad, ad
                    nextLight = wrapLight
                end
                local aa = readu32(attrBuf, po)
                local ink
                if p <= 0 then
                    -- Sky sample: inked next to any geometry (the jump test below with p = 0).
                    ink = ql > 0 or qr > 0 or qu > 0 or qd > 0
                else
                    local qmin, qmax = math.min(ql, qr, qu, qd), math.max(ql, qr, qu, qd)
                    -- A jump in inverse depth: 1/q - 1/p > 0.055/p + 0.3 (no divisions), with
                    -- the sample as the near or the far side; sky (0) is always far.
                    ink = p > qmin * (1.055 + 0.3 * p) or qmax > p * (1.055 + 0.3 * qmax)
                    if not ink then
                        local id = bitRshift(aa, 19)
                        if id > 1 then
                            ink = (x > 0 and bitRshift(readu32(attrBuf, po - 4), 19) ~= id)
                                or bitRshift(readu32(attrBuf, po + 4), 19) ~= id
                                or bitRshift(readu32(attrBuf, po - upBytes), 19) ~= id
                                or bitRshift(ac, 19) ~= id
                        elseif p > creaseMin and qmin > 0 then
                            -- 1/w is affine on planes, so its second difference measures creases.
                            ink = math.max(math.abs(ql + qr - 2 * p), math.abs(qu + qd - 2 * p))
                                > p * (0.16 + 0.4 * p)
                        end
                    end
                end
                -- Ink slot of the block in the colour LUT: 0 paint, 1 ink, 2 rim, or a plate.
                local slot = 0
                local split = false
                local sa, sb, sc, sd = 1, 1, 1, 1
                if ink then
                    slot = 1
                    if rimOn then
                        local up, left = qu < p * RIM_FAR, ql < p * RIM_FAR
                        if up or left then
                            -- Silhouette against far depth above / left: ink stays on the
                            -- edge pixels, the rim takes the ones just inside.
                            split = true
                            sb = if up then 1 else 2
                            sc = if left then 1 else 2
                            sd = 2
                        end
                    end
                    if misOn then
                        nSeeds += 1
                        (seedX :: { number })[nSeeds], (seedY :: { number })[nSeeds] = x, iy;
                        (seedW :: { number })[nSeeds] = if p > 0
                            then p
                            else math.max(ql, qr, qu, qd)
                        writeu16(bandMask :: buffer, maskAt + x, sa + sb * 256)
                        writeu16(bandMask :: buffer, maskAt + W + x, sc + sd * 256)
                    end
                elseif misOn and p > 0 then
                    -- Plates on paint, per block: where the colour plate's light falls in a darker
                    -- tone tier than the key (plate 1) or a lighter one (plate 2) - tone and shadow
                    -- edges - or else where a colour plate's dot screen inks the block.
                    if anyShadow and readu8(shadowMask, math.min(x + 2, lastX)) ~= 0 then
                        nextLight = 0
                    end
                    local t1, t2 = PLATE_TIER[bitExtract(aa, 8, 8) + 1], PLATE_TIER[nextLight + 1]
                    if t2 > t1 then
                        slot = plateA
                    elseif t2 < t1 then
                        slot = plateA + 1
                    elseif t2 ~= PLATE_CLEAN then
                        -- The tone's one inking plate and its dot size.
                        local on = PLATE_ON[t2]
                        if readu8(plateScreen, scrRow + x + on) < PLATE_DOT[t2] then
                            slot = plateA + on
                        end
                    end
                end
                if
                    p >= bucketLo
                    and p <= bucketHi
                    and qr >= bucketLo
                    and qr <= bucketHi
                    and qd >= bucketLo
                    and qd <= bucketHi
                    and qx >= bucketLo
                    and qx <= bucketHi
                    and not split
                then
                    -- Four ground pixels in one distance bucket and one ink slot.
                    inSky = false
                    local at = bucketAt + slot * inkStep
                    local ab = readu32(attrBuf, po + 4)
                    local ma, mb, mc, md
                    if misOn then
                        ma, mb = bitBand(nc, 255), bitBand(nd, 255)
                        mc = readu8(attrBuf, pd + misOff)
                        md = readu8(attrBuf, pd + misOff + 4)
                    else
                        ma, mb, mc, md = bitBand(aa, 255), bitBand(ab, 255), bitBand(ac, 255), bitBand(ad, 255)
                    end
                    local shade =
                        readu8(shadeLut, readu32(patternBuf, po) + bitExtract(aa, 8, 8))
                    if shade >= CONTOUR then
                        shade += contourOf(po, aa)
                    end
                    writeu32(out, po, readu32(colours, at + ma * codes4 + shade))
                    shade = readu8(
                        shadeLut,
                        readu32(patternBuf, po + 4) + bitExtract(ab, 8, 8)
                    )
                    if shade >= CONTOUR then
                        shade += contourOf(po + 4, ab)
                    end
                    writeu32(out, po + 4, readu32(colours, at + mb * codes4 + shade))
                    shade =
                        readu8(shadeLut, readu32(patternBuf, pd) + bitExtract(ac, 8, 8))
                    if shade >= CONTOUR then
                        shade += contourOf(pd, ac)
                    end
                    writeu32(out, pd, readu32(colours, at + mc * codes4 + shade))
                    shade = readu8(
                        shadeLut,
                        readu32(patternBuf, pd + 4) + bitExtract(ad, 8, 8)
                    )
                    if shade >= CONTOUR then
                        shade += contourOf(pd + 4, ad)
                    end
                    writeu32(out, pd + 4, readu32(colours, at + md * codes4 + shade))
                else
                    if p <= 0 or qr <= 0 or qd <= 0 or qx <= 0 then
                        if not inSky or allSky then
                            inSky, allSky = true, false
                            nRuns += 1
                            runs[nRuns * 3 - 2], runs[nRuns * 3] = x, 0
                        end
                        runs[nRuns * 3 - 1] = x + 1
                    else
                        inSky = false
                    end
                    if not split then
                        sa, sb, sc, sd = slot, slot, slot, slot
                    end
                    if p > 0 then
                        paint(po, p, sa, if misOn then nc else aa)
                    end
                    if qr > 0 then
                        paint(po + 4, qr, sb, if misOn then nd else readu32(attrBuf, po + 4))
                    end
                    if qd > 0 then
                        paint(
                            pd,
                            qd,
                            sc,
                            if misOn then readu32(attrBuf, pd + misOff) else ac
                        )
                    end
                    if qx > 0 then
                        paint(
                            pd + 4,
                            qx,
                            sd,
                            if misOn then readu32(attrBuf, pd + misOff + 4) else ad
                        )
                    end
                end
                ql = qr
            end
            writeu32(attrBuf, misAt, saved0)
            writeu32(attrBuf, misAt + 4, saved1)
        end
        for y = iy, iy + 1 do
            local ndcY = ndcYs[y + 1]
            local upRow, sunRow = fU + ndcY * uU, fL + ndcY * uL
            -- The row's rays span a plane with normal right x (fwd + ndcY up) ~ (up - ndcY fwd); the
            -- sun glow can only reach the row when the sun is within the glow angle of that plane.
            local sunInRow = math.abs(uL - ndcY * fL) / math.sqrt(1 + ndcY * ndcY) <= glowSin
            local eRow = eF + ndcY * eU
            local haloSkyX, haloSkyLvl = -2, 0
            local gd0, gd1, gd2, gd3, sk0, sk1, sk2, sk3 = 1, 0, 1, 0, 1, 0, 1, 0
            if halo then
                local c = 1 + ndcY * ndcY
                if gndT >= 0 then
                    gd0, gd1, gd2, gd3 =
                        quadSpans(eR * eR - gndT, 2 * eRow * eR, eRow * eRow - gndT * c)
                end
                -- ed < 0: one side of eRow + ndcX eR = 0.
                local h0, h1 = 0, lastCol
                if eR > 0 then
                    h1 = col(-eRow / eR, true)
                elseif eR < 0 then
                    h0 = col(-eRow / eR, false)
                elseif eRow >= 0 then
                    h0, h1 = 1, 0
                end
                if skyT <= 0 then
                    sk0, sk1 = h0, h1
                else
                    sk0, sk1, sk2, sk3 =
                        quadSpans(skyT - eR * eR, -2 * eRow * eR, skyT * c - eRow * eRow)
                    sk0, sk1 = math.max(sk0, h0), math.min(sk1, h1)
                    sk2, sk3 = math.max(sk2, h0), math.min(sk3, h1)
                end
            end
            local gndOn, skyOn = gd0 <= gd1 or gd2 <= gd3, sk0 <= sk1 or sk2 <= sk3
            local rowO = (y - t.rowOff) * rowBytes
            local skyPrevX = -2
            -- The sun's glow and the halo reach only these columns; the rest of the sky is plain.
            local from, to = W, -1
            if sunInRow then
                if glowCos > 0.05 then
                    -- sunDot > glowCos, as a quadratic in ndcX like the halo's (a little looser).
                    local g2 = glowCos * glowCos * 0.9999
                    local a1, b1, a2, b2 = quadSpans(
                        g2 - rL * rL,
                        -2 * sunRow * rL,
                        g2 * (1 + ndcY * ndcY) - sunRow * sunRow
                    )
                    if a1 <= b1 then
                        from, to = a1, b1
                    end
                    if a2 <= b2 then
                        from, to = math.min(from, a2), math.max(to, b2)
                    end
                else
                    from, to = 0, lastX
                end
            end
            if sk0 <= sk1 then
                from, to = math.min(from, sk0), math.max(to, sk1)
            end
            if sk2 <= sk3 then
                from, to = math.min(from, sk2), math.max(to, sk3)
            end
            -- Whole pixel pairs.
            from -= from % 2
            to += 1 - to % 2
            for r = 1, nRuns * 3, 3 do
                local whole = runs[r + 2] == 1
                local x0, x1 = runs[r], runs[r + 1]
                if whole then
                    if from > x1 or to < x0 then
                        skyRow(rowO, x0, x1, ndcY, upRow)
                        continue
                    end
                    if x0 < from then
                        skyRow(rowO, x0, from - 1, ndcY, upRow)
                        x0 = from
                    end
                    if x1 > to then
                        skyRow(rowO, to + 1, x1, ndcY, upRow)
                        x1 = to
                    end
                end
                for x = x0, x1 do
                    local o = rowO + x * 4
                    if not whole and readf32(iwBuf, o) > 0 then
                        continue
                    end
                    -- Gradient and haze density are sampled on even pixels (the dots stay per pixel).
                    if bit32.band(x, 1) == 0 or skyPrevX ~= x - 1 then
                        local upness = (upRow + ndcXs[x + 1] * rU) * readf32(invLenBuf, o)
                        skySi = if upness > 0 then math.floor(upness * skyMax) else 0
                        skyHaze = if haze and upness < 0.35
                            then (0.35 - (if upness > 0 then upness else 0))
                                * 1.5714
                                * 0.55
                                * atmo
                                * 0.318
                            else -1
                        skyPrevX = x
                    end
                    local si = skySi
                    local skyIdx = (if si > skyMax then skyMax else si) + 1
                    if skyHaze > 0 and readf32(dotBuf, o) < skyHaze then
                        skyIdx = SKY_STEPS + si + 1
                    end
                    local colour = skyLut[skyIdx]
                    local plainSky = true
                    if stars then
                        local ndcX, invLen = ndcXs[x + 1], readf32(invLenBuf, o)
                        local cx = (fx + ndcX * rx + ndcY * ux) * invLen * 90 // 1
                        local cy = (fy + ndcX * ry + ndcY * uy) * invLen * 90 // 1
                        local cz = (fz + ndcX * rz + ndcY * uz) * invLen * 90 // 1
                        if cx ~= starX or cy ~= starY or cz ~= starZ then
                            starX, starY, starZ, star = cx, cy, cz, isStar(cx, cy, cz)
                        end
                        if star then
                            colour = starOver(colour)
                            plainSky = false
                        end
                    end
                    local sunDot = if sunInRow
                        then (sunRow + ndcXs[x + 1] * rL) * readf32(invLenBuf, o)
                        else -2
                    if sunInRow and sunDot > glowCos then
                        if sunDot > sunCos then
                            local edge = (sunDot - sunCos) / math.max(1 - sunCos, 1e-6)
                            colour = if edge < 0.12 then rgb(24, 18, 10) else rgb(255, 236, 150)
                            plainSky = false
                        else
                            local cov = (sunDot - glowCos) / (sunCos - glowCos)
                            local dot = if cel then 0.125 else readf32(dotBuf, o)
                            if dot < cov * cov * 0.25 then
                                colour = rgb(255, 214, 110)
                                plainSky = false
                            elseif
                                misOn
                                and not cel
                                and x >= 2
                                and readf32(dotBuf, o - 8) < cov * cov * 0.25
                            then
                                -- The glow's dot plate printed 2 px right, in its complement.
                                local cr, cg, cb =
                                    colour % 256, (colour // 256) % 256, (colour // 65536) % 256
                                colour = rgb(
                                    plateMix(
                                        cr,
                                        cg,
                                        cb,
                                        SUN_PLATE_R,
                                        SUN_PLATE_G,
                                        SUN_PLATE_B,
                                        PLATE_GHOST_K * strength
                                    )
                                )
                                plainSky = false
                            end
                        end
                    end
                    if skyOn and ((x >= sk0 and x <= sk1) or (x >= sk2 and x <= sk3)) then
                        -- Strength is sampled on even pixels (a smooth glow), like the sky gradient.
                        if bit32.band(x, 1) == 0 or haloSkyX ~= x - 1 then
                            haloSkyX = x
                            haloSkyLvl = 0
                            -- Closest approach of the view ray to the core: b^2 = |e|^2 - (e.d)^2.
                            local invLen = readf32(invLenBuf, o)
                            local ed = (eRow + ndcXs[x + 1] * eR) * invLen
                            local b2 = eE - ed * ed
                            if ed < 0 and b2 < RA2 then
                                local b = math.sqrt(b2)
                                local k = (RA - b) * shellInv
                                k = if k > 1 then 1 else k * (0.35 + 0.65 * k)
                                -- Day side of the shell at the closest point (e - d (e.d)).
                                local ndcX = ndcXs[x + 1]
                                local cx = ex - (fx + ndcX * rx + ndcY * ux) * invLen * ed
                                local cy = ey - (fy + ndcX * ry + ndcY * uy) * invLen * ed
                                local cz = ez - (fz + ndcX * rz + ndcY * uz) * invLen * ed
                                local day = (cx * lx + cy * ly + cz * lz) / math.max(b, 1e-3)
                                k *= haloK * (0.3 + 0.7 * math.clamp(day + 0.35, 0, 1))
                                haloSkyLvl = math.floor(k * HALO_LEVELS)
                            end
                        end
                        local lvl = haloSkyLvl
                        do
                            if lvl > 0 then
                                if plainSky then
                                    local hk = -(skyIdx * 32 + lvl)
                                    if hk ~= memoKey then
                                        local c = haloCache[hk]
                                        if not c then
                                            c = blendHalo(colour, lvl / HALO_LEVELS)
                                            haloCache[hk] = c
                                        end
                                        memoKey, memoColour = hk, c
                                    end
                                    colour = memoColour
                                else
                                    colour = blendHalo(colour, lvl / HALO_LEVELS)
                                end
                            end
                        end
                    end
                    writeu32(out, o, colour)
                end
            end
            if gndOn then
                veilRow(eRow, rowO, gd0, gd1)
                veilRow(eRow, rowO, gd2, gd3)
            end
        end
    end

    if misOn then
        -- The row pairs just outside the band (another band's ink) also fringe into it. Only
        -- one of their rows is stored, so the ink test runs on that row, reading the pixel
        -- itself for the missing neighbour.
        local function outsideSeeds(ry: number, pairY: number)
            if ry < t.geoTop - 1 or ry > t.geoBottom + 1 then
                return
            end
            local so = (ry - t.rowOff) * rowBytes
            local upBytes = if ry - 1 >= t.rowOff then rowBytes else 0
            local downBytes = if ry + 1 <= storedLast then rowBytes else 0
            local lastX = W - 1
            local ql = readf32(iwBuf, so)
            for x = 0, lastX, 2 do
                local po = so + x * 4
                local p = readf32(iwBuf, po)
                local qr = if x < lastX then readf32(iwBuf, po + 4) else p
                local qu = readf32(iwBuf, po - upBytes)
                local qd = readf32(iwBuf, po + downBytes)
                local ink
                local r = p * SMOOTH
                if
                    p > 0
                    and (ql - p) ^ 2 + (qr - p) ^ 2 + (qu - p) ^ 2 + (qd - p) ^ 2 <= r * r
                    and readu32(attrBuf, po) < 1048576
                then
                    -- Smooth terrain (see groundRun): no ink.
                    ql = qr
                    continue
                elseif p <= 0 then
                    ink = ql > 0 or qr > 0 or qu > 0 or qd > 0
                else
                    local qmin = math.min(math.min(ql, qr), math.min(qu, qd))
                    local qmax = math.max(math.max(ql, qr), math.max(qu, qd))
                    ink = p > qmin * (1.055 + 0.3 * p) or qmax > p * (1.055 + 0.3 * qmax)
                    if not ink then
                        local id = bit32.rshift(readu32(attrBuf, po), 19)
                        if id > 1 then
                            ink = (
                                x > 0
                                and bit32.rshift(readu32(attrBuf, po - 4), 19) ~= id
                            )
                                or (x < lastX and bit32.rshift(readu32(attrBuf, po + 4), 19) ~= id)
                                or bit32.rshift(readu32(attrBuf, po - upBytes), 19) ~= id
                                or bit32.rshift(readu32(attrBuf, po + downBytes), 19)
                                    ~= id
                        elseif p > creaseMin and qmin > 0 then
                            ink = math.max(math.abs(ql + qr - 2 * p), math.abs(qu + qd - 2 * p))
                                > p * (0.16 + 0.4 * p)
                        end
                    end
                end
                if ink then
                    nSeeds += 1
                    (seedX :: { number })[nSeeds], (seedY :: { number })[nSeeds] = x, pairY;
                    (seedW :: { number })[nSeeds] = if p > 0
                        then p
                        else math.max(math.max(ql, qr), math.max(qu, qd))
                end
                ql = qr
            end
        end
        if t.bandY0 > 0 and t.bandY0 - 1 >= t.rowOff then
            outsideSeeds(t.bandY0 - 1, t.bandY0 - 2)
        end
        if t.bandY1 <= storedLast then
            outsideSeeds(t.bandY1, t.bandY1)
        end
    end

    if nSeeds > 0 then
        local sx, sy, mask = seedX :: { number }, seedY :: { number }, bandMask :: buffer
        local edgeStrength = strength * math.clamp(Comic.MISREG_OUTLINE_STRENGTH, 0, 1)
        local cache = (t :: any).misCache :: { [number]: number }?
        if
            not cache
            or (t :: any).misCacheN > PLATE_CACHE_MAX
            or (t :: any).misCacheS ~= edgeStrength
        then
            cache = {}
            (t :: any).misCache, (t :: any).misCacheN, (t :: any).misCacheS = cache, 0, edgeStrength
        end
        local kStep = PLATE_K_STEP * edgeStrength
        local tints = cache :: { [number]: number }
        local y0, y1 = t.bandY0, t.bandY1
        local rowOff = t.rowOff
        local sw = seedW :: { number }
        local halfW, halfH = W * 0.5, H * 0.5
        local speed = 1 + PLATE_SPEED * math.clamp((P :: any).speedLines or 0, 0, 1)
        local added = 0
        -- Recolours the paint, rim and sky pixels of the 2x2 block at (bx, by) with `plate`.
        local function fringe(bx: number, by: number, plate: number, level: number)
            if bx < 0 or bx > lastCol or by < y0 or by >= y1 then
                return
            end
            for py = by, math.min(by + 1, y1 - 1) do
                local mo = (py - y0) * W
                local po = (py - rowOff) * rowBytes
                for px = bx, math.min(bx + 1, lastCol) do
                    local o = po + px * 4
                    if readu8(mask, mo + px) == 1 and readf32(iwBuf, o) > 0 then
                        continue
                    end
                    local c = readu32(out, o)
                    local key = c * 64 + plate * 32 + level
                    local tinted = tints[key]
                    if not tinted then
                        tinted = plateTint(c, plate, level * kStep)
                        tints[key] = tinted
                        added += 1
                    end
                    writeu32(out, o, tinted)
                end
            end
        end
        for i = 1, nSeeds do
            local x, iy = sx[i], sy[i]
            local dx, dy = (x - halfW) / halfW, (iy - halfH) / halfH
            local r2 = dx * dx + dy * dy
            -- Fades with distance like the ink, so far hills don't turn to fringe.
            local fade = math.clamp((1 / sw[i] - 60) / 220, 0, 0.75)
            local s = (1 + PLATE_RADIAL * (if r2 > 1 then 1 else r2)) * speed * (1 - fade)
            local level = math.min(s * PLATE_LEVELS_PER_UNIT + 0.5, PLATE_LEVEL_MAX) // 1
            if level > 0 then
                fringe(x + 2, iy - 2, 1, level)
                fringe(x - 2, iy + 2, 2, level)
            end
        end
        (t :: any).misCacheN += added
    end
end

-- Per-pixel halftone dot distances (squared, to the rotated dot centre) for effects drawn
-- over a resolved target (ComicFx).
function Comic.dotScreen(t: Target, tanX: number, tanY: number): buffer
    return tablesFor(t, tanX, tanY).dot
end

return Comic
