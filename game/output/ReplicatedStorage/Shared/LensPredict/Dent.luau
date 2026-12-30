-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Dent.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Dent: a first guess of what a terraform does to the meshes Lumina sent, shown while
-- its answer travels. The vertices inside the brush's ball move to the ball's far side (dug) or
-- near side (added); no triangle is made or removed. Lumina's meshes always replace the result.

local sqrt, floor, max = math.sqrt, math.floor, math.max

local Dent = {}

export type Stroke = {
    x: number,
    y: number,
    z: number,
    -- Out of the ground, where the brush hit it.
    nx: number,
    ny: number,
    nz: number,
    reach: number,
    add: boolean,
}

-- A stroke at x, y, z of `field` (LensPredict.Field), before the field knows it. The brush is a ball
-- of whole cells around the rounded point (Lumina `Edits::terraform`).
function Dent.stroke(
    field: any,
    x: number,
    y: number,
    z: number,
    add: boolean,
    brush: number
): Stroke
    local density = field.density
    local nx = density(x - 1, y, z) - density(x + 1, y, z)
    local ny = density(x, y - 1, z) - density(x, y + 1, z)
    local nz = density(x, y, z - 1) - density(x, y, z + 1)
    local len = sqrt(nx * nx + ny * ny + nz * nz)
    if len < 1e-6 then
        nx, ny, nz = x, y, z
        len = max(sqrt(x * x + y * y + z * z), 1e-6)
    end
    return {
        x = floor(x + 0.5),
        y = floor(y + 0.5),
        z = floor(z + 0.5),
        nx = nx / len,
        ny = ny / len,
        nz = nz / len,
        -- Whole cells make a ball a little wider than its radius.
        reach = max(floor(brush + 0.5), 1) + 0.1,
        add = add,
    }
end

-- `mesh` (a LensStream chunk) with the stroke applied, as a new table that shares what did not
-- change; `mesh` itself when the stroke does not reach it.
function Dent.apply(mesh: any, s: Stroke): any
    if mesh.triCount == 0 then
        return mesh
    end
    local reach = s.reach
    local dx, dy, dz = mesh.centerX - s.x, mesh.centerY - s.y, mesh.centerZ - s.z
    local far = mesh.boundRadius + reach
    if dx * dx + dy * dy + dz * dz >= far * far then
        return mesh
    end
    local from: { number } = mesh.verts
    local verts: { number }? = nil
    local nx, ny, nz, square = s.nx, s.ny, s.nz, reach * reach
    for i = 1, #from, 3 do
        local vx, vy, vz = from[i] - s.x, from[i + 1] - s.y, from[i + 2] - s.z
        local d = vx * vx + vy * vy + vz * vz
        if d < square then
            local h = vx * nx + vy * ny + vz * nz
            local side = sqrt(max(square - (d - h * h), 0))
            local move = (if s.add then side else -side) - h
            local out = verts or table.clone(from)
            verts = out
            out[i], out[i + 1], out[i + 2] =
                from[i] + nx * move, from[i + 1] + ny * move, from[i + 2] + nz * move
        end
    end
    if not verts then
        return mesh
    end
    local out = table.clone(mesh)
    out.verts = verts
    out.boundRadius = mesh.boundRadius + reach * 2
    -- The renderer's culling spheres (PlanetDraw) belong to the old vertices.
    out.clusters = nil
    out.guess = true
    return out
end

return Dent
