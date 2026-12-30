-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/Field.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- LensPredict.Field: the planet's density field as Lumina computes it (Rust src/planet
-- density.rs, noise.rs, settings.rs, edits.rs), for predicted movement only. Same arithmetic in
-- the same order on f64 numbers (never Vector3: its f32 parts are 8 mm apart at 100 km), so the
-- ground a prediction stands on is the ground Lumina answers with. It holds terraform edits too:
-- confirmed ones come from Lumina, pending ones are this client's guesses until Lumina answers.

local noise = math.noise
local abs, floor, max, min, sqrt, clamp =
    math.abs, math.floor, math.max, math.min, math.sqrt, math.clamp

local Field = {}

local SURFACE = 0.5
local FEATURE_MAX = 3000
local EDIT_REACH = 102000
local EDIT_SPAN = 2 * EDIT_REACH + 1
local MAX_SEED = 2147483647
local CHAMBER_FREQ, CHAMBER_WIDTH, CHAMBER_HEIGHT = 2.5, 0.35, 0.32
Field.SURFACE = SURFACE

export type Terrain = {
    radius: number,
    gravity: number,
    gen: number, -- bumped whenever the ground changes (Lumina `mesh_gen`)
    props: boolean?, -- false: the world has no cube, ball or ship (nil: it has them)
    density: (x: number, y: number, z: number) -> number,
    crustDensity: (x: number, y: number, z: number) -> number,
    surfaceHeight: (x: number, y: number, z: number) -> number,
    top: number?, -- nothing is solid further than this from the centre (nil: unknown)
}

local function frac(x: number): number
    return x - floor(x)
end

local function setting(v: any, default: number, lo: number, hi: number): number
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then
        v = default
    end
    return clamp(v, lo, hi)
end

-- One key per cell: exact below 2^53 for every cell within EDIT_REACH.
local function cellKey(x: number, y: number, z: number): number
    return ((x + EDIT_REACH) * EDIT_SPAN + (y + EDIT_REACH)) * EDIT_SPAN + (z + EDIT_REACH)
end

