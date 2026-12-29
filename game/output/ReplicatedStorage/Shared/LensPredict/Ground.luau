-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Ground.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Ground: Lumina's terrain queries (Rust src/sim/terrain.rs) on a Field, in the same
-- operation order. Positions are x, y, z numbers; radii come back as numbers or nil.

local Field = require(script.Parent.Field)

local max, min, sqrt = math.max, math.min, math.sqrt
local SURFACE = Field.SURFACE

type Terrain = Field.Terrain

local Ground = {}

local function unit(x: number, y: number, z: number): (number, number, number)
    local m = sqrt(x * x + y * y + z * z)
    return x / m, y / m, z / m
end

local function safeDir(x: number, y: number, z: number): (number, number, number)
    if sqrt(x * x + y * y + z * z) < 1e-4 then
        return 0, 1, 0
    end
    return unit(x, y, z)
end

local function crustRadius(t: Terrain, dx: number, dy: number, dz: number): number
    dx, dy, dz = safeDir(dx, dy, dz)
    local lo, hi = t.radius * 0.2, t.radius * 2
    local crust = t.crustDensity
    for _ = 1, 16 do
        local mid = (lo + hi) * 0.5
        if crust(dx * mid, dy * mid, dz * mid) >= SURFACE then
            lo = mid
        else
            hi = mid
        end
    end
    return hi
end

-- Density gradient (points into rock).
local function normal(t: Terrain, x: number, y: number, z: number): (number, number, number)
    local d = t.density
    local e = 0.55
    local gx = d(x + e, y, z) - d(x - e, y, z)
    local gy = d(x, y + e, z) - d(x, y - e, z)
    local gz = d(x, y, z + e) - d(x, y, z - e)
    if sqrt(gx * gx + gy * gy + gz * gz) < 1e-5 then
        if sqrt(x * x + y * y + z * z) > 1e-4 then
            return unit(x, y, z)
        end
        return 0, 1, 0
    end
    return unit(gx, gy, gz)
end
Ground.normal = normal

function Ground.pushOut(
    t: Terrain,
    x: number,
    y: number,
    z: number,
    steps: number
): (number, number, number)
    local d = t.density
    for _ = 1, steps do
        if d(x, y, z) < SURFACE then
            return x, y, z
        end
        local nx, ny, nz = normal(t, x, y, z)
        x -= nx * 0.45
        y -= ny * 0.45
        z -= nz * 0.45
    end
    return x, y, z
end

local function supportBelow(t: Terrain, x: number, y: number, z: number, hover: number): number?
    local startR = sqrt(x * x + y * y + z * z)
    if startR < 1e-4 then
        return nil
    end
    local ux, uy, uz = x / startR, y / startR, z / startR
    local d = t.density
    local limit = t.radius * 0.15
    local rr = startR
    while d(ux * rr, uy * rr, uz * rr) < SURFACE do
        rr += -0.2
        if rr < limit then
            return nil
        end
    end
    local lo, hi = rr, min(rr + 2, startR + 0.5)
    for _ = 1, 12 do
        local mid = (lo + hi) * 0.5
        if d(ux * mid, uy * mid, uz * mid) >= SURFACE then
            lo = mid
        else
            hi = mid
        end
    end
    return hi + hover
end

-- Highest walkable deck (solid with air just outward) within `maxDrop` under the feet.
function Ground.deckSupport(
    t: Terrain,
    x: number,
    y: number,
    z: number,
    hover: number,
    maxDrop: number
): number?
    local footR = sqrt(x * x + y * y + z * z)
    if footR < 1e-4 then
        return nil
    end
    local ux, uy, uz = x / footR, y / footR, z / footR
    local d = t.density
    local limit = footR - min(maxDrop, 3.2)
    local rr = footR
    while rr >= limit do
        local out = rr + 0.22
        if
            d(ux * rr, uy * rr, uz * rr) >= SURFACE
            and d(ux * out, uy * out, uz * out) < SURFACE
        then
            return rr + hover
        end
        rr += -0.18
    end
    return nil
end

-- Underside of rock above the body (heads cannot punch through crust).
function Ground.deckCeiling(
    t: Terrain,
    x: number,
    y: number,
    z: number,
    halfHeight: number,
    maxUp: number
): number?
    local r = sqrt(x * x + y * y + z * z)
    if r < 1e-4 then
        return nil
    end
    local ux, uy, uz = x / r, y / r, z / r
    local d = t.density
    local rr = r + halfHeight
    local limit = rr + maxUp
    -- Each sample is the next step's "air" sample, so the field is read once per step.
    local below = d(ux * rr, uy * rr, uz * rr)
    while rr <= limit do
        local out = rr + 0.14
        local above = d(ux * out, uy * out, uz * out)
        if below < SURFACE and above >= SURFACE then
            return rr - halfHeight - 0.1
        end
        rr = out
        below = above
    end
    return nil
end

function Ground.radius(t: Terrain, dx: number, dy: number, dz: number, hover: number): number
    dx, dy, dz = safeDir(dx, dy, dz)
    local approx = crustRadius(t, dx, dy, dz)
    local from = approx + 2
    return supportBelow(t, dx * from, dy * from, dz * from, hover) or (approx + hover)
end

-- Density ray-march (Lumina `raycast`): first solid hit of a terraform pick ray, or nil.
function Ground.raycast(
    t: Terrain,
    ox: number,
    oy: number,
    oz: number,
    dx: number,
    dy: number,
    dz: number,
    maxDist: number?
): (number?, number?, number?)
    dx, dy, dz = unit(dx, dy, dz)
    local d = t.density
    local at, step, limit = 0.5, 0.6, maxDist or 260
    while at < limit do
        if d(ox + dx * at, oy + dy * at, oz + dz * at) >= SURFACE then
            local lo, hi = at - step, at
            for _ = 1, 10 do
                local mid = (lo + hi) * 0.5
                if d(ox + dx * mid, oy + dy * mid, oz + dz * mid) >= SURFACE then
                    hi = mid
                else
                    lo = mid
                end
            end
            return ox + dx * hi, oy + dy * hi, oz + dz * hi
        end
        at += step
        if at > 60 then
            step = 1.2
        end
    end
    return nil, nil, nil
end

-- Orbit camera distance after terrain pull-in (Lumina `camera_pose`): the camera sits `dist`
-- from (x, y, z) along the unit direction (dx, dy, dz) unless rock is in the way.
function Ground.cameraReach(
    t: Terrain,
    x: number,
    y: number,
    z: number,
    dx: number,
    dy: number,
    dz: number,
    dist: number
): number
    local d = t.density
    local at = 0.8
    while at < dist do
        if d(x + dx * at, y + dy * at, z + dz * at) >= SURFACE then
            return max(at - 0.6, 1.2)
        end
        at += 0.7
    end
    return dist
end

return Ground
