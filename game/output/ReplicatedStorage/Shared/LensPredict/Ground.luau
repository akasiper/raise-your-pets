-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Ground.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Ground: Lumina's terrain queries (Rust src/sim/terrain.rs) on a Field, in the same
-- operation order. Positions are x, y, z numbers; radii come back as numbers or nil.

local Field = require(script.Parent.Field)

local ceil, clamp, max, min, sqrt = math.ceil, math.clamp, math.max, math.min, math.sqrt
local SURFACE = Field.SURFACE
-- A move looks for rock this often. The thinnest rock is one terraformed cell, 1 m.
local SWEEP, SWEEP_MOST = 0.25, 4096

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

-- Density gradient (points into rock). Down where the field is even: inside rock that is the way
-- further in.
local function normal(t: Terrain, x: number, y: number, z: number): (number, number, number)
    local d = t.density
    local e = 0.55
    local gx = d(x + e, y, z) - d(x - e, y, z)
    local gy = d(x, y + e, z) - d(x, y - e, z)
    local gz = d(x, y, z + e) - d(x, y, z - e)
    if sqrt(gx * gx + gy * gy + gz * gz) < 1e-5 then
        if sqrt(x * x + y * y + z * z) > 1e-4 then
            local ux, uy, uz = unit(x, y, z)
            return -ux, -uy, -uz
        end
        return 0, -1, 0
    end
    return unit(gx, gy, gz)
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

function Ground.radius(t: Terrain, dx: number, dy: number, dz: number, hover: number): number
    dx, dy, dz = safeDir(dx, dy, dz)
    local approx = crustRadius(t, dx, dy, dz)
    local from = approx + 2
    return supportBelow(t, dx * from, dy * from, dz * from, hover) or (approx + hover)
end

-- The body functions (Rust `Body`): rock stops an upright body at the heights `low`, 0 and, when
-- there is one, `top` over its centre.

-- Height of the first point that is in rock with the body at (x, y, z), or nil.
local function blocked(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number
): number?
    local d = t.density
    local ux, uy, uz = unit(x, y, z)
    if d(x + ux * low, y + uy * low, z + uz * low) >= SURFACE then
        return low
    elseif d(x, y, z) >= SURFACE then
        return 0
    elseif top and d(x + ux * top, y + uy * top, z + uz * top) >= SURFACE then
        return top
    end
    return nil
end
Ground.blocked = blocked

-- Shares (free, in rock) of the straight way (wx, wy, wz) from an open place around the first rock
-- on it, and the height of the point that meets it; nil when the way is free.
local function sweep(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number,
    wx: number,
    wy: number,
    wz: number
): (number?, number, number)
    local len2 = wx * wx + wy * wy + wz * wz
    if t.top then
        local near = if len2 > 0 then clamp(-(x * wx + y * wy + z * wz) / len2, 0, 1) else 0
        local nx, ny, nz = x + wx * near, y + wy * near, z + wz * near
        if sqrt(nx * nx + ny * ny + nz * nz) > t.top - low then
            return nil, 0, 0
        end
    end
    local n = clamp(ceil(sqrt(len2) / SWEEP), 1, SWEEP_MOST)
    for k = 1, n do
        local hi = k / n
        local hit = blocked(t, low, top, x + wx * hi, y + wy * hi, z + wz * hi)
        if hit then
            local lo = (k - 1) / n
            for _ = 1, 12 do
                local mid = (lo + hi) * 0.5
                local at = blocked(t, low, top, x + wx * mid, y + wy * mid, z + wz * mid)
                if at then
                    hi, hit = mid, at
                else
                    lo = mid
                end
            end
            return lo, hi, hit :: number
        end
    end
    return nil, 0, 0
end

