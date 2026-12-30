-- Roblox stand-ins for the tests: Vector3 rounds to f32 like the engine, CFrame is three f32 axis
-- vectors and a position. Then `lens(path)` loads a real module and `check` counts results.
local f = buffer.create(4)
local function r(x)
    buffer.writef32(f, 0, x)
    return buffer.readf32(f, 0)
end
local V = {}
local function v(x, y, z)
    return setmetatable({ X = r(x), Y = r(y), Z = r(z) }, V)
end
V.__index = function(s, k)
    if k == "Magnitude" then
        return math.sqrt(s.X * s.X + s.Y * s.Y + s.Z * s.Z)
    elseif k == "Unit" then
        local m = s.Magnitude
        return v(s.X / m, s.Y / m, s.Z / m)
    end
    return V[k]
end
V.__add = function(a, b)
    return v(a.X + b.X, a.Y + b.Y, a.Z + b.Z)
end
V.__sub = function(a, b)
    return v(a.X - b.X, a.Y - b.Y, a.Z - b.Z)
end
V.__unm = function(a)
    return v(-a.X, -a.Y, -a.Z)
end
V.__mul = function(a, b)
    if type(a) == "number" then
        a, b = b, a
    end
    if type(b) == "number" then
        return v(a.X * b, a.Y * b, a.Z * b)
    end
    return v(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end
V.__div = function(a, b)
    return v(a.X / b, a.Y / b, a.Z / b)
end
V.__eq = function(a, b)
    return a.X == b.X and a.Y == b.Y and a.Z == b.Z
end
function V.Dot(a, b)
    return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end
function V.Cross(a, b)
    return v(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
end
function V.Lerp(a, b, t)
    return a + (b - a) * t
end
local Vector3 = {
    new = function(x, y, z)
        return v(x or 0, y or 0, z or 0)
    end,
}
Vector3.zero, Vector3.one = v(0, 0, 0), v(1, 1, 1)
Vector3.xAxis, Vector3.yAxis, Vector3.zAxis = v(1, 0, 0), v(0, 1, 0), v(0, 0, 1)

local C = {}
local function cf(p, x, y, z)
    return setmetatable({ Position = p, RightVector = x, UpVector = y, ZVector = z }, C)
end
C.__index = function(s, k)
    if k == "LookVector" then
        return -s.ZVector
    elseif k == "XVector" then
        return s.RightVector
    elseif k == "YVector" then
        return s.UpVector
    elseif k == "Rotation" then
        return cf(Vector3.zero, s.RightVector, s.UpVector, s.ZVector)
    elseif k == "X" or k == "Y" or k == "Z" then
        return s.Position[k]
    end
    return C[k]
end
local function rot(s, a)
    return s.RightVector * a.X + s.UpVector * a.Y + s.ZVector * a.Z
end
C.__mul = function(a, b)
    if getmetatable(b) == V then
        return a.Position + rot(a, b)
    end
    return cf(
        a.Position + rot(a, b.Position),
        rot(a, b.RightVector),
        rot(a, b.UpVector),
        rot(a, b.ZVector)
    )
end
C.__eq = function(a, b)
    return a.Position == b.Position
        and a.RightVector == b.RightVector
        and a.UpVector == b.UpVector
        and a.ZVector == b.ZVector
end
C.__add = function(a, b)
    return cf(a.Position + b, a.RightVector, a.UpVector, a.ZVector)
end
C.__sub = function(a, b)
    return cf(a.Position - b, a.RightVector, a.UpVector, a.ZVector)
end
function C.PointToWorldSpace(a, b)
    return a * b
end
function C.VectorToWorldSpace(a, b)
    return rot(a, b)
end
function C.Inverse(s)
    local x, y, z = s.RightVector, s.UpVector, s.ZVector
    local i = cf(Vector3.zero, v(x.X, y.X, z.X), v(x.Y, y.Y, z.Y), v(x.Z, y.Z, z.Z))
    i.Position = -rot(i, s.Position)
    return i
end
local function axis(p, a, t)
    local c, s, k = math.cos(t), math.sin(t), 1 - math.cos(t)
    local x, y, z = a.X, a.Y, a.Z
    return cf(
        p,
        v(c + x * x * k, y * x * k + z * s, z * x * k - y * s),
        v(x * y * k - z * s, c + y * y * k, z * y * k + x * s),
        v(x * z * k + y * s, y * z * k - x * s, c + z * z * k)
    )
end
function C.ToAxisAngle(s)
    local x, y, z = s.RightVector, s.UpVector, s.ZVector
    local ax = v(y.Z - z.Y, z.X - x.Z, x.Y - y.X)
    local m = ax.Magnitude
    local t = math.atan2(m, x.X + y.Y + z.Z - 1)
    if m < 1e-9 then
        return Vector3.xAxis, t
    end
    return ax / m, t
end
function C.Lerp(a, b, t)
    local ax, an = (a:Inverse() * b).Rotation:ToAxisAngle()
    local d = a.Rotation * axis(Vector3.zero, ax, an * t)
    return cf(a.Position:Lerp(b.Position, t), d.RightVector, d.UpVector, d.ZVector)
end
local CFrame = {}
function CFrame.fromMatrix(p, x, y, z)
    return cf(p, x, y, z or x:Cross(y))
end
function CFrame.fromAxisAngle(a, t)
    return axis(Vector3.zero, a.Unit, t)
end
function CFrame.Angles(x, y, z)
    return axis(Vector3.zero, Vector3.xAxis, x)
        * axis(Vector3.zero, Vector3.yAxis, y)
        * axis(Vector3.zero, Vector3.zAxis, z)
end
function CFrame.new(x, y, z, qx, qy, qz, qw)
    if x == nil then
        x = Vector3.zero
    end
    local p = if type(x) == "number" then v(x, y, z) else x
    if not qx then
        return cf(p, Vector3.xAxis, Vector3.yAxis, Vector3.zAxis)
    end
    return cf(
        p,
        v(1 - 2 * (qy * qy + qz * qz), 2 * (qx * qy + qz * qw), 2 * (qx * qz - qy * qw)),
        v(2 * (qx * qy - qz * qw), 1 - 2 * (qx * qx + qz * qz), 2 * (qy * qz + qx * qw)),
        v(2 * (qx * qz + qy * qw), 2 * (qy * qz - qx * qw), 1 - 2 * (qx * qx + qy * qy))
    )
end
CFrame.identity = CFrame.new()

-- Instance-path stand-in: script.Parent.X and Shared:WaitForChild("X") name module files.
local function node(path)
    return setmetatable({ __path = path }, {
        __index = function(_, k)
            if k == "Parent" then
                return node((string.gsub(path, "/[^/]+$", "")))
            elseif k == "WaitForChild" or k == "FindFirstChild" then
                return function(_, n)
                    return node(path .. "/" .. n)
                end
            end
            return node(path .. "/" .. k)
        end,
    })
end

-- A machine: its own copy of every module, seeing the engine in `env` (engine.luau). `modules` is
-- another version of the code, `wrap` sees each module before anything uses it (frames.luau).
local function realm(env, modules, wrap)
    local loaded = {}
    local function load(n)
        local path = n.__path
        if loaded[path] == nil then
            local e = env or { os = os, warn = print }
            local make = assert((modules or MODULES)[path], "no module " .. path)
            loaded[path] = make(
                node(path),
                load,
                e.game,
                e.workspace,
                e.task,
                e.os,
                e.warn,
                e.Instance,
                e.Enum,
                Vector3,
                CFrame
            ) or true
            if wrap then
                wrap(path, loaded[path])
            end
        end
        return loaded[path]
    end
    return function(path)
        return load(
            node(if string.find(path, "^S") then path else "ReplicatedStorage/Shared/" .. path)
        )
    end
end

local lens = realm()

local passed, failed = 0, 0
local function check(name, ok, detail)
    if ok then
        passed += 1
    else
        failed += 1
        if failed <= 20 then
            print(`FAIL {name}{if detail ~= nil then ": " .. tostring(detail) else ""}`)
        end
    end
end

local function finish()
    print(`{passed} passed, {failed} failed`)
    if failed > 0 then
        error("tests failed", 0)
    end
end

local function unhex(h)
    local b = buffer.create(#h // 2)
    for i = 0, #h // 2 - 1 do
        buffer.writeu8(b, i, tonumber(string.sub(h, i * 2 + 1, i * 2 + 2), 16))
    end
    return b
end

local function hex(b, o, stop)
    local t = {}
    for i = o or 0, (stop or buffer.len(b)) - 1 do
        table.insert(t, string.format("%02x", buffer.readu8(b, i)))
    end
    return table.concat(t)
end

-- Small JSON reader for the fixtures (null inside a list reads as false).
local function parseJson(text)
    local at = 1
    local value
    local function skip()
        at = string.find(text, "[^%s]", at) or #text + 1
    end
    local function list(close, each)
        local out = {}
        at += 1
        skip()
        while string.sub(text, at, at) ~= close do
            each(out)
            skip()
            if string.sub(text, at, at) == "," then
                at += 1
                skip()
            end
        end
        at += 1
        return out
    end
    function value()
        skip()
        local c = string.sub(text, at, at)
        if c == '"' then
            local stop = string.find(text, '"', at + 1, true)
            local s = string.sub(text, at + 1, stop - 1)
            at = stop + 1
            return s
        elseif c == "[" then
            return list("]", function(out)
                table.insert(out, value() or false)
            end)
        elseif c == "{" then
            return list("}", function(out)
                local k = value()
                skip()
                at += 1
                out[k] = value()
            end)
        end
        local word = string.match(text, "^[%w%.%+%-]+", at)
        at += #word
        if word == "true" then
            return true
        elseif word == "false" then
            return false
        elseif word == "null" then
            return nil
        end
        return assert(tonumber(word), word)
    end
    return value()
end
