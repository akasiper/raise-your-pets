-- Draws a recorded tour (record.luau) with two checkouts of the game's code, "old" and "new", the
-- way LensBands and its workers do, and compares the pictures byte for byte or times each stage.
-- Reads TREES (name -> modules), TOUR (text) and OPTIONS from draw.py.

local W, H = OPTIONS.width, OPTIONS.height
local timing = false
local clock = 0
local virtualOs = {
    clock = function()
        return if timing then os.clock() else clock
    end,
}

local function newMachine(name)
    MODULES = TREES[name]
    local inbox = {}
    local values = {}
    local signals = {}
    local storage = {}
    function storage.GetAttribute(_, k)
        return values[k]
    end
    -- Client.start marks the world stale from this signal.
    function storage.GetAttributeChangedSignal(_, k)
        local list = signals[k]
        if not list then
            list = {}
            signals[k] = list
        end
        return {
            Connect = function(_, fn)
                table.insert(list, fn)
                return { Disconnect = function() end }
            end,
        }
    end
    local function setValue(k, v)
        if values[k] == v then
            return
        end
        values[k] = v
        local list = signals[k]
        if list then
            for _, fn in list do
                fn()
            end
        end
    end
    function storage.WaitForChild(_, folder)
        if folder ~= "LensStream" then
            return node("ReplicatedStorage/" .. folder)
        end
        return {
            WaitForChild = function(_, child)
                return {
                    FireServer = function() end,
                    OnClientEvent = {
                        Connect = function(_, fn)
                            inbox[child] = fn
                        end,
                    },
                }
            end,
        }
    end
    local player = {
        GetAttribute = function(_, k)
            return values[k]
        end,
    }
    local services = {
        HttpService = {
            JSONDecode = function(_, s)
                return parseJson(s)
            end,
        },
        Players = { LocalPlayer = player },
        ReplicatedStorage = storage,
    }
    local load = realm({
        game = {
            GetService = function(_, n)
                return services[n]
            end,
        },
        os = virtualOs,
        warn = print,
    })
    -- Everything is loaded while MODULES points at this tree.
    local client = load("LensStream/Client")
    local renderer = load("LensRenderer")
    local session = renderer.newPlanetSession(W, H)
    return {
        name = name,
        inbox = inbox,
        values = values,
        setValue = setValue,
        client = client,
        renderer = renderer,
        session = session,
    }
end

local machines = {}
for _, name in OPTIONS.trees do
    table.insert(machines, newMachine(name))
end

local function newPool(m, count)
    local pool = { state = { published = {}, publishedFar = {} }, workers = {} }
    for _, band in m.renderer.PlanetBands.split(H, count) do
        table.insert(
            pool.workers,
            { band = band, worker = m.renderer.PlanetBands.newWorker(W, H, band.y0, band.y1) }
        )
    end
    return pool
end

-- One frame through a pool. Returns the packet and per-band times when `times` is given.
local function drawPool(m, pool, visit)
    local bands = m.renderer.PlanetBands
    local update, view = m.session:bandFrameFor(pool.state, W, H)
    local packet = bands.pack({ u = update, v = view })
    for i, w in pool.workers do
        local frame = bands.unpack(packet)
        w.worker:apply(frame.u)
        local rows, info = w.worker:render(frame.v)
        visit(i, rows, info)
    end
    return packet
end

-- Thin air on request: the recorded tour never climbs high enough for stars and the planet's halo.
if OPTIONS.air then
    for _, m in machines do
        local world = m.session.world
        local build = world.buildView
        assert(build, "the session's world builds no view")
        world.buildView = function(...)
            local view = build(...)
            view.resolve.atmosphere = OPTIONS.air
            return view
        end
    end
end