-- Moves the body by its speed for `h` seconds without ever entering rock: it slides along what it
-- meets. With `hover` it lands on ground it comes down on, `hover` above it. Returns place, speed
-- and the radius to stand at (nil: still in the air).
function Ground.travel(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number,
    vx: number,
    vy: number,
    vz: number,
    h: number,
    hover: number?
): (number, number, number, number, number, number, number?)
    local d = t.density
    local left = h
    for turn = 0, 4 do
        local wx, wy, wz = vx * left, vy * left, vz * left
        local lo, hi, hit = sweep(t, low, top, x, y, z, wx, wy, wz)
        if not lo then
            return x + wx, y + wy, z + wz, vx, vy, vz, nil
        end
        local rx, ry, rz = x + wx * hi, y + wy * hi, z + wz * hi
        local qx, qy, qz = unit(rx, ry, rz)
        rx += qx * hit
        ry += qy * hit
        rz += qz * hit
        x += wx * lo
        y += wy * lo
        z += wz * lo
        left *= 1 - lo
        local ux, uy, uz = unit(x, y, z)
        local sink = vx * ux + vy * uy + vz * uz
        local free, rock = sqrt(x * x + y * y + z * z), sqrt(rx * rx + ry * ry + rz * rz)
        local under = rock - free
        if hover and sink <= 0.05 and under < 0.5 then
            -- On the top of the body rock is no floor. One that catches the middle of the body
            -- needs room for the rest above.
            local stand = rock + hover
            qx, qy, qz = unit(rx, ry, rz)
            if
                d(rx - qx * 0.05, ry - qy * 0.05, rz - qz * 0.05) >= SURFACE
                and (under < -0.5 or not blocked(t, low, top, ux * stand, uy * stand, uz * stand))
            then
                -- Under a very low ceiling there is no room to rise to the full height.
                local room = d(ux * stand, uy * stand, uz * stand) < SURFACE
                return x, y, z, vx, vy, vz, if room then stand else free
            end
        end
        local nx, ny, nz = normal(t, rx, ry, rz)
        local into = vx * nx + vy * ny + vz * nz
        if turn < 2 and into > 0 then
            vx -= nx * into
            vy -= ny * into
            vz -= nz * into
            local ox, oy, oz = x - nx * 0.05, y - ny * 0.05, z - nz * 0.05
            if not blocked(t, low, top, ox, oy, oz) then
                x, y, z = ox, oy, oz
            end
        else
            -- A corner, or rock that does not say where it ends: straight up or down only.
            if turn >= 3 or under >= 0.5 then
                sink = min(sink, 0)
            end
            vx, vy, vz = ux * sink, uy * sink, uz * sink
        end
    end
    return x, y, z, vx, vy, vz, nil
end

-- The lowest free place up to `climb` over (x, y, z), a little higher where there is room so the
-- next step is free again; nil when there is none.
local function climbTo(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number,
    climb: number
): (number?, number, number)
    local ux, uy, uz = unit(x, y, z)
    local rise = 0
    while rise <= climb do
        if not blocked(t, low, top, x + ux * rise, y + uy * rise, z + uz * rise) then
            local lo, hi = max(rise - 0.2, 0), rise
            for _ = 1, 8 do
                local mid = (lo + hi) * 0.5
                if blocked(t, low, top, x + ux * mid, y + uy * mid, z + uz * mid) then
                    lo = mid
                else
                    hi = mid
                end
            end
            local more = hi + 0.1
            if not blocked(t, low, top, x + ux * more, y + uy * more, z + uz * more) then
                hi = more
            end
            return x + ux * hi, y + uy * hi, z + uz * hi
        end
        rise += 0.2
    end
    return nil, 0, 0
end

-- One step on the ground from (x, y, z) to (tx, ty, tz), which is in rock: up a slope or a ledge
-- of at most `climb`, else along the wall, else nowhere.
function Ground.stepUp(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number,
    tx: number,
    ty: number,
    tz: number,
    climb: number
): (number, number, number)
    local ax, ay, az = climbTo(t, low, top, tx, ty, tz, climb)
    if ax then
        return ax, ay, az
    end
    local ux, uy, uz = unit(tx, ty, tz)
    local nx, ny, nz = normal(t, tx + ux * low, ty + uy * low, tz + uz * low)
    local rise = nx * ux + ny * uy + nz * uz
    nx -= ux * rise
    ny -= uy * rise
    nz -= uz * rise
    local n2 = nx * nx + ny * ny + nz * nz
    local wx, wy, wz = 0, 0, 0
    if sqrt(n2) > 1e-4 then
        wx, wy, wz = tx - x, ty - y, tz - z
        local into = max((wx * nx + wy * ny + wz * nz) / n2, 0)
        wx -= nx * into
        wy -= ny * into
        wz -= nz * into
    end
    ax, ay, az = climbTo(t, low, top, x + wx, y + wy, z + wz, climb)
    if ax then
        return ax, ay, az
    end
    return x, y, z
