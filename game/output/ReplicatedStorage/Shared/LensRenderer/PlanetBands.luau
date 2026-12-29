-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/PlanetBands.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!native
--!optimize 2
-- Parallel planet rendering by row bands. The session (main thread) owns the world and
-- publishes mesh updates plus a per-frame view (PlanetWorld.meshUpdate / buildView);
-- each worker (one per Roblox Actor) mirrors the meshes and renders its rows with the
-- same PlanetDraw path, returning just its band of RGBA. Packets are plain arrays and
-- string-keyed tables so they survive Actor messaging.

local Comic = require(script.Parent.Comic)
local PlanetDraw = require(script.Parent.PlanetDraw)

local PlanetBands = {}

export type Band = { y0: number, y1: number }

-- Split `height` rows into `count` contiguous bands [y0, y1).
-- Band edges fall on even rows: the resolve works on row pairs (ink blocks, shadow samples).
function PlanetBands.split(height: number, count: number): { Band }
    local bands = {}
    local function edge(i: number): number
        if i >= count then
            return height
        end
        local y = (height * i) // count
        return y - y % 2
    end
    for i = 0, count - 1 do
        local y0, y1 = edge(i), edge(i + 1)
        if y1 > y0 then
            table.insert(bands, { y0 = y0, y1 = y1 })
        end
    end
    return bands
end

local Worker = {}
Worker.__index = Worker

export type Worker = typeof(setmetatable(
    {} :: {
        width: number,
        y0: number,
        y1: number,
        target: Comic.Target,
        meshes: { [string]: PlanetDraw.DrawMesh },
        far: PlanetDraw.DrawMesh?,
        out: buffer,
    },
    Worker
))

function PlanetBands.newWorker(width: number, height: number, y0: number, y1: number): Worker
    local target = Comic.newBandTarget(width, height, y0, y1)
    return setmetatable({
        width = width,
        y0 = y0,
        y1 = y1,
        target = target,
        meshes = {},
        far = nil,
        out = buffer.create(width * (y1 - y0) * 4),
    }, Worker)
end

function Worker.apply(self: Worker, update: any)
    for _, entry in update.set do
        self.meshes[entry.key] = entry.mesh
    end
    for _, key in update.remove do
        self.meshes[key] = nil
    end
    if update.far then
        self.far = update.far
    end
end

-- Renders the band; returns its RGBA rows (stride = width * 4) and timings.
function Worker.render(self: Worker, view: PlanetDraw.View): (buffer, any)
    -- Props arrive slimmed (bandFrame): triangles and unchanged vertices are kept from the
    -- frames that last carried them.
    local held = (self :: any).props
    if not held then
        held = {}
        (self :: any).props = held
    end
    for i, p in view.props :: { any } do
        local h = held[p.id]
        if not h then
            h = {}
            held[p.id] = h
        end
        if p.shape then
            h.tris, h.mats = p.shape.tris, p.shape.mats
        end
        if p.verts then
            h.verts, h.light = p.verts, p.light
        end
        view.props[i] = {
            verts = h.verts,
            light = h.light,
            tris = h.tris,
            mats = h.mats,
            vertCount = p.vertCount,
            albedo = p.albedo,
            albedos = p.albedos,
            id = p.id,
        } :: any
    end
    local geometryMs, resolveMs = PlanetDraw.draw(self.target, view, self.meshes, self.far)
    local stride = self.width * 4
    local from = (self.y0 - self.target.rowOff) * stride
    buffer.copy(self.out, 0, self.target.rgba, from, (self.y1 - self.y0) * stride)
    return self.out,
        {
            geometryMs = geometryMs,
            resolveMs = resolveMs,
            triangles = self.target.triangles,
            fragments = self.target.fragments,
        }
end

