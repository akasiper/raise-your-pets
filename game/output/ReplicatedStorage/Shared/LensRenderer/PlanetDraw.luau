-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/PlanetDraw.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Draws one planet view (camera, streamed chunk meshes, far planet, props) into a Comic
-- target and resolves it. PlanetWorld.render calls it on the whole frame; parallel band
-- workers (PlanetBands) call it on a row band with mirrored meshes, so both paths share
-- every pixel rule.

local Comic = require(script.Parent.Comic)
local ComicFx = require(script.Parent.ComicFx)

local PlanetDraw = {}

-- Slim mesh as drawn (and as mirrored to band workers).
export type DrawMesh = {
    verts: { number }, -- x, y, z per vertex (world space)
    light: { number }, -- 0..255 per vertex
    tris: { number }, -- 1-based vertex indices, 3 per triangle
    mats: { number }?, -- PALETTE id per triangle
    vertCount: number,
    centerX: number?, -- bounding sphere (chunks), used to skip chunks outside a row band
    centerY: number?,
    centerZ: number?,
    boundRadius: number?,
}

-- Props draw in one albedo, or per triangle (mats = part index) from albedos[part + 1].
export type Prop = DrawMesh & { albedo: number, id: number, albedos: { number }? }

export type View = {
    ex: number,
    ey: number,
    ez: number,
    fx: number,
    fy: number,
    fz: number,
    rx: number,
    ry: number,
    rz: number,
    ux: number,
    uy: number,
    uz: number,
    tanX: number,
    tanY: number,
    chunks: { string }, -- visible chunk keys, front to back
    farSkip: number, -- far-planet triangles touching this sphere around the player are skipped
    px: number,
    py: number,
    pz: number,
    props: { Prop },
    particles: { number }?, -- ComicFx.projectParticles layout (screen space)
    resolve: ComicFx.FxParams,
}

PlanetDraw.ID_TERRAIN = 1
PlanetDraw.FAR_DEPTH_BIAS = 0.88 -- streamed terrain always wins where both exist
-- Occlusion floors are rebuilt before chunk OCCLUSION_AFTER, then x3, x9, ... (front to back).
local OCCLUSION_AFTER = 12

-- Terrain material colours by Lumina material id (dirt, grass, sand, rock, water, snow).
local PALETTE: { [number]: number } = {
    [1] = Comic.pack(115, 71, 41),
    [2] = Comic.pack(71, 158, 56),
    [3] = Comic.pack(219, 199, 115),
    [4] = Comic.pack(122, 128, 138),
    [5] = Comic.pack(40, 90, 160),
    [6] = Comic.pack(236, 242, 250),
}
PlanetDraw.PALETTE = PALETTE

-- Triangles per cluster: a row band transforms and walks only the clusters it overlaps.
local CLUSTER_TRIS = 24

type Clusters = {
    count: number,
    cx: { number },
    cy: { number },
    cz: { number },
    radius: { number },
    verts: { { number } }, -- 0-based vertex offsets (index * 3) used by each cluster
    ofTri: { number }, -- cluster per triangle
    runs: { number }, -- first triangle, last triangle, cluster (consecutive, in mesh order)
}