end

-- The nearest place around (x, y, z) (in rock) where the body is free: up, to the sides (the unit
-- direction (sx, sy, sz) is one of them), down, and at last the planet's surface.
function Ground.escape(
    t: Terrain,
    low: number,
    top: number?,
    x: number,
    y: number,
    z: number,
    sx: number,
    sy: number,
    sz: number,
    hover: number
): (number, number, number)
    local ux, uy, uz = unit(x, y, z)
    local ax, ay, az = unit(sy * uz - sz * uy, sz * ux - sx * uz, sx * uy - sy * ux)
    for step = 1, 160 do
        local d = step * 0.25
        for way = 1, if d > 6 then 1 else 6 do
            local dx, dy, dz = ux, uy, uz
            if way == 2 or way == 3 then
                dx, dy, dz = sx, sy, sz
            elseif way == 4 or way == 5 then
                dx, dy, dz = ax, ay, az
            end
            if way == 3 or way >= 5 then
                dx, dy, dz = -dx, -dy, -dz
            end
            if not blocked(t, low, top, x + dx * d, y + dy * d, z + dz * d) then
                local lo, hi = d - 0.25, d
                for _ = 1, 8 do
                    local mid = (lo + hi) * 0.5
                    if blocked(t, low, top, x + dx * mid, y + dy * mid, z + dz * mid) then
                        lo = mid
                    else
                        hi = mid
                    end
                end
                return x + dx * hi, y + dy * hi, z + dz * hi
            end
        end
    end
    local r = Ground.radius(t, ux, uy, uz, hover)
    return ux * r, uy * r, uz * r
end

-- A fall that moves less than this in a tick may be held by rock.
Ground.HELD_STEP = 0.1
-- Ticks of falling looked at ahead, and how far the body may stray in them and still be held.
local HELD_TICKS, HELD_REACH = 10, 0.3
-- Spacing of the samples along the body and along the way off a lip, the steps sideways a held
-- body looks for a way down, the steps down the way has to be open there, and the samples along
-- the body.
local LIP_STEP, LIP_STEPS, LIP_DROPS, LIP_SAMPLES = 0.125, 12, 5, 16

-- Whether rock holds the body at (x, y, z) in the air for good: falling on for several ticks
-- neither lands nor gets anywhere. Needs no memory of earlier ticks.
function Ground.held(
    t: Terrain,
    low: number,
    top: number,
    x: number,
    y: number,
    z: number,
    vx: number,
    vy: number,
    vz: number,
    g: number,
    h: number,
    hover: number
): boolean
    local ux, uy, uz = unit(x, y, z)
    -- In weak gravity every fall starts this slowly.
    if g * h * h * HELD_TICKS * HELD_TICKS * 0.5 < HELD_REACH * 2 then
        return false
    end
    local d = t.density
    local sink = min(vx * ux + vy * uy + vz * uz, 0)
    local px, py, pz = x, y, z
    vx, vy, vz = ux * sink, uy * sink, uz * sink
    local gx, gy, gz = ux * g * h, uy * g * h, uz * g * h
    for _ = 1, HELD_TICKS do
        vx -= gx
        vy -= gy
        vz -= gz
        local qx, qy, qz = unit(px, py, pz)
        -- Without its top under a low ceiling.
        local head: number? = top
        if d(px + qx * top, py + qy * top, pz + qz * top) >= SURFACE then
            head = nil
        end
        local landed
        px, py, pz, vx, vy, vz, landed =
            Ground.travel(t, low, head, px, py, pz, vx, vy, vz, h, hover)
        if landed then
            return false
        end
        local mx, my, mz = px - x, py - y, pz - z
        if sqrt(mx * mx + my * my + mz * mz) > HELD_REACH then
            return false
        end
    end
    return true
end

-- Which samples along the body at (x, y, z) are in rock, one bit each.
local function column(t: Terrain, low: number, top: number, x: number, y: number, z: number): number
    local d = t.density
    local ux, uy, uz = unit(x, y, z)
    local bits = 0
    for k = 0, LIP_SAMPLES do
        local at = low + (top - low) * (k / LIP_SAMPLES)
        if d(x + ux * at, y + uy * at, z + uz * at) >= SURFACE then
            bits = bit32.bor(bits, bit32.lshift(1, k))
        end
    end
    return bits