-- Packets as one buffer. Actor messages deep-copy tables value by value for every
-- recipient, while a buffer is copied in one block, so the host packs a frame once and
-- each worker unpacks its own copy in parallel. Numbers are stored as f64 (exact).
local T_NUMBER, T_STRING, T_TRUE, T_FALSE, T_ARRAY, T_MAP, T_NUMBERS = 1, 2, 3, 4, 5, 6, 7

local scratch = buffer.create(64 * 1024)
local cursor = 0

local function reserve(bytes: number)
    local need = cursor + bytes
    local size = buffer.len(scratch)
    if need > size then
        while size < need do
            size *= 2
        end
        local grown = buffer.create(size)
        buffer.copy(grown, 0, scratch, 0, cursor)
        scratch = grown
    end
end

local function write(value: any)
    local kind = type(value)
    if kind == "number" then
        reserve(9)
        buffer.writeu8(scratch, cursor, T_NUMBER)
        buffer.writef64(scratch, cursor + 1, value)
        cursor += 9
    elseif kind == "string" then
        local n = #value
        reserve(5 + n)
        buffer.writeu8(scratch, cursor, T_STRING)
        buffer.writeu32(scratch, cursor + 1, n)
        buffer.writestring(scratch, cursor + 5, value)
        cursor += 5 + n
    elseif kind == "boolean" then
        reserve(1)
        buffer.writeu8(scratch, cursor, if value then T_TRUE else T_FALSE)
        cursor += 1
    elseif kind == "table" then
        local n = #value
        local count = 0
        local numbers = true
        for _, v in value do
            count += 1
            if numbers and type(v) ~= "number" then
                numbers = false
            end
        end
        if count == n and numbers then
            reserve(5 + n * 8)
            buffer.writeu8(scratch, cursor, T_NUMBERS)
            buffer.writeu32(scratch, cursor + 1, n)
            local o = cursor + 5
            for i = 1, n do
                buffer.writef64(scratch, o, value[i])
                o += 8
            end
            cursor = o
        elseif count == n then
            reserve(5)
            buffer.writeu8(scratch, cursor, T_ARRAY)
            buffer.writeu32(scratch, cursor + 1, n)
            cursor += 5
            for i = 1, n do
                write(value[i])
            end
        else
            reserve(5)
            buffer.writeu8(scratch, cursor, T_MAP)
            buffer.writeu32(scratch, cursor + 1, count)
            cursor += 5
            for k, v in value do
                write(k)
                write(v)
            end
        end
    else
        error(`PlanetBands.pack: unsupported {kind}`)
    end
end

function PlanetBands.pack(value: any): buffer
    cursor = 0
    write(value)
    local out = buffer.create(cursor)
    buffer.copy(out, 0, scratch, 0, cursor)
    return out
end

local function read(b: buffer, o: number): (any, number)
    local tag = buffer.readu8(b, o)
    if tag == T_NUMBER then
        return buffer.readf64(b, o + 1), o + 9
    elseif tag == T_STRING then
        local n = buffer.readu32(b, o + 1)
        return buffer.readstring(b, o + 5, n), o + 5 + n
    elseif tag == T_TRUE then
        return true, o + 1
    elseif tag == T_FALSE then
        return false, o + 1
    elseif tag == T_NUMBERS then
        local n = buffer.readu32(b, o + 1)
        local t = table.create(n)
        o += 5
        for i = 1, n do
            t[i] = buffer.readf64(b, o)
            o += 8
        end
        return t, o
    elseif tag == T_ARRAY then
        local n = buffer.readu32(b, o + 1)
        local t = table.create(n)
        o += 5
        for i = 1, n do
            t[i], o = read(b, o)
        end
        return t, o
    elseif tag == T_MAP then
        local n = buffer.readu32(b, o + 1)
        local t = {}
        o += 5
        for _ = 1, n do
            local k
            k, o = read(b, o)
            t[k], o = read(b, o)
        end
        return t, o
    end
    error(`PlanetBands.unpack: bad tag {tag}`)
end

function PlanetBands.unpack(b: buffer): any
    return (read(b, 0))
end

return PlanetBands
