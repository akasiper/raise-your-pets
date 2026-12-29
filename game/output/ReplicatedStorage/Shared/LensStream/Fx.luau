-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Fx.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--!native
--!optimize 2
--# selene: allow(incorrect_standard_library_use) -- buffer.readbits is newer than selene's Roblox std
-- Decoders for Lumina's prop and particle messages, wire version 2 (Lumina docs/wire-v2.md):
-- 0x60 PARTICLES, 0x62 MESH_DEF, 0x63 PROP_POSES, 0x64 PROP_LIGHT, 0x65 PROP_DEFS,
-- 0x66 PARTICLE_DEFS. Wire format to Lens Renderer tables only; every message is read in place
-- at byte offset `o` of the frame it came in.

local Sim = require(script.Parent.Sim)
local Wire = require(script.Parent.Wire)

local readu8, readu16, readu32 = buffer.readu8, buffer.readu16, buffer.readu32
local readf32, readbits = buffer.readf32, buffer.readbits

local Fx = {}

local function v3(b: buffer, o: number): Vector3
    return Vector3.new(readf32(b, o), readf32(b, o + 4), readf32(b, o + 8))
end

local function rgb(b: buffer, o: number): number
    -- Comic.pack layout: r + g * 256 + b * 65536
    return readu8(b, o) + readu8(b, o + 1) * 256 + readu8(b, o + 2) * 65536
end

export type MeshDef = {
    id: number,
    version: number,
    positions: { Vector3 },
    normals: { Vector3 },
    tris: { number }, -- 1-based
    parts: { number }?,
    emissive: { boolean }?,
    albedos: { number }?,
    semiPerScale: Vector3,
    boundRadius: number,
}

function Fx.meshDef(b: buffer, o: number): MeshDef
    local id, version, flags = readu16(b, o + 2), readu16(b, o + 4), readu8(b, o + 6)
    local nv, nt = readu16(b, o + 7), readu16(b, o + 9)
    local semi, bound = v3(b, o + 11), readf32(b, o + 23)
    local na = readu8(b, o + 27)
    o += 28
    local albedos: { number }? = nil
    if na > 0 then
        local list = table.create(na)
        for i = 1, na do
            list[i] = rgb(b, o)
            o += 3
        end
        albedos = list
    end
    local pb, k = readu8(b, o), readu8(b, o + 1)
    local min, ext = v3(b, o + 2), v3(b, o + 14)
    local p = (o + 26) * 8
    local top = 2 ^ pb - 1
    local positions, normals = table.create(nv), table.create(nv)
    for i = 1, nv do
        positions[i] = min
            + ext
                * Vector3.new(
                    readbits(b, p, pb) / top,
                    readbits(b, p + pb, pb) / top,
                    readbits(b, p + pb * 2, pb) / top
                )
        p += pb * 3
    end
    for i = 1, nv do
        normals[i] = Vector3.new(Wire.oct(readbits(b, p, 8), readbits(b, p + 8, 8), 255))
        p += 16
    end
    local tris
    tris, p = Fx.indices(b, p, nt * 3, k)
    local parts: { number }? = nil
    if bit32.btest(flags, 64) then
        local list = table.create(nt)
        for i = 1, nt do
            list[i] = readbits(b, p, 3)
            p += 3
        end
        parts = list
    end
    local emissive: { boolean }? = nil
    if bit32.btest(flags, 128) then
        local list = table.create(nv)
        for i = 1, nv do
            list[i] = readbits(b, p, 1) == 1
            p += 1
        end
        emissive = list
    end
    return {
        id = id,
        version = version,
        positions = positions,
        normals = normals,
        tris = tris,
        parts = parts,
        emissive = emissive,
        albedos = albedos,
        semiPerScale = semi,
        boundRadius = bound,
    }
end