local function tour(onView)
    for text in string.gmatch(TOUR, "[^\n]+") do
        local kind, at, rest = string.match(text, "^>(%a) (%S+) ?(.*)$")
        if not kind then
            continue
        end
        clock = tonumber(at)
        if kind == "C" then
            onView(rest)
            continue
        end
        local words = string.split(rest, " ")
        local args = {}
        for i, w in words do
            local c = string.sub(w, 1, 1)
            if kind ~= "W" then
                args[i] = if c == "x"
                    then unhex(string.sub(w, 2))
                    elseif c == "T" then true
                    elseif c == "F" then false
                    elseif c == "n" then tonumber(string.sub(w, 2))
                    elseif c == "-" and #w == 1 then nil
                    else tonumber(w)
            end
        end
        for _, m in machines do
            if kind == "M" then
                m.inbox[words[1]](table.unpack(args, 2, #words))
            elseif kind == "W" then
                m.setValue("LENS_WORLD", rest)
            elseif kind == "S" then
                m.setValue("LensSlot", args[1])
            elseif kind == "I" then
                m.session:sendInput({
                    moveX = args[1],
                    moveZ = args[2],
                    ascend = args[3],
                    roll = args[4],
                    gear = args[5],
                    yaw = args[6],
                    pitch = args[7],
                    zoom = args[8],
                    jump = args[9],
                    interact = args[10],
                    boost = args[11],
                }, 1 / 60)
            elseif kind == "D" then
                m.client.terraform(
                    args[1],
                    args[2],
                    Vector3.new(args[3], args[4], args[5]),
                    Vector3.new(args[6], args[7], args[8])
                )
            end
        end
    end
end

local function differing(a, b)
    local n, first = 0, nil
    for o = 0, buffer.len(a) - 4, 4 do
        if buffer.readu32(a, o) ~= buffer.readu32(b, o) then
            n += 1
            first = first or o // 4
        end
    end
    return n, first
end

local function median(t)
    table.sort(t)
    return t[if OPTIONS.best then 1 else (#t + 1) // 2]
end

local modes = {}

-- Every view of the tour through both trees, as bands of two sizes and as one frame, in the styles
-- and effect settings a player can choose. The pictures must be the same byte for byte.
function modes.compare()
    local LOOKS = {
        { "comic", 127, true },
        { "comic", 127, true },
        { "comic", 0, true },
        { "cel", 127, true },
        { "comic", 127, false },
        { "comic", 16 + 64, true },
    }
    local views, drawn, pools = 0, {}, {}
    local pictures, bad = 0, 0
    tour(function(label)
        views += 1
        if (views - 1) % OPTIONS.every ~= 0 then
            return
        end
        local look = LOOKS[#drawn % #LOOKS + 1]
        local single = #drawn % 5 == 4
        local results = {}
        for i, m in machines do
            m.session:setStyle(look[1])
            m.session:setShading(look[2])
            m.session:setEffects({ krackle = look[3], speedLines = look[3] })
            local out, triangles = {}, 0
            if single then
                local rgba, info = m.session:render()
                table.insert(out, buffer.tostring(rgba))
                triangles = info.triangles
            else
                pools[m] = pools[m] or newPool(m, OPTIONS.bands)
                drawPool(m, pools[m], function(_, rows, info)
                    table.insert(out, buffer.tostring(rows))
                    triangles += info.triangles
                end)
            end
            results[i] = { out = out, triangles = triangles }
        end
        table.insert(drawn, label)
        pictures += 1
        local wrong = 0
        for i, part in results[1].out do
            if part ~= results[2].out[i] then
                local n, first =
                    differing(buffer.fromstring(part), buffer.fromstring(results[2].out[i]))
                wrong += n
                print(`  band {i}: first at x {first % W}, row {first // W}`)
            end
        end
        if wrong > 0 then
            bad += 1
        end
        print(
            string.format(
                "%-8s %6.2f s  %-5s fx %3d %s  %6d triangles  %s",
                label,
                clock,
                look[1],
                look[2],
                if single then "whole" else "bands",
                results[1].triangles,
                if wrong == 0 then "same" else `{wrong} PIXELS DIFFER`
            )
        )
    end)
    print(`{pictures} pictures, {bad} different`)
    if bad > 0 then
        error("the pictures differ", 0)
    end
end

-- Finds the views nearest to the wanted triangle counts, then times old and new in turns on them.
function modes.scan()
    local pool
    tour(function(label)
        local m = machines[1]
        pool = pool or newPool(m, OPTIONS.bands)
        local triangles, fragments = 0, 0
        drawPool(m, pool, function(_, _, info)
            triangles += info.triangles
            fragments += info.fragments
        end)
        print(
            string.format(
                "%-8s %7.3f  %6d triangles %8d fragments  %d chunks drawn",
                label,
                clock,
                triangles,
                fragments,
                m.session:stats().chunks_drawn
            )
        )
    end)
end

function modes.time()
    local pools = {}
    local wanted = {}
    for _, t in OPTIONS.at do
        wanted[string.format("%.3f", t)] = true
    end
    tour(function(label)
        if not wanted[string.format("%.3f", clock)] then
            return
        end
        local rows = {}
        local seen = {}
        for _, m in machines do
            pools[m] = pools[m] or newPool(m, OPTIONS.bands)
            rows[m] = {
                view = {},
                pack = {},
                worst = {},
                sum = {},
                geo = {},
                res = {},
                open = {},
                garbage = {},
            }
            drawPool(m, pools[m], function() end) -- the meshes arrive
        end
        for round = 1, OPTIONS.rounds do
            for k = 1, #machines do
                local m = machines[(round + k) % #machines + 1]
                local pool, bands, r = pools[m], m.renderer.PlanetBands, rows[m]
                local triangles = 0
                -- buildView reads the clock to place things: only the workers see the real one.
                collectgarbage("collect")
                local g0 = collectgarbage("count")
                local t0 = os.clock()
                local update, view = m.session:bandFrameFor(pool.state, W, H)
                local t1 = os.clock()
                local packet = bands.pack({ u = update, v = view })
                local t2 = os.clock()
                local garbage = collectgarbage("count") - g0
                table.insert(r.view, (t1 - t0) * 1000)
                table.insert(r.pack, (t2 - t1) * 1000)
                local worst, sum, geo, res, open = 0, 0, 0, 0, 0
                timing = true
                for i, w in pool.workers do
                    local from = os.clock()
                    local frame = bands.unpack(packet)
                    w.worker:apply(frame.u)
                    local mid = os.clock()
                    local _, info = w.worker:render(frame.v)
                    local ms = (os.clock() - from) * 1000
                    r[i] = r[i] or {}
                    table.insert(r[i], ms)
                    worst = math.max(worst, ms)
                    sum += ms
                    geo += info.geometryMs
                    res += info.resolveMs
                    open += (mid - from) * 1000
                    triangles += info.triangles
                end
                timing = false
                seen[m] = triangles
                table.insert(r.worst, worst)
                table.insert(r.sum, sum)
                table.insert(r.geo, geo)
                table.insert(r.res, res)
                table.insert(r.open, open)
                table.insert(r.garbage, garbage)
            end
        end
        for _, m in machines do
            local r = rows[m]
            print(
                string.format(
                    "%-8s %-4s %6d tris | main: view %5.2f pack %5.2f, %5.0f KB | all bands: geometry %6.1f resolve %6.1f unpack %4.1f = %6.1f ms, slowest band %5.2f",
                    label,
                    m.name,
                    seen[m],
                    median(r.view),
                    median(r.pack),
                    median(r.garbage),
                    median(r.geo),
                    median(r.res),
                    median(r.open),
                    median(r.sum),
                    median(r.worst)
                )
            )
            if OPTIONS.each then
                local each = {}
                for i = 1, #pools[m].workers do
                    each[i] = string.format("%.1f", median(r[i]))
                end
                print("    " .. table.concat(each, " "))
            end
        end
    end)
end

modes[OPTIONS.mode]()
