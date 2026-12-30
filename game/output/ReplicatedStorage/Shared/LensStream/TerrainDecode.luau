-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/TerrainDecode.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!native
--!optimize 2
--# selene: allow(incorrect_standard_library_use) -- buffer.readbits is newer than selene's Roblox std
-- Decoders for Lumina's planet terrain messages (0x40-0x45) and encoders for the terrain
-- requests (0x46, 0x47), wire version 2 (Lumina docs/wire-v2.md). A 0x40 batch becomes the mesh
-- tables the Lens renderer draws: flat verts / normals, 1-based tris, per-triangle mats,
-- per-vertex light 0..255. Everything is read in place at byte offset `o`.

local Fx = require(script.Parent.Fx)
local Wire = require(script.Parent.Wire)

local readu8, readu16, readi32 = buffer.readu8, buffer.readu16, buffer.readi32
local readu32, readf32, readbits = buffer.readu32, buffer.readf32, buffer.readbits
local eg, unzigzag, oct = Wire.eg, Wire.unzigzag, Wire.oct

local TerrainDecode = {}

local CHUNK = 8

local function bounds(mesh)
    local v = mesh.verts
    local minX, minY, minZ = math.huge, math.huge, math.huge
    local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
    for i = 0, mesh.vertCount - 1 do
        local x, y, z = v[i * 3 + 1], v[i * 3 + 2], v[i * 3 + 3]
        minX, minY, minZ = math.min(minX, x), math.min(minY, y), math.min(minZ, z)
        maxX, maxY, maxZ = math.max(maxX, x), math.max(maxY, y), math.max(maxZ, z)
    end
    local ex, ey, ez = (maxX - minX) * 0.5, (maxY - minY) * 0.5, (maxZ - minZ) * 0.5
    mesh.centerX, mesh.centerY, mesh.centerZ = minX + ex, minY + ey, minZ + ez
    mesh.boundRadius = math.sqrt(ex * ex + ey * ey + ez * ez)
end

-- The chunk a 0x41 record is for, without its mesh: cx, cy, cz, lod.
function TerrainDecode.chunkId(b: buffer, o: number): (number, number, number, number)
    return readi32(b, o + 3), readi32(b, o + 7), readi32(b, o + 11), buffer.readi8(b, o + 15)
end

