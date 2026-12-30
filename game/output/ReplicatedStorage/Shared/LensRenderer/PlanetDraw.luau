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
    hx: { number }, -- half extents of the cluster's bounding box
    hy: { number },
    hz: { number },
    verts: { { number } }, -- 1-based indices of the vertices used by each cluster
    ofTri: { number }, -- cluster per triangle
    runs: { number }, -- first triangle, last triangle, cluster (consecutive, in mesh order)
}

-- Fits cluster `ci`'s bounding box to the given vertices. Terrain is flat, so a box holds far
-- less empty space than a sphere and fewer clusters outside a row band are walked.
local function fitBox(cl: Clusters, ci: number, verts: { number })
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for _, v in cl.verts[ci] do
        local o = v * 3
        local x, y, z = verts[o - 2], verts[o - 1], verts[o]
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
    cl.cx[ci], cl.cy[ci], cl.cz[ci] = (minX + maxX) * 0.5, (minY + maxY) * 0.5, (minZ + maxZ) * 0.5
    cl.hx[ci] = (maxX - minX) * 0.5005 + 0.01
    cl.hy[ci] = (maxY - minY) * 0.5005 + 0.01
    cl.hz[ci] = (maxZ - minZ) * 0.5005 + 0.01
end

-- Splits a mesh's triangles into spatial clusters (longest-axis midpoint splits of centroids),
-- each with the vertices it uses and a bounding box. Built once per mesh table.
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
        hx = {},
        hy = {},
        hz = {},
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
            for k = lo, hi do
                local i = order[k]
                out.ofTri[i] = ci
                for j = i * 3 - 2, i * 3 do
                    local v = tris[j]
                    if stamp[v] ~= ci then
                        stamp[v] = ci
                        table.insert(used, v)
                    end
                end
            end
            out.verts[ci] = used
            fitBox(out, ci, verts)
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