-- Splits a mesh's triangles into spatial clusters (longest-axis midpoint splits of centroids),
-- each with the vertices it uses and a bounding sphere. Built once per mesh table.
local function clustersOf(mesh: DrawMesh): Clusters
    local cached = (mesh :: any).clusters :: Clusters?
    if cached then
        return cached
    end
    local verts, tris = mesh.verts, mesh.tris
    local nt = #tris // 3
    local cenX, cenY, cenZ = table.create(nt, 0), table.create(nt, 0), table.create(nt, 0)
    local order = table.create(nt, 0)
    for i = 1, nt do
        local a, b, c = (tris[i * 3 - 2] - 1) * 3, (tris[i * 3 - 1] - 1) * 3, (tris[i * 3] - 1) * 3
        cenX[i] = verts[a + 1] + verts[b + 1] + verts[c + 1]
        cenY[i] = verts[a + 2] + verts[b + 2] + verts[c + 2]
        cenZ[i] = verts[a + 3] + verts[b + 3] + verts[c + 3]
        order[i] = i
    end
    local out: Clusters = {
        count = 0,
        cx = {},
        cy = {},
        cz = {},
        radius = {},
        verts = {},
        ofTri = table.create(nt, 1),
    }
    local stamp = table.create(mesh.vertCount, 0)
    local stack = { 1, nt }
    while #stack > 0 do
        local hi = table.remove(stack) :: number
        local lo = table.remove(stack) :: number
        if hi - lo + 1 > CLUSTER_TRIS then
            local minX, minY, minZ = math.huge, math.huge, math.huge
            local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
            for k = lo, hi do
                local i = order[k]
                local x, y, z = cenX[i], cenY[i], cenZ[i]
                if x < minX then
                    minX = x
                end
                if x > maxX then
                    maxX = x
                end
                if y < minY then
                    minY = y
                end
                if y > maxY then
                    maxY = y
                end
                if z < minZ then
                    minZ = z
                end
                if z > maxZ then
                    maxZ = z
                end
            end
            local key, split
            if maxX - minX >= maxY - minY and maxX - minX >= maxZ - minZ then
                key, split = cenX, (minX + maxX) * 0.5
            elseif maxY - minY >= maxZ - minZ then
                key, split = cenY, (minY + maxY) * 0.5
            else
                key, split = cenZ, (minZ + maxZ) * 0.5
            end
            -- In-place partition around the box midpoint (no sort: every band worker builds
            -- these for every streamed chunk).
            local a, b = lo, hi
            while a <= b do
                if key[order[a]] < split then
                    a += 1
                else
                    order[a], order[b] = order[b], order[a]
                    b -= 1
                end
            end
            local mid = a - 1
            if mid < lo or mid >= hi then
                mid = (lo + hi) // 2 -- coincident centroids: any split culls exactly
            end
            table.insert(stack, lo)
            table.insert(stack, mid)
            table.insert(stack, mid + 1)
            table.insert(stack, hi)
        elseif hi >= lo then
            local ci = out.count + 1
            out.count = ci
            local used = {}
            local sx, sy, sz = 0, 0, 0
            for k = lo, hi do
                local i = order[k]
                out.ofTri[i] = ci
                for j = i * 3 - 2, i * 3 do
                    local v = tris[j]
                    if stamp[v] ~= ci then
                        stamp[v] = ci
                        local o = (v - 1) * 3
                        table.insert(used, o)
                        sx += verts[o + 1]
                        sy += verts[o + 2]
                        sz += verts[o + 3]
                    end
                end
            end
            local n = #used
            sx, sy, sz = sx / n, sy / n, sz / n
            local r2 = 0
            for _, o in used do
                local dx, dy, dz = verts[o + 1] - sx, verts[o + 2] - sy, verts[o + 3] - sz
                r2 = math.max(r2, dx * dx + dy * dy + dz * dz)
            end
            out.cx[ci], out.cy[ci], out.cz[ci] = sx, sy, sz
            out.radius[ci] = math.sqrt(r2) * 1.001 + 0.01
            out.verts[ci] = used
        end
    end
    -- Runs of consecutive triangles in one cluster (first, last, cluster): drawing walks the
    -- runs of visible clusters in mesh order instead of testing every triangle.
    local ofTri = out.ofTri
    local runs = {}
    local t = 1
    while t <= nt do
        local c = ofTri[t]
        local first = t
        while t < nt and ofTri[t + 1] == c do
            t += 1
        end
        table.insert(runs, first)
        table.insert(runs, t)
        table.insert(runs, c)
        t += 1
    end
    out.runs = runs;
    (mesh :: any).clusters = out
    return out
end