-- 0x41 CHUNK_MESH.
function TerrainDecode.chunk(b: buffer, o: number, blockSize: number)
    local flags = readu8(b, o + 2)
    local cx, cy, cz, lod = TerrainDecode.chunkId(b, o)
    local mesh: any = { key = `{cx}_{cy}_{cz}`, cx = cx, cy = cy, cz = cz, lod = lod }
    if bit32.btest(flags, 1) then
        mesh.empty = true
        mesh.vertCount, mesh.triCount = 0, 0
        return mesh
    end
    local packed = readu8(b, o + 16)
    local pb, nb = packed % 16 + 1, packed // 16 + 1
    local nv, nt = readu16(b, o + 17), readu16(b, o + 19)
    local k = readu8(b, o + 21)
    local step = if lod < 0 then 0.5 else 2 ^ lod
    local cell = blockSize * step
    local pad = if lod == 0 then 0 else 1
    local ext = (CHUNK // step + pad * 2) * cell
    local ox, oy, oz =
        cx * CHUNK * blockSize - pad * cell,
        cy * CHUNK * blockSize - pad * cell,
        cz * CHUNK * blockSize - pad * cell
    local p = (o + 22) * 8
    local pmax, nmax = 2 ^ pb - 1, 2 ^ nb - 1
    local verts, normals = table.create(nv * 3), table.create(nv * 3)
    for i = 0, nv - 1 do
        verts[i * 3 + 1] = ox + readbits(b, p, pb) / pmax * ext
        verts[i * 3 + 2] = oy + readbits(b, p + pb, pb) / pmax * ext
        verts[i * 3 + 3] = oz + readbits(b, p + pb * 2, pb) / pmax * ext
        p += pb * 3
    end
    for i = 0, nv - 1 do
        normals[i * 3 + 1], normals[i * 3 + 2], normals[i * 3 + 3] =
            oct(readbits(b, p, nb), readbits(b, p + nb, nb), nmax)
        p += nb * 2
    end
    if bit32.btest(flags, 128) then
        local light = table.create(nv)
        for i = 1, nv do
            light[i] = readbits(b, p, 8)
            p += 8
        end
        mesh.light = light
    end
    mesh.tris, p = Fx.indices(b, p, nt * 3, k)
    local mats = table.create(nt)
    for i = 1, nt do
        mats[i] = readbits(b, p, 3)
        p += 3
    end
    mesh.verts, mesh.normals, mesh.mats = verts, normals, mats
    mesh.vertCount, mesh.triCount = nv, nt
    bounds(mesh)
    return mesh
end

-- 0x42 FAR_PROXY.
function TerrainDecode.far(b: buffer, o: number)
    local flags, pb, k = readu8(b, o + 2), readu8(b, o + 3), readu8(b, o + 4)
    local nv, nt = readu32(b, o + 5), readu32(b, o + 9)
    local p = (o + 37) * 8
    local pmax = 2 ^ pb - 1
    local verts = table.create(nv * 3)
    for i = 0, nv - 1 do
        for a = 0, 2 do
            verts[i * 3 + a + 1] = readf32(b, o + 13 + a * 4)
                + readbits(b, p, pb) / pmax * readf32(b, o + 25 + a * 4)
            p += pb
        end
    end
    local light = table.create(nv)
    for i = 1, nv do
        light[i] = readbits(b, p, 8)
        p += 8
    end
    local tris
    tris, p = Fx.indices(b, p, nt * 3, k)
    local mats = table.create(nt)
    for i = 1, nt do
        mats[i] = readbits(b, p, 3)
        p += 3
    end
    return {
        verts = verts,
        light = light,
        tris = tris,
        mats = mats,
        count = nv,
        vertCount = nv,
        cap = bit32.btest(flags, 64),
    }
end

-- 0x43 WANTED_SET: list of { cx, cy, cz, lod, priority, ring, dist }.
function TerrainDecode.wanted(b: buffer, o: number)
    local count = readu16(b, o + 5)
    local ccx, ccy, ccz = readi32(b, o + 7), readi32(b, o + 11), readi32(b, o + 15)
    local p = (o + 19) * 8
    local coords = table.create(count)
    for i = 1, count do
        local x, y, z, d
        x, p = eg(b, p, 1)
        y, p = eg(b, p, 1)
        z, p = eg(b, p, 1)
        local bits = readbits(b, p, 5)
        d, p = eg(b, p + 5, 3)
        coords[i] = {
            cx = ccx + unzigzag(x),
            cy = ccy + unzigzag(y),
            cz = ccz + unzigzag(z),
            lod = bits % 8 - 1,
            priority = bit32.btest(bits, 8),
            ring = bit32.btest(bits, 16),
            dist = d / 2,
        }
    end
    return {
        coords = coords,
        far = bit32.btest(readu8(b, o + 2), 1),
        complete = buffer.readi16(b, o + 3),
    }
end

-- 0x44 TERRAFORM_ACK: rev and touched chunk list.
function TerrainDecode.terraform(b: buffer, o: number)
    local count = readu16(b, o + 7)
    local touched = table.create(count)
    for i = 1, count do
        local at = o + 9 + (i - 1) * 12
        touched[i] = { readi32(b, at), readi32(b, at + 4), readi32(b, at + 8) }
    end
    return { rev = readu32(b, o + 3), touched = touched }
end

local function varint(b: buffer, o: number): (number, number)
    local v, scale = 0, 1
    while true do
        local c = readu8(b, o)
        o += 1
        v += c % 128 * scale
        if c < 128 then
            return v, o
        end
        scale *= 128
    end
end

-- 0x45 EDITS: every edited terrain cell, as a flat x, y, z, value (1 solid, -1 dug) list.
function TerrainDecode.edits(b: buffer, o: number)
    local rev, count = readu32(b, o + 3), readu32(b, o + 7)
    o += 11
    local cells = table.create(count * 4)
    local x, y, z = 0, 0, 0
    for i = 0, count - 1 do
        local dx, dy, dz
        dx, o = varint(b, o)
        dy, o = varint(b, o)
        dz, o = varint(b, o)
        x += unzigzag(dx)
        y += unzigzag(dy)
        z += unzigzag(dz // 2)
        cells[i * 4 + 1], cells[i * 4 + 2], cells[i * 4 + 3] = x, y, z
        cells[i * 4 + 4] = if dz % 2 == 1 then 1 else -1
    end
    return { rev = rev, cells = cells }
end

local function putVarint(b: buffer, o: number, v: number): number
    while v >= 128 do
        buffer.writeu8(b, o, v % 128 + 128)
        v //= 128
        o += 1
    end
    buffer.writeu8(b, o, v)
    return o + 1
end

-- An EDITS record of `cells` (the flat list `edits` returns), for the relay to pass changes on.
function TerrainDecode.putEdits(rev: number, cells: { number }): buffer
    local count = #cells // 4
    local b = buffer.create(11 + count * 16)
    buffer.writeu8(b, 0, 0x45)
    buffer.writeu8(b, 1, Wire.VERSION)
    buffer.writeu32(b, 3, rev)
    buffer.writeu32(b, 7, count)
    local o, x, y, z = 11, 0, 0, 0
    for i = 1, #cells, 4 do
        local cx, cy, cz = cells[i], cells[i + 1], cells[i + 2]
        o = putVarint(b, o, Wire.zigzag(cx - x))
        o = putVarint(b, o, Wire.zigzag(cy - y))
        o = putVarint(b, o, Wire.zigzag(cz - z) * 2 + (if cells[i + 3] > 0 then 1 else 0))
        x, y, z = cx, cy, cz
    end
    return Wire.slice(b, 0, o)
end

-- 0x40 batch: calls `visit(kind, offset, blockSize)` per record and returns its header.
function TerrainDecode.records(b: buffer, o: number, visit: (number, number, number) -> ())
    assert(readu8(b, o) == 0x40, "not a terrain batch")
    local count, blockSize = readu16(b, o + 3), readf32(b, o + 9)
    local at = o + 17
    for _ = 1, count do
        local n, from = Wire.len(b, at)
        visit(readu8(b, from), from, blockSize)
        at = from + n
    end
    return {
        more = bit32.btest(readu8(b, o + 2), 1),
        rev = readu32(b, o + 5),
        blockSize = blockSize,
        radius = readf32(b, o + 13),
    }
end

TerrainDecode.ALL_MESHES = 255
TerrainDecode.BYTES_UNIT = 4

-- Most bytes `putStream` writes for `have` held chunks.
function TerrainDecode.streamSize(have: number): number
    return 40 + have * 14
end

-- 0x46 PLANET_STREAM: the chunks around `pos` the player does not hold yet. `have` maps any key
-- to { cx, cy, cz, lod }. `maxMeshes` ALL_MESHES: as many as fit, and `maxBytes` counts BYTES_UNIT.
function TerrainDecode.putStream(
    b: buffer,
    o: number,
    world: number,
    pos: Vector3,
    look: Vector3?,
    maxBytes: number,
    have: { [any]: { number } },
    maxMeshes: number?
): number
    buffer.writeu8(b, o, 0x46)
    buffer.writeu8(b, o + 1, Wire.VERSION)
    buffer.writeu32(b, o + 2, world)
    buffer.writeu8(b, o + 6, (if look then 1 else 0) + 2)
    -- 12-bit positions, 8-bit normals: Lumina's defaults.
    buffer.writeu8(b, o + 7, 11 + 7 * 16)
    buffer.writeu8(b, o + 8, maxMeshes or 48)
    buffer.writeu16(b, o + 9, maxBytes)
    buffer.writef32(b, o + 11, pos.X)
    buffer.writef32(b, o + 15, pos.Y)
    buffer.writef32(b, o + 19, pos.Z)
    o += 23
    if look then
        local u, v = Wire.toOct(look.X, look.Y, look.Z)
        buffer.writeu8(b, o, u)
        buffer.writeu8(b, o + 1, v)
        o += 2
    end
    local at, n = o, 0
    o += 2
    local p, cx, cy, cz = 0, 0, 0, 0
    for _, c in have do
        if n == 0 then
            cx, cy, cz = c[1], c[2], c[3]
            buffer.writei32(b, o, cx)
            buffer.writei32(b, o + 4, cy)
            buffer.writei32(b, o + 8, cz)
            o += 12
            p = o * 8
        end
        n += 1
        p = Wire.putEg(b, p, Wire.zigzag(c[1] - cx), 1)
        p = Wire.putEg(b, p, Wire.zigzag(c[2] - cy), 1)
        p = Wire.putEg(b, p, Wire.zigzag(c[3] - cz), 1)
        buffer.writebits(b, p, 3, c[4] + 1)
        p += 3
    end
    buffer.writeu16(b, at, n)
    if n == 0 then
        return o
    end
    local stop = (p + 7) // 8
    if p % 8 > 0 then
        buffer.writebits(b, p, 8 - p % 8, 0)
    end
    return stop
end

-- 0x47 PLANET_FAR: the far planet seen from `pos`.
function TerrainDecode.putFar(
    b: buffer,
    o: number,
    world: number,
    pos: Vector3,
    reach: number
): number
    buffer.writeu8(b, o, 0x47)
    buffer.writeu8(b, o + 1, Wire.VERSION)
    buffer.writeu32(b, o + 2, world)
    buffer.writeu8(b, o + 6, 16)
    buffer.writef32(b, o + 7, pos.X)
    buffer.writef32(b, o + 11, pos.Y)
    buffer.writef32(b, o + 15, pos.Z)
    buffer.writef32(b, o + 19, reach)
    return o + 23
end

return TerrainDecode