-- `settings` is Lumina's planet settings reply (planet_radius, seed, cave_*).
function Field.new(settings: { [string]: any }): any
    local radius = setting(settings.planet_radius, 100000, 24, 1000000)
    -- Lumina's simulation always runs on its default gravity (host `sim_settings`).
    local gravity = setting(settings.sim_gravity, 20, 1, 100)
    local size = setting(settings.cave_size, 0.6, 0.5, 2.5)
    local dens = setting(settings.cave_density, 1.35, 0, 2.5)
    local rarity = setting(settings.cave_rarity, 0.1, 0, 1)
    local caves = settings.cave_enabled ~= false
    local seed = floor(setting(settings.seed, 0, 0, MAX_SEED))
    local sx, sy, sz = 0, 0, 0
    if seed ~= 0 then
        sx = frac(seed * 0.7548776662466927 + 0.137) * 256
        sy = frac(seed * 0.5698402909980532 + 0.519) * 256
        sz = frac(seed * 0.6180339887498949 + 0.871) * 256
    end

    local f = min(radius, FEATURE_MAX)
    local perFeature = radius / f
    local s = f / 700
    local ns1 = max(70 * s, 3)
    local roofMin = 4 + size * 0.25
    local floorDepth = roofMin + clamp(14 + size * 6 + dens, 14, 28)
    local chamberFloor = roofMin + (floorDepth - roofMin) * CHAMBER_HEIGHT
    local mouthMin = 0.34 + (0.05 - 0.34) * rarity
    local pocketMin = 0.3 + (-0.12 - 0.3) * rarity
    local pocketScale = 0.014 * (1.05 / size)
    local tf = 0.014 / size
    local linkThresh = 0.22 + 0.1 * size
    local cf = 0.028 * CHAMBER_FREQ / size
    local thresh = (0.28 + 0.16 * size) * CHAMBER_WIDTH
    local mouthTubeMax = 0.2 + 0.08 * size

    local function surfaceHeight(x: number, y: number, z: number): number
        local r = max(sqrt(x * x + y * y + z * z), 1e-3) / perFeature
        local nx, ny, nz = x / r, y / r, z / r
        local m1 = noise(nx * 0.7 + 1.7 + sx, ny * 0.7 + sy, nz * 0.7 + sz)
        local m2 = noise(nx * 1.45 + 4.2 + sx, ny * 1.45 + sy, nz * 1.45 + 2 + sz)
        local ridge = 1 - abs(noise(nx * 2.1 + 9 + sx, ny * 2.1 + sy, nz * 2.1 + sz))
        local detail = noise(nx * 3.4 + 2 + sx, ny * 3.4 + sy, nz * 3.4 + 5 + sz) * 0.35
        return m1 * (f * 0.28) + m2 * (f * 0.12) + (ridge - 0.32) * (f * 0.16) + detail * (f * 0.04)
    end

    local function crustDensity(x: number, y: number, z: number): number
        local r = sqrt(x * x + y * y + z * z)
        local bump = noise(x / ns1 + sx, y / ns1 + sy, z / ns1 + sz) * (12 * s)
        local adjusted = radius + bump + surfaceHeight(x, y, z)
        local val = adjusted - r
        if r > adjusted + 3 then
            val = min(val, -1)
        end
        return clamp(val, -8, adjusted + 2)
    end

    local function raw(x: number, y: number, z: number): number
        local r = sqrt(x * x + y * y + z * z)
        local adjusted = radius
            + noise(x / ns1 + sx, y / ns1 + sy, z / ns1 + sz) * (12 * s)
            + surfaceHeight(x, y, z)
        local val = adjusted - r
        local depth = val
        if caves and depth > -0.5 then
            local done = false
            if depth >= floorDepth - 1 then
                done = true
            elseif depth <= roofMin then
                local mouth = noise(x * 0.018 + 5 + sx, y * 0.018 + 2 + sy, z * 0.018 + 9 + sz)
                if mouth <= mouthMin then
                    done = true
                    if depth <= 1.1 then
                        val = max(val, SURFACE + 0.85)
                    end
                end
            end
            if not done then
                local pocket = noise(
                    x * pocketScale + 31 + sx,
                    y * pocketScale + sy,
                    z * pocketScale + 17 + sz
                )
                local inChamber = pocket > pocketMin
                local t1 = noise(x * tf + 41 + sx, y * tf + sy, z * tf + 7 + sz)
                local linkTube = abs(t1) * 0.75
                if inChamber or linkTube < linkThresh then
                    local t2 = noise(x * tf * 0.7 + sx, y * tf * 0.7 + 13 + sy, z * tf * 0.7 + sz)
                    linkTube += abs(t2) * 0.4
                end
                local nearLink = linkTube < linkThresh
                local inNetwork = inChamber or nearLink
                if inNetwork or depth <= 1.1 then
                    local c1 = noise(x * cf + 11 + sx, y * cf + sy, z * cf + sz)
                    local c2 = noise(x * cf * 0.8 + sx, y * cf * 0.8 + 19 + sy, z * cf * 0.8 + sz)
                    local tube = abs(c1) * 0.7 + abs(c2) * 0.4
                    local mouth = noise(x * 0.018 + 5 + sx, y * 0.018 + 2 + sy, z * 0.018 + 9 + sz)
                    local isMouth = inNetwork
                        and mouth > mouthMin
                        and (tube < mouthTubeMax or linkTube < mouthTubeMax)
                    if dens > 0.05 and r > radius * 0.34 then
                        if isMouth and depth > -0.2 and depth < floorDepth - 1 then
                            local carve = (mouthTubeMax - min(tube, linkTube))
                                / max(mouthTubeMax, 1e-3)
                            val = min(val, SURFACE - 1.2 - carve * 6)
                        elseif
                            inChamber
                            and depth > roofMin
                            and depth < chamberFloor - 1.2
                            and tube < thresh
                        then
                            val = min(val, SURFACE - 1.15 - (thresh - tube) / thresh * 7)
                        elseif nearLink and depth > roofMin + 0.5 and depth < floorDepth - 1.2 then
                            val =
                                min(val, SURFACE - 1.1 - (linkThresh - linkTube) / linkThresh * 6.5)
                        end
                    end
                    if depth <= 1.1 and not isMouth then
                        val = max(val, SURFACE + 0.85)
                    end
                    if depth >= floorDepth - 1.1 then
                        val = max(val, SURFACE + 1)
                    end
                end
                if not inNetwork and depth > 0.35 then
                    val = max(val, SURFACE + 0.55)
                end
            end
        end
        if r > adjusted + 3 then
            val = min(val, -1)
        end
        return clamp(val, -8, adjusted + 2)
    end

    -- Confirmed cells, and pending strokes merged over them (newest last).
    local confirmed: { [number]: number } = {}
    local confirmedCount = 0
    local pending: { { id: number, cells: { number }, value: number } } = {}
    local overlay: { [number]: number } = {}
    local edited = false

    local self: any

    local function density(x: number, y: number, z: number): number
        if edited then
            local ex, ey, ez = floor(x + 0.5), floor(y + 0.5), floor(z + 0.5)
            if abs(ex) <= EDIT_REACH and abs(ey) <= EDIT_REACH and abs(ez) <= EDIT_REACH then
                local k = ((ex + EDIT_REACH) * EDIT_SPAN + (ey + EDIT_REACH)) * EDIT_SPAN
                    + (ez + EDIT_REACH)
                local v = overlay[k] or confirmed[k]
                if v then
                    return if v > 0 then 5 else -5
                end
            end
        end
        return raw(x, y, z)
    end

    local function changed()
        table.clear(overlay)
        for _, stroke in pending do
            for _, k in stroke.cells do
                overlay[k] = stroke.value
            end
        end
        edited = confirmedCount > 0 or #pending > 0
        self.gen += 1
    end

    -- A solid cell may stand higher than the planet's own mountains.
    local function raise(x: number, y: number, z: number, value: number)
        if value > 0 then
            self.top = max(self.top, sqrt(x * x + y * y + z * z) + 1)
        end
    end

    local function setCell(x: number, y: number, z: number, value: number)
        if abs(x) <= EDIT_REACH and abs(y) <= EDIT_REACH and abs(z) <= EDIT_REACH then
            local k = cellKey(x, y, z)
            if confirmed[k] == nil then
                confirmedCount += 1
            end
            confirmed[k] = value
            raise(x, y, z, value)
        end
    end

    self = {
        radius = radius,
        gravity = gravity,
        gen = 0,
        density = density,
        crustDensity = crustDensity,
        surfaceHeight = surfaceHeight,
        -- Every noise of the crust at its highest, and the crust's lid.
        top = radius + f * 0.54 + 1,
    }

    -- Lumina's brush (`Edits::terraform`): a ball of round(brush) cells around the rounded point.
    local function brushCells(
        x: number,
        y: number,
        z: number,
        brush: number,
        visit: (number, number, number) -> ()
    )
        local b = max(floor(brush + 0.5), 1)
        local bx, by, bz = floor(x + 0.5), floor(y + 0.5), floor(z + 0.5)
        for oz = -b, b do
            for oy = -b, b do
                for ox = -b, b do
                    if ox * ox + oy * oy + oz * oz <= b * b then
                        visit(bx + ox, by + oy, bz + oz)
                    end
                end
            end
        end
    end

    -- Edits Lumina reported: `cells` is a flat x, y, z, value list; `replace` drops older ones.
    function self.confirmCells(cells: { number }, replace: boolean?)
        if replace then
            table.clear(confirmed)
            confirmedCount = 0
        end
        for i = 1, #cells, 4 do
            setCell(cells[i], cells[i + 1], cells[i + 2], cells[i + 3])
        end
        changed()
    end

    -- The cells of a full `cells` list that are not known yet, as a list of the same kind.
    function self.newCells(cells: { number }): { number }
        local out = {}
        for i = 1, #cells, 4 do
            local x, y, z, v = cells[i], cells[i + 1], cells[i + 2], cells[i + 3]
            if
                abs(x) <= EDIT_REACH
                and abs(y) <= EDIT_REACH
                and abs(z) <= EDIT_REACH
                and confirmed[cellKey(x, y, z)] ~= v
            then
                table.insert(out, x)
                table.insert(out, y)
                table.insert(out, z)
                table.insert(out, v)
            end
        end
        return out
    end

    function self.confirmBrush(x: number, y: number, z: number, add: boolean, brush: number)
        local value = if add then 1 else -1
        brushCells(x, y, z, brush, function(cx, cy, cz)
            setCell(cx, cy, cz, value)
        end)
        changed()
    end

    -- This client's own stroke, shown to the predictor at once and dropped by `settle`.
    function self.guessBrush(
        id: number,
        x: number,
        y: number,
        z: number,
        add: boolean,
        brush: number
    )
        local cells = {}
        brushCells(x, y, z, brush, function(cx, cy, cz)
            if abs(cx) <= EDIT_REACH and abs(cy) <= EDIT_REACH and abs(cz) <= EDIT_REACH then
                table.insert(cells, cellKey(cx, cy, cz))
                raise(cx, cy, cz, if add then 1 else -1)
            end
        end)
        table.insert(pending, { id = id, cells = cells, value = if add then 1 else -1 })
        changed()
    end

    -- Drops every guess with an id up to `id` (nil: all). Returns true when the ground changed.
    function self.settle(id: number?): boolean
        local dropped = false
        while pending[1] and (id == nil or pending[1].id <= id) do
            table.remove(pending, 1)
            dropped = true
        end
        if dropped then
            changed()
        end
        return dropped
    end

    function self.editCount(): (number, number)
        return confirmedCount, #pending
    end

    return self
end

return Field