-- Refits each cluster's bounding sphere to the mesh's current vertices (same fit as clustersOf).
local function refitClusters(cl: Clusters, verts: { number })
    local cx, cy, cz, radius = cl.cx, cl.cy, cl.cz, cl.radius
    for ci = 1, cl.count do
        local used = cl.verts[ci]
        local sx, sy, sz = 0, 0, 0
        for _, o in used do
            sx += verts[o + 1]
            sy += verts[o + 2]
            sz += verts[o + 3]
        end
        local n = #used
        sx, sy, sz = sx / n, sy / n, sz / n
        local r2 = 0
        for _, o in used do
            local dx, dy, dz = verts[o + 1] - sx, verts[o + 2] - sy, verts[o + 3] - sz
            r2 = math.max(r2, dx * dx + dy * dy + dz * dz)
        end
        cx[ci], cy[ci], cz[ci] = sx, sy, sz
        radius[ci] = math.sqrt(r2) * 1.001 + 0.01
    end
end

local function sameTris(a: { number }, b: { number }): boolean
    if a == b then
        return true
    end
    local n = #a
    if #b ~= n then
        return false
    end
    for i = 1, n do
        if a[i] ~= b[i] then
            return false
        end
    end
    return true
end

-- Props arrive as new tables every frame (and as separate copies in every band worker), so
-- their cluster partition is kept per prop id while the triangle list is unchanged and only
-- the bounding spheres follow the moved vertices. Any partition culls exactly.
local function propClustersOf(cache: { [number]: any }, mesh: DrawMesh, id: number): Clusters
    local entry = cache[id]
    if entry and entry.vertCount == mesh.vertCount and sameTris(entry.tris, mesh.tris) then
        local cl = entry.clusters :: Clusters
        -- Unmoved props hand back the same vertex table (already fitted).
        if entry.verts ~= mesh.verts then
            refitClusters(cl, mesh.verts)
            entry.verts = mesh.verts
        end
        (mesh :: any).clusters = cl
        return cl
    end
    local cl = clustersOf(mesh)
    cache[id] = { tris = mesh.tris, vertCount = mesh.vertCount, clusters = cl, verts = mesh.verts }
    return cl
end