end

-- Whether the body can fall LIP_DROPS steps from (x, y, z) through open air.
local function openBelow(
    t: Terrain,
    low: number,
    top: number,
    x: number,
    y: number,
    z: number
): boolean
    local ux, uy, uz = unit(x, y, z)
    for k = 1, LIP_DROPS do
        local d = k * LIP_STEP
        if blocked(t, low, top, x - ux * d, y - uy * d, z - uz * d) then
            return false
        end
    end
    return true
end

-- The nearest place beside (x, y, z) from where the body falls on, or nil. The way there runs
-- through open air: the centre crosses no rock, and no rock enters the body that was not in it
-- before.
function Ground.slip(
    t: Terrain,
    low: number,
    top: number,
    x: number,
    y: number,
    z: number,
    sx: number,
    sy: number,
    sz: number
): (number?, number, number)
    local d = t.density
    local ux, uy, uz = unit(x, y, z)
    local ax, ay, az = unit(sy * uz - sz * uy, sz * ux - sx * uz, sx * uy - sy * ux)
    local cx, cy, cz = unit(sx + ax, sy + ay, sz + az)
    local ex, ey, ez = unit(sx - ax, sy - ay, sz - az)
    local wx = { sx, -sx, ax, -ax, cx, -cx, ex, -ex }
    local wy = { sy, -sy, ay, -ay, cy, -cy, ey, -ey }
    local wz = { sz, -sz, az, -az, cz, -cz, ez, -ez }
    local inside = table.create(8, column(t, low, top, x, y, z))
    local open = table.create(8, true)
    for k = 1, LIP_STEPS do
        local far = k * LIP_STEP
        for i = 1, 8 do
            if open[i] then
                local dx, dy, dz = wx[i], wy[i], wz[i]
                local tx, ty, tz = x + dx * far, y + dy * far, z + dz * far
                local now = column(t, low, top, tx, ty, tz)
                if bit32.btest(now, bit32.bnot(inside[i])) or d(tx, ty, tz) >= SURFACE then
                    open[i] = false
                else
                    inside[i] = now
                    if
                        now == 0
                        and not blocked(t, low, top, tx, ty, tz)
                        and openBelow(t, low, top, tx, ty, tz)
                    then
                        -- A little further out where there is room, so the lip does not catch again.
                        local two = LIP_STEP * 2
                        local mx, my, mz = tx + dx * two, ty + dy * two, tz + dz * two
                        if
                            column(
                                    t,
                                    low,
                                    top,
                                    tx + dx * LIP_STEP,
                                    ty + dy * LIP_STEP,
                                    tz + dz * LIP_STEP
                                )
                                == 0
                            and column(t, low, top, mx, my, mz) == 0
                            and openBelow(t, low, top, mx, my, mz)
                        then
                            return mx, my, mz
                        end
                        return tx, ty, tz
                    end
                end
            end
        end
    end
    return nil, 0, 0
end

-- The radius to stand at when there is no way off a lip: `hover` over the rock in the lower body,
-- or as far up toward it as the centre gets through open air. Where even that leaves the lowest
-- point in rock, or there is no such rock, the body stays where it is.
function Ground.perch(
    t: Terrain,
    low: number,
    x: number,
    y: number,
    z: number,
    hover: number
): number
    local density = t.density
    local r = sqrt(x * x + y * y + z * z)
    local ux, uy, uz = x / r, y / r, z / r
    local d = LIP_STEP
    while d <= LIP_STEP - low do
        local under = r - d
        if density(ux * under, uy * under, uz * under) >= SURFACE then
            local lo, hi = under, under + LIP_STEP
            for _ = 1, 10 do
                local mid = (lo + hi) * 0.5
                if density(ux * mid, uy * mid, uz * mid) >= SURFACE then
                    lo = mid
                else
                    hi = mid
                end
            end
            local stand = hi + hover
            local at = r
            while at < stand do
                local higher = min(at + LIP_STEP, stand)
                if density(ux * higher, uy * higher, uz * higher) >= SURFACE then
                    break
                end
                at = higher
            end
            local knee = at + low
            return if density(ux * knee, uy * knee, uz * knee) >= SURFACE then r else at
        end
        d += LIP_STEP
    end
    return r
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