-- Triangle indices (1-based) coded as the step back from the next unused vertex.
function Fx.indices(b: buffer, p: number, count: number, k: number): ({ number }, number)
    local out = table.create(count)
    local eg = Wire.eg
    local top = 0
    for i = 1, count do
        local v
        v, p = eg(b, p, k)
        local index = top - (if v % 2 == 0 then v // 2 else -(v + 1) // 2) + 1
        if index > top then
            top = index
        end
        out[i] = index
    end
    return out, p
end

-- How each world prop looks: 0x65 -> { [propId] = { mesh, flags, scale, albedo } }.
export type PropDef = { mesh: number, box: boolean, scale: Vector3, albedo: number }

function Fx.propDefs(b: buffer, o: number): { [number]: PropDef }
    local out = {}
    local n = readu8(b, o + 2)
    o += 3
    for _ = 1, n do
        out[readu8(b, o)] = {
            mesh = readu8(b, o + 1),
            box = bit32.btest(readu8(b, o + 2), 64),
            scale = Vector3.new(readu16(b, o + 3), readu16(b, o + 5), readu16(b, o + 7)) / 1024,
            albedo = rgb(b, o + 9),
        }
        o += 12
    end
    return out
end

export type Poses = {
    tick: number,
    poses: { [number]: { pos: Vector3, rot: CFrame, x: number, y: number, z: number } },
}

local POSE_POS = { 1, 3, 6, 12, 32 }
local POSE_ROT = { 3, 4, 4, 7, 10 }
local now, before, base = table.create(7, 0), table.create(7, 0), table.create(7, 0)

-- 0x63 -> every tick it carries, oldest first, handed to `visit(tick, propId, x, y, z, rot)`.
-- Differences are taken from the pose the prop would have if it kept moving as it did.
function Fx.poses(
    b: buffer,
    o: number,
    visit: (number, number, number, number, number, CFrame) -> ()
)
    local newest, ticks, props = readu32(b, o + 2), readu8(b, o + 6), readu8(b, o + 7)
    local p = (o + 8 + props) * 8
    local cur, prev = {}, {}
    for i = 1, props do
        cur[i], prev[i] = table.create(7, 0), table.create(7, 0)
    end
    for t = 1, ticks do
        for i = 1, props do
            local last, older = cur[i], prev[i]
            for k = 1, 7 do
                now[k], base[k] = last[k], last[k]
            end
            local changed = readbits(b, p, 1) == 1
            p += 1
            if changed then
                if t > 2 then
                    for k = 1, if last[4] == older[4] then 7 else 3 do
                        if k ~= 4 then
                            base[k] = last[k] * 2 - older[k]
                        end
                    end
                end
                for k = 1, 7 do
                    now[k] = base[k]
                end
                p = Sim.readField(b, p, POSE_POS, now, 1)
                p = Sim.readField(b, p, POSE_ROT, now, 4)
            end
            for k = 1, 7 do
                older[k] = now[k]
            end
            cur[i], prev[i] = older, last
            visit(
                newest - ticks + t,
                readu8(b, o + 7 + i),
                now[1] / 1024,
                now[2] / 1024,
                now[3] / 1024,
                Sim.rotation(now, 4, 10)
            )
        end
    end
end

-- 0x64: `visit(propId, version, light)` per prop, light 0..255 per vertex.
function Fx.light(b: buffer, o: number, visit: (number, number, { number }) -> ()): number
    local tick, count = readu32(b, o + 2), readu8(b, o + 6)
    o += 7
    for _ = 1, count do
        local id, version, n = readu8(b, o), readu8(b, o + 1), readu16(b, o + 2)
        local p = (o + 4) * 8
        local light = table.create(n)
        for i = 1, n do
            light[i] = readbits(b, p, 5) * 255 / 31
            p += 5
        end
        visit(id, version, light)
        o += 4 + (n * 5 + 7) // 8
    end
    return tick
end

-- 0x66: how each particle kind looks at the 32 steps of its life.
export type ParticleDef = {
    level: number,
    attached: boolean,
    radius: { number },
    colour: { number },
    alpha: { number },
}

function Fx.particleDefs(b: buffer, o: number): { [number]: ParticleDef }
    local out = {}
    local n = readu8(b, o + 2)
    o += 3
    for id = 0, n - 1 do
        local flags, size = readu8(b, o), readf32(b, o + 1)
        o += 5
        local radius, colour, alpha = table.create(32), table.create(32), table.create(32)
        for i = 1, 32 do
            colour[i] = rgb(b, o)
            radius[i] = readu8(b, o + 3) / 255 * size
            alpha[i] = readu8(b, o + 4) / 255
            o += 5
        end
        out[id] = {
            level = flags % 32,
            attached = bit32.btest(flags, 32),
            radius = radius,
            colour = colour,
            alpha = alpha,
        }
    end
    return out
end

-- Particles in ComicFx.projectParticles' keyed layout (stride 8): x, y, z, radius, colour,
-- coverage, krackle level (0..16), krackle key.
Fx.STRIDE = 8

-- `attached`: list offsets (k, stride 8) of particles in the ship's frame.
export type Particles = {
    tick: number,
    count: number,
    list: { number },
    attached: { number },
}

-- 0x60 into `out` (reused; a new one when nil).
function Fx.particles(
    b: buffer,
    o: number,
    defs: { [number]: ParticleDef },
    into: Particles?
): Particles
    local out: Particles = into or { tick = 0, count = 0, list = {}, attached = {} }
    local list, attached = out.list, out.attached
    table.clear(list)
    table.clear(attached)
    out.tick, out.count = readu32(b, o + 2), 0
    local count, krackle = readu8(b, o + 6), readu8(b, o + 7) >= 128
    if count == 0 then
        return out
    end
    local ax, ay, az, step =
        readf32(b, o + 8), readf32(b, o + 12), readf32(b, o + 16), readf32(b, o + 20)
    local pb = readu8(b, o + 24)
    local p = (o + 25) * 8
    local k = 0
    for _ = 1, count do
        local x, y, z = readbits(b, p, pb), readbits(b, p + pb, pb), readbits(b, p + pb * 2, pb)
        local look = readbits(b, p + pb * 3, 17)
        p += pb * 3 + 17
        local def = defs[look % 8]
        if def then
            local age = bit32.extract(look, 3, 5) + 1
            if def.attached then
                table.insert(attached, k)
            end
            list[k + 1] = ax + x * step
            list[k + 2] = ay + y * step
            list[k + 3] = az + z * step
            list[k + 4] = def.radius[age]
            list[k + 5] = def.colour[age]
            list[k + 6] = def.alpha[age]
            list[k + 7] = if krackle then def.level else 0
            -- pick * 16 + variant + 4 * rot
            list[k + 8] = bit32.extract(look, 8, 4) * 16
                + bit32.extract(look, 14, 2)
                + 4 * bit32.extract(look, 12, 2)
            k += 8
        end
    end
    out.count = k // 8
    return out
end

return Fx