-- Refits each cluster's bounding box to the mesh's current vertices.
local function refitClusters(cl: Clusters, verts: { number })
    for ci = 1, cl.count do
        fitBox(cl, ci, verts)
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
-- the bounding boxes follow the moved vertices. Any partition culls exactly.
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
    -- Projected x, y and 1/w per vertex, indexed like the triangle list.
    local screenX = (target :: any).screenX or {}
    local screenY = (target :: any).screenY or {}
    local screenIw = (target :: any).screenIw or {}
    local skipV = (target :: any).skipV or {}
    (target :: any).screenX = screenX;
    (target :: any).screenY = screenY;
    (target :: any).screenIw = screenIw;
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

    local clusterOn = {}
    local propCache = (target :: any).propClusters or {}
    (target :: any).propClusters = propCache

    -- The band's rows and the screen's sides as view-space planes (y = vw * tanY * ndc).
    local tanX, tanY = view.tanX, view.tanY
    local bandTop = (1 - 2 * top / H) * tanY
    local bandBottom = (1 - 2 * bottom / H) * tanY
    local topNorm = math.sqrt(1 + bandTop * bandTop)
    local bottomNorm = math.sqrt(1 + bandBottom * bandBottom)
    local sideNorm = math.sqrt(1 + tanX * tanX)
    local hidden = Comic.hidden
    local xScale, yScale = hw * sx, hh * sy
    local lastX, firstY, lastY = W - 1, target.rowMin, target.rowMax
    -- True when nothing inside a sphere (world centre, radius) can show: it is outside the band
    -- or wholly behind what is drawn already (Comic.hidden; exact, because depth only gets
    -- nearer while a frame is drawn). `bias` scales its nearest 1/w like the triangles in it.
    local function culled(cx: number, cy: number, cz: number, r: number, bias: number): boolean
        local dx, dy, dz = cx - ex, cy - ey, cz - ez
        local vw = dx * fx + dy * fy + dz * fz
        local vy = dx * ux + dy * uy + dz * uz
        if vy - vw * bandTop > r * topNorm or vw * bandBottom - vy > r * bottomNorm then
            return true
        end
        local vx = dx * rx + dy * ry + dz * rz
        local side = vw * tanX + r * sideNorm
        if vx > side or -vx > side then
            return true
        end
        local nearW, farW = vw - r, vw + r
        if nearW < near then
            return farW < near
        end
        -- Screen box of the sphere.
        local left, right, low, high = vx - r, vx + r, vy - r, vy + r
        local x0 = hw + left / (if left <= 0 then nearW else farW) * xScale
        local x1 = hw + right / (if right >= 0 then nearW else farW) * xScale
        local y0 = hh - high / (if high >= 0 then nearW else farW) * yScale
        local y1 = hh - low / (if low <= 0 then nearW else farW) * yScale
        return hidden(
            target,
            math.clamp(x0 // 1, 0, lastX),
            math.clamp(x1 // 1, 0, lastX),
            math.clamp(y0 // 1, firstY, lastY),
            math.clamp(y1 // 1, firstY, lastY),
            bias / nearW * 1.0001
        )
    end

    local afx, afy, afz = math.abs(fx), math.abs(fy), math.abs(fz)
    local aux, auy, auz = math.abs(ux), math.abs(uy), math.abs(uz)
    local arx, ary, arz = math.abs(rx), math.abs(ry), math.abs(rz)
    -- The same test for a box (world centre, half extents), through the view-space box around it.
    local function culledBox(
        cx: number,
        cy: number,
        cz: number,
        hx: number,
        hy: number,
        hz: number,
        bias: number
    ): boolean
        local dx, dy, dz = cx - ex, cy - ey, cz - ez
        local vw = dx * fx + dy * fy + dz * fz
        local ew = hx * afx + hy * afy + hz * afz
        local nearW, farW = vw - ew, vw + ew
        if farW < near then
            return true
        end
        local vy = dx * ux + dy * uy + dz * uz
        local eh = hx * aux + hy * auy + hz * auz
        local low, high = vy - eh, vy + eh
        if
            low > (if bandTop > 0 then farW else nearW) * bandTop
            or high < (if bandBottom > 0 then nearW else farW) * bandBottom
        then
            return true
        end
        local vx = dx * rx + dy * ry + dz * rz
        local es = hx * arx + hy * ary + hz * arz
        local side = farW * tanX + es
        if vx > side or -vx > side then
            return true
        end
        if nearW < near then
            return false
        end
        local left, right = vx - es, vx + es
        local x0 = hw + left / (if left <= 0 then nearW else farW) * xScale
        local x1 = hw + right / (if right >= 0 then nearW else farW) * xScale
        local y0 = hh - high / (if high >= 0 then nearW else farW) * yScale
        local y1 = hh - low / (if low <= 0 then nearW else farW) * yScale
        return hidden(
            target,
            math.clamp(x0 // 1, 0, lastX),
            math.clamp(x1 // 1, 0, lastX),
            math.clamp(y0 // 1, firstY, lastY),
            math.clamp(y1 // 1, firstY, lastY),
            bias / nearW * 1.0001
        )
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
        local ccx, ccy, ccz, chx, chy, chz = cl.cx, cl.cy, cl.cz, cl.hx, cl.hy, cl.hz
        for ci = 1, cl.count do
            local on = not culledBox(ccx[ci], ccy[ci], ccz[ci], chx[ci], chy[ci], chz[ci], bias)
            clusterOn[ci] = on
            if not on then
                continue
            end
            anyOn = true
            for _, v in cl.verts[ci] do
                local o = v * 3
                local dx, dy, dz = verts[o - 2] - ex, verts[o - 1] - ey, verts[o] - ez
                local vw = dx * fx + dy * fy + dz * fz
                if vw >= near then
                    local iw = 1 / vw
                    screenX[v] = ((dx * rx + dy * ry + dz * rz) * sx * iw + 1) * hw
                    screenY[v] = (1 - (dx * ux + dy * uy + dz * uz) * sy * iw) * hh
                    screenIw[v] = iw * bias
                else
                    screenIw[v] = 0
                end
                if skip2 > 0 then
                    local qx, qy, qz = verts[o - 2] - px, verts[o - 1] - py, verts[o] - pz
                    skipV[v] = qx * qx + qy * qy + qz * qz < skip2
                end
            end
        end
        if not anyOn then
            return
        end
        local drawn = 0
        local runs = cl.runs
        local lut = matLut or palIdx
        for r = 1, #runs, 3 do
            if not clusterOn[runs[r + 2]] then
                continue
            end
            for t = runs[r] * 3 - 2, runs[r + 1] * 3, 3 do
                local a, b, c = tris[t], tris[t + 1], tris[t + 2]
                local ia, ib, ic = screenIw[a], screenIw[b], screenIw[c]
                if ia > 0 and ib > 0 and ic > 0 then
                    -- Most triangles of a visible cluster miss the band's rows: test that first.
                    local ya, yb, yc = screenY[a], screenY[b], screenY[c]
                    if
                        (ya < top and yb < top and yc < top)
                        or (ya > bottom and yb > bottom and yc > bottom)
                    then
                        continue
                    end
                    local xa, xb, xc = screenX[a], screenX[b], screenX[c]
                    if (xc - xa) * (yb - ya) - (yc - ya) * (xb - xa) <= 1e-9 then
                        continue
                    end
                    if (xa < 0 and xb < 0 and xc < 0) or (xa > W and xb > W and xc > W) then
                        continue
                    end
                    if skip2 > 0 and (skipV[a] or skipV[b] or skipV[c]) then
                        continue
                    end
                    local mat = fixedMat or lut[((mats :: { number })[(t + 2) // 3] or 1) + 1]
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
                elseif
                    (ia > 0 or ib > 0 or ic > 0)
                    and not (skip2 > 0 and (skipV[a] or skipV[b] or skipV[c]))
                then
                    local mat = fixedMat or lut[((mats :: { number })[(t + 2) // 3] or 1) + 1]
                    clipTri(verts, light, a, b, c, mat, id)
                end
            end
        end
        target.triangles += drawn
    end

    for _, key in view.chunks do
        local mesh = meshes[key]
        if mesh and mesh.vertCount > 0 then
            local br = mesh.boundRadius
            if
                not br
                or not culled(
                    mesh.centerX :: number,
                    mesh.centerY :: number,
                    mesh.centerZ :: number,
                    br + 1,
                    1
                )
            then
                drawIndexed(mesh, PlanetDraw.ID_TERRAIN)
            end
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