-- Returns geometry and resolve milliseconds.
function PlanetDraw.draw(
    target: Comic.Target,
    view: View,
    meshes: { [string]: DrawMesh },
    far: DrawMesh?
): (number, number)
    local started = os.clock()
    Comic.begin(target)
    local R = view.resolve
    target.contourOn = R.style ~= "cel"
        and bit32.btest(R.shading or Comic.SHADING_ALL, Comic.SHADE_CONTOUR)
    local ex, ey, ez = view.ex, view.ey, view.ez
    local fx, fy, fz = view.fx, view.fy, view.fz
    local rx, ry, rz = view.rx, view.ry, view.rz
    local ux, uy, uz = view.ux, view.uy, view.uz
    local sx, sy = 1 / view.tanX, 1 / view.tanY
    local scratch = (target :: any).scratch or {}
    local skipV = (target :: any).skipV or {}
    (target :: any).scratch = scratch;
    (target :: any).skipV = skipV
    local raster = Comic.rasterScreen
    local W, H = target.width, target.height
    local hw, hh = W * 0.5, H * 0.5
    local top, bottom = target.rowMin, target.rowMax + 1
    local near = Comic.NEAR_W
    local palIdx = table.create(#PALETTE + 1, 0)
    for m = 0, #PALETTE do
        palIdx[m + 1] = Comic.paletteIndex(target, PALETTE[m] or PALETTE[1])
    end
    local px, py, pz = view.px, view.py, view.pz

    -- Clip-space fallback for triangles crossing the near plane.
    local function clipTri(verts, light, a: number, b: number, c: number, mat: number, id: number)
        local function clip(v: number): (number, number, number)
            local o = (v - 1) * 3
            local dx, dy, dz = verts[o + 1] - ex, verts[o + 2] - ey, verts[o + 3] - ez
            return (dx * rx + dy * ry + dz * rz) * sx,
                (dx * ux + dy * uy + dz * uz) * sy,
                dx * fx + dy * fy + dz * fz
        end
        local ax, ay, aw = clip(a)
        local bx, by, bw = clip(b)
        local cx, cy, cw = clip(c)
        Comic.triangleMat(
            target,
            ax,
            ay,
            aw,
            light[a],
            bx,
            by,
            bw,
            light[b],
            cx,
            cy,
            cw,
            light[c],
            mat,
            id
        )
    end

    -- Row band as two view-space planes (y = vw * tanY * ndc), for chunk bounding spheres.
    local tanY = view.tanY
    local bandTop = (1 - 2 * top / H) * tanY
    local bandBottom = (1 - 2 * bottom / H) * tanY
    local topNorm = math.sqrt(1 + bandTop * bandTop)
    local bottomNorm = math.sqrt(1 + bandBottom * bandBottom)
    local fullFrame = top <= 0 and bottom >= H
    -- True when a sphere (world centre, radius) can touch the band's rows.
    local function inBand(cx: number, cy: number, cz: number, r: number): boolean
        if fullFrame then
            return true
        end
        local dx, dy, dz = cx - ex, cy - ey, cz - ez
        local vw = dx * fx + dy * fy + dz * fz
        local vy = dx * ux + dy * uy + dz * uz
        return not (vy - vw * bandTop > r * topNorm or vw * bandBottom - vy > r * bottomNorm)
    end
    local clusterOn = {}
    local propCache = (target :: any).propClusters or {}
    (target :: any).propClusters = propCache

    -- Occlusion: after the nearest chunks are drawn (front to back), the band's nearest-depth
    -- floor per 8-column tile is taken from the depth buffer; a later cluster whose nearest
    -- possible point is behind that floor everywhere it could cover can't win a depth test.
    -- Exact: the floor only rises as more is drawn, and is rebuilt every frame. The far planet
    -- is tested too, with its nearest 1/w scaled by its depth bias.
    local TILE = 8
    local tiles = (W + TILE - 1) // TILE
    local tileMin = (target :: any).tileMin :: { number }?
    if not tileMin or #tileMin ~= tiles then
        tileMin = table.create(tiles, 0);
        (target :: any).tileMin = tileMin
    end
    local occReady = false
    local occFragments = 0
    local iwBuf, rowOff = target.iw, target.rowOff
    local rowBytes = W * 4
    -- Walks each tile down the rows and stops at the first sky pixel (1/w = 0: nothing is
    -- behind it). Skipped while nothing was drawn since the last refresh (same floors).
    local function refreshOcclusion()
        if target.fragments == occFragments then
            return
        end
        occFragments = target.fragments
        local mins = tileMin :: { number }
        local rows = target.rowMax - target.rowMin + 1
        local first = (target.rowMin - rowOff) * rowBytes
        for k = 1, tiles do
            local x0 = (k - 1) * TILE
            local m = math.huge
            local o = first + x0 * 4
            if x0 + TILE <= W then
                for _ = 1, rows do
                    local v0, v1 = buffer.readf32(iwBuf, o), buffer.readf32(iwBuf, o + 4)
                    local v2, v3 = buffer.readf32(iwBuf, o + 8), buffer.readf32(iwBuf, o + 12)
                    local v4, v5 = buffer.readf32(iwBuf, o + 16), buffer.readf32(iwBuf, o + 20)
                    local v6, v7 = buffer.readf32(iwBuf, o + 24), buffer.readf32(iwBuf, o + 28)
                    if v1 < v0 then
                        v0 = v1
                    end
                    if v3 < v2 then
                        v2 = v3
                    end
                    if v5 < v4 then
                        v4 = v5
                    end
                    if v7 < v6 then
                        v6 = v7
                    end
                    if v2 < v0 then
                        v0 = v2
                    end
                    if v6 < v4 then
                        v4 = v6
                    end
                    if v4 < v0 then
                        v0 = v4
                    end
                    if v0 < m then
                        m = v0
                        if m <= 0 then
                            break
                        end
                    end
                    o += rowBytes
                end
            else
                for _ = 1, rows do
                    for x = 0, W - x0 - 1 do
                        local v = buffer.readf32(iwBuf, o + x * 4)
                        if v < m then
                            m = v
                        end
                    end
                    if m <= 0 then
                        break
                    end
                    o += rowBytes
                end
            end
            mins[k] = m
        end
        occReady = true
    end
    local xScale = hw / view.tanX
    local function occluded(cx: number, cy: number, cz: number, r: number, bias: number): boolean
        local dx, dy, dz = cx - ex, cy - ey, cz - ez
        local vw = dx * fx + dy * fy + dz * fz
        local nearW = vw - r
        if nearW < 1 then
            return false
        end
        local vx = dx * rx + dy * ry + dz * rz
        local hi, lo = vx + r, vx - r
        local x1 = hw + (if hi >= 0 then hi / nearW else hi / (vw + r)) * xScale
        local x0 = hw + (if lo <= 0 then lo / nearW else lo / (vw + r)) * xScale
        local k0 = math.max(x0 // TILE, 0) + 1
        local k1 = math.min(x1 // TILE, tiles - 1) + 1
        if k0 > k1 then
            return false
        end
        local iwNear = bias / nearW
        local mins = tileMin :: { number }
        for k = k0, k1 do
            if mins[k] <= iwNear then
                return false
            end
        end
        return true
    end

    -- Per-triangle material ids from mesh.mats (through matLut, default the terrain palette),
    -- or one palette index (fixedMat) for props.
    local function drawIndexed(
        mesh: DrawMesh,
        id: number,
        skipNear: number?,
        fixedMat: number?,
        matLut: { number }?,
        prop: boolean?
    )
        local verts, light, tris, mats = mesh.verts, mesh.light, mesh.tris, mesh.mats
        local bias = target.depthBias
        local skip2 = if skipNear then skipNear * skipNear else -1
        local cl = if prop then propClustersOf(propCache, mesh, id) else clustersOf(mesh)
        local anyOn = false
        local occ = occReady and id == PlanetDraw.ID_TERRAIN
        for ci = 1, cl.count do
            local ccx, ccy, ccz, cr = cl.cx[ci], cl.cy[ci], cl.cz[ci], cl.radius[ci]
            local on = inBand(ccx, ccy, ccz, cr) and not (occ and occluded(ccx, ccy, ccz, cr, bias))
            clusterOn[ci] = on
            if on then
                anyOn = true
            end
        end
        if not anyOn then
            return
        end
        for ci = 1, cl.count do
            if not clusterOn[ci] then
                continue
            end
            for _, o in cl.verts[ci] do
                local dx, dy, dz = verts[o + 1] - ex, verts[o + 2] - ey, verts[o + 3] - ez
                local vw = dx * fx + dy * fy + dz * fz
                if vw >= near then
                    local iw = 1 / vw
                    scratch[o + 1] = ((dx * rx + dy * ry + dz * rz) * sx * iw + 1) * hw
                    scratch[o + 2] = (1 - (dx * ux + dy * uy + dz * uz) * sy * iw) * hh
                    scratch[o + 3] = iw * bias
                else
                    scratch[o + 3] = 0
                end
                if skip2 > 0 then
                    local qx, qy, qz = verts[o + 1] - px, verts[o + 2] - py, verts[o + 3] - pz
                    skipV[o // 3 + 1] = qx * qx + qy * qy + qz * qz < skip2
                end
            end
        end
        local drawn = 0
        local runs = cl.runs
        for r = 1, #runs, 3 do
            if not clusterOn[runs[r + 2]] then
                continue
            end
            for t = runs[r] * 3 - 2, runs[r + 1] * 3, 3 do
                local a, b, c = tris[t], tris[t + 1], tris[t + 2]
                if skip2 > 0 and (skipV[a] or skipV[b] or skipV[c]) then
                    continue
                end
                local oa, ob, oc = (a - 1) * 3, (b - 1) * 3, (c - 1) * 3
                local ia, ib, ic = scratch[oa + 3], scratch[ob + 3], scratch[oc + 3]
                if ia > 0 and ib > 0 and ic > 0 then
                    local xa, ya = scratch[oa + 1], scratch[oa + 2]
                    local xb, yb = scratch[ob + 1], scratch[ob + 2]
                    local xc, yc = scratch[oc + 1], scratch[oc + 2]
                    if (xc - xa) * (yb - ya) - (yc - ya) * (xb - xa) <= 1e-9 then
                        continue
                    end
                    if
                        (xa < 0 and xb < 0 and xc < 0)
                        or (xa > W and xb > W and xc > W)
                        or (ya < top and yb < top and yc < top)
                        or (ya > bottom and yb > bottom and yc > bottom)
                    then
                        continue
                    end
                    local mat = fixedMat
                        or (matLut or palIdx)[((mats :: { number })[(t + 2) // 3] or 1) + 1]
                    drawn += 1
                    raster(
                        target,
                        xa,
                        ya,
                        ia,
                        light[a],
                        xb,
                        yb,
                        ib,
                        light[b],
                        xc,
                        yc,
                        ic,
                        light[c],
                        mat,
                        id
                    )
                elseif ia > 0 or ib > 0 or ic > 0 then
                    local mat = fixedMat
                        or (matLut or palIdx)[((mats :: { number })[(t + 2) // 3] or 1) + 1]
                    clipTri(verts, light, a, b, c, mat, id)
                end
            end
        end
        target.triangles += drawn
    end

    -- A due refresh waits for the next chunk drawn in the band (nothing is written between).
    local occAt = OCCLUSION_AFTER
    local occDue = false
    for i, key in view.chunks do
        if i == occAt then
            occDue = true
            occAt = occAt * 3
        end
        local mesh = meshes[key]
        if mesh and mesh.vertCount > 0 then
            local br = mesh.boundRadius
            if not fullFrame and br then
                local dx = (mesh.centerX :: number) - ex
                local dy = (mesh.centerY :: number) - ey
                local dz = (mesh.centerZ :: number) - ez
                local vw = dx * fx + dy * fy + dz * fz
                local vy = dx * ux + dy * uy + dz * uz
                local r = br + 1
                if vy - vw * bandTop > r * topNorm or vw * bandBottom - vy > r * bottomNorm then
                    continue
                end
            end
            if occDue then
                occDue = false
                refreshOcclusion()
            end
            drawIndexed(mesh, PlanetDraw.ID_TERRAIN)
        end
    end
    if far then
        target.depthBias = PlanetDraw.FAR_DEPTH_BIAS
        drawIndexed(far, PlanetDraw.ID_TERRAIN, if view.farSkip > 0 then view.farSkip else nil)
        target.depthBias = 1
    end
    for _, prop in view.props do
        local albedos = prop.albedos
        if albedos then
            local lut = table.create(#albedos)
            for i, a in albedos do
                lut[i] = Comic.paletteIndex(target, a)
            end
            drawIndexed(prop, prop.id, nil, nil, lut, true)
        else
            drawIndexed(prop, prop.id, nil, Comic.paletteIndex(target, prop.albedo), nil, true)
        end
    end

    local resolveAt = os.clock()
    Comic.resolve(target, view.resolve)
    if view.particles then
        ComicFx.drawParticles(target, view.resolve, view.particles)
    end
    ComicFx.speedLines(target, view.resolve)
    local done = os.clock()
    return (resolveAt - started) * 1000, (done - resolveAt) * 1000
end

return PlanetDraw
