-- The host freezes its globals; tests replace some of these functions.
local LUMINA = table.clone(LUMINA)
-- A small Roblox around the real relay and the real clients: virtual time, tasks, remotes over a
-- late and lossy link, and HttpService answering from Lumina's tick server (LUMINA, see lumina/).
local START = 1798500000000 -- unix ms at virtual time 0
local FRAME = 1 / 60
local Enum = { WebStreamClientType = { WebSocket = 1 } }

local clock = 0
local events, order = {}, 0
local function after(delay, fn)
    order += 1
    local e = { at = clock + math.max(delay, 0), n = order, fn = fn }
    local i = #events
    while i > 0 and (events[i].at < e.at or (events[i].at == e.at and events[i].n < e.n)) do
        i -= 1
    end
    -- Latest first, so the next event is popped off the end.
    table.insert(events, i + 1, e)
end

local function advance(untilTime)
    while #events > 0 and events[#events].at <= untilTime do
        local e = table.remove(events)
        clock = e.at
        e.fn()
    end
    clock = untilTime
end

local function resume(co, ...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then
        error(debug.traceback(co, tostring(err)), 0)
    end
end

local task = {}
function task.spawn(fn, ...)
    resume(coroutine.create(fn), ...)
end
function task.wait(t)
    local co, from = coroutine.running(), clock
    after(math.max(t or 0, FRAME), function()
        resume(co, clock - from)
    end)
    return coroutine.yield()
end

local function signal()
    local list = {}
    return {
        Connect = function(_, fn)
            table.insert(list, fn)
            return {
                Disconnect = function()
                    table.remove(list, assert(table.find(list, fn)))
                end,
            }
        end,
        fire = function(...)
            for _, fn in table.clone(list) do
                fn(...)
            end
        end,
    }
end

local function encodeJson(v)
    if type(v) == "table" then
        local out = {}
        -- Roblox writes an empty table as an array.
        if #v > 0 or next(v) == nil then
            for _, x in v do
                table.insert(out, encodeJson(x))
            end
            return "[" .. table.concat(out, ",") .. "]"
        end
        for k, x in v do
            table.insert(out, `"{k}":{encodeJson(x)}`)
        end
        return "{" .. table.concat(out, ",") .. "}"
    elseif type(v) == "string" then
        return `"{v}"`
    end
    return if type(v) == "number" then string.format("%.17g", v) else tostring(v)
end

local function attributes(o)
    local values, signals = {}, {}
    function o.GetAttribute(_, k)
        return values[k]
    end
    function o.SetAttribute(_, k, v)
        local changed = values[k] ~= v
        values[k] = v
        if changed and signals[k] then
            signals[k].fire()
        end
    end
    function o.GetAttributeChangedSignal(_, k)
        signals[k] = signals[k] or signal()
        return signals[k]
    end
    return o
end

local function copy(v)
    if type(v) == "buffer" then
        local b = buffer.create(buffer.len(v))
        buffer.copy(b, 0, v)
        return b
    end
    return if type(v) == "table" then table.clone(v) else v
end

-- opts: http { rtt, jitter, loss, slow, rate }, routes (Lumina's real ones; keep real time then), schema, socket (Studio's web stream), settings.
-- With `slow`, answers take that many times the time Lumina really worked on them and share a pipe of
-- `rate` bytes per second: one after the other, or with `fair` ticks and terrain get half each. A client's link may have a `rate` too.
-- `server.tap(name, buffer)` sees every packet between the server and the clients.
local function newServer(opts)
    -- One server at a time: the last one's tasks and packets end here.
    table.clear(events)
    local server = {
        clients = {},
        warnings = {},
        posts = 0,
        failedPosts = 0,
        httpUp = 0,
        httpDown = 0,
        httpBroken = false,
        oversized = 0,
        ticks = 0, -- tick POSTs answered, the time they took together and the longest
        tickTook = 0,
        tickWorst = 0,
        ran = 0, -- when the client code that runs now began
        heartbeat = signal(),
        removing = signal(),
    }
    local http = opts.http or { rtt = 0.03, jitter = 0.01, loss = 0 }
    -- How much later an answer leaves: Lumina's work on one core, which posts without inputs share
    -- with the ticks, then its turn in the pipe back.
    local workAt, pipeAt = 0, 0
    local function leaves(body, answer, seconds)
        if not http.slow then
            return 0
        end
        local at = seconds * http.slow
        local tick = string.sub(body, 13, 13) == "c" -- 0x70 comes first
        if tick then
            at = clock + (if workAt > clock then at * 2 else at)
            if http.fair then
                return at - clock + #answer / http.rate * (if pipeAt > at then 2 else 1)
            end
        else
            at += math.max(clock, workAt)
            workAt = at
        end
        pipeAt = math.max(pipeAt, at) + #answer / http.rate
        return pipeAt - clock
    end

    local HttpService = {}
    function HttpService.JSONEncode(_, v)
        return encodeJson(v)
    end
    function HttpService.JSONDecode(_, s)
        return parseJson(s)
    end
    function HttpService.RequestAsync(_, req)
        local co = coroutine.running()
        local out, back =
            http.rtt / 2 + math.random() * http.jitter, http.rtt / 2 + math.random() * http.jitter
        local answer
        after(out, function()
            local held = 0
            if server.httpBroken or math.random() < http.loss then
                server.failedPosts += 1
                after(back, function()
                    resume(co, nil)
                end)
                return
            end
            if opts.routes then
                local path = string.match(req.Url, "^%w+://[^/]+([^?]*)")
                local status, text = LUMINA.http(path, req.Body)
                assert(status == 200, `{path}: {status} {text}`)
                if req.Body then
                    server.posts += 1
                    server.httpUp += #req.Body
                    server.httpDown += #text
                end
                answer = text
            elseif string.find(req.Url, "/contract", 1, true) then
                answer = encodeJson({ schemaHash = opts.schema or LUMINA.schema })
            else
                server.posts += 1
                server.httpUp += #req.Body
                local before = LUMINA.terraforms()
                local from = os.clock()
                answer = LUMINA.frame(req.Body, START + clock * 1000)
                server.httpDown += #answer
                held = leaves(req.Body, answer, os.clock() - from)
                if string.sub(req.Body, 13, 13) == "c" then
                    local took = out + held + back
                    server.ticks += 1
                    server.tickTook += took
                    server.tickWorst = math.max(server.tickWorst, took)
                end
                -- Lumina did it, but nobody hears of it.
                if server.loseTerraform and LUMINA.terraforms() > before then
                    server.loseTerraform = false
                    server.failedPosts += 1
                    answer = nil
                end
            end
            after(held + back, function()
                resume(co, answer)
            end)
        end)
        local body = coroutine.yield()
        if not body then
            error("HttpError: ConnectFail")
        end
        return { Success = true, StatusCode = 200, Body = body }
    end
    function HttpService.CreateWebStreamClient()
        assert(opts.socket, "CreateWebStreamClient is only available in Studio")
        local ws =
            { Opened = signal(), MessageReceived = signal(), Error = signal(), Closed = signal() }
        local lastUp, lastDown = 0, 0
        function ws.Send(_, text)
            local at = math.max(clock + http.rtt / 2 + math.random() * http.jitter, lastUp)
            lastUp = at
            after(at - clock, function()
                -- `server.socketStuck`: the socket alone carries nothing any more.
                if server.httpBroken or server.socketStuck then
                    return
                end
                server.posts += 1
                server.httpUp += #text
                local answer = LUMINA.frame(text, START + clock * 1000)
                server.httpDown += #answer
                local back = math.max(clock + http.rtt / 2 + math.random() * http.jitter, lastDown)
                lastDown = back
                after(back - clock, function()
                    ws.MessageReceived.fire(answer)
                end)
            end)
        end
        function ws.Close() end
        after(http.rtt, function()
            ws.Opened.fire()
        end)
        return ws
    end

    -- One message over a client's link. Reliable ones arrive in order and are sent again when lost.
    local function carry(client, name, reliable, up, args, deliver)
        local bytes = 0
        for i = 1, args.n do
            args[i] = copy(args[i])
            if type(args[i]) == "buffer" then
                bytes += buffer.len(args[i])
                if server.tap then
                    server.tap(name, args[i])
                end
            end
        end
        local count = client.bytes[name] or { up = 0, down = 0, packets = 0 }
        client.bytes[name] = count
        count.packets += 1
        count[if up then "up" else "down"] += bytes
        if not reliable and bytes > 900 then
            server.oversized += 1
            return
        end
        local link = client.link
        local queued = 0
        if link.rate and not up then
            client.pipeAt = math.max(client.pipeAt or 0, clock) + bytes / link.rate
            queued = client.pipeAt - clock
        end
        local function late()
            return queued + link.rtt / 2 + math.random() * link.jitter
        end
        if not reliable then
            if not link.down and math.random() >= link.loss then
                after(late(), deliver)
            end
            return
        end
        local key = if up then "upAt" else "downAt"
        local function try()
            if link.down then
                after(0.1, try)
                return
            end
            local at = clock + late() + (if math.random() < link.loss then link.rtt else 0)
            at = math.max(at, client[key])
            client[key] = at
            after(at - clock, deliver)
        end
        try()
    end

    local function remote(class)
        local r = { ClassName = class, OnServerEvent = signal(), byClient = {} }
        local reliable = class == "RemoteEvent"
        function r.view(client)
            if not r.byClient[client] then
                local inbox = signal()
                r.byClient[client] = {
                    OnClientEvent = inbox,
                    FireServer = function(_, ...)
                        if client.sent then
                            -- A replayed client (frames.luau): nobody listens.
                            table.insert(client.sent, (...))
                            return
                        end
                        local args = table.pack(...)
                        carry(client, r.Name, reliable, true, args, function()
                            if not client.left then
                                r.OnServerEvent.fire(client.player, table.unpack(args, 1, args.n))
                            end
                        end)
                    end,
                }
            end
            return r.byClient[client]
        end
        function r.FireClient(_, player, ...)
            local client = player.client
            local args = table.pack(...)
            carry(client, r.Name, reliable, false, args, function()
                if client.tape then
                    table.insert(client.tape, { at = clock, name = r.Name, args = args })
                end
                local from = os.clock()
                server.ran = from
                r.view(client).OnClientEvent.fire(table.unpack(args, 1, args.n))
                client.cost[r.Name] = (client.cost[r.Name] or 0) + os.clock() - from
            end)
        end
        function r.FireAllClients(self, ...)
            for _, client in server.clients do
                self:FireClient(client.player, ...)
            end
        end
        return r
    end

    local function instance(class)
        local o = if string.find(class, "RemoteEvent") then remote(class) else { ClassName = class }
        local children = {}
        function o.FindFirstChild(_, name)
            for _, c in children do
                if c.Name == name then
                    return c
                end
            end
            return nil
        end
        o.children = children
        return setmetatable({}, {
            __index = o,
            __newindex = function(self, k, v)
                if k == "Parent" then
                    table.insert(v.children, self)
                else
                    o[k] = v
                end
            end,
        })
    end

    local storage = attributes({ children = {} })
    storage:SetAttribute("LENS_DATA_SOURCE", "lumina")
    function storage.WaitForChild(_, name)
        return node("ReplicatedStorage/" .. name)
    end
    function storage.FindFirstChild(_, name)
        for _, c in storage.children do
            if c.Name == name then
                return c
            end
        end
        return nil
    end
    server.storage = storage

    local Players = { PlayerRemoving = server.removing }
    function Players.GetPlayers()
        local out = {}
        for _, c in server.clients do
            table.insert(out, c.player)
        end
        return out
    end
    local workspace = attributes({})
    workspace:SetAttribute("PlanetSeed", 7)
    local RunService = { Heartbeat = server.heartbeat }

    -- With `opts.cpu` a client's clock also moves while its code runs, times that factor.
    local function environment(services, name, cpu)
        return {
            game = {
                JobId = "6f1d2c1e-" .. tostring(opts.job or 1),
                GetService = function(_, n)
                    return assert(services[n], n)
                end,
            },
            workspace = workspace,
            task = task,
            os = {
                clock = function()
                    return clock + (if cpu then (os.clock() - server.ran) * cpu else 0)
                end,
            },
            warn = function(...)
                table.insert(server.warnings, name .. ": " .. table.concat({ ... }, " "))
            end,
            Instance = { new = instance },
            Enum = Enum,
        }
    end

    function server.start()
        local env = environment({
            HttpService = HttpService,
            Players = Players,
            RunService = RunService,
            ReplicatedStorage = storage,
        }, "server")
        realm(env)("ServerScriptService/Services/LensStreamRelay.service.server")
        local function beat()
            server.heartbeat.fire(FRAME)
            after(FRAME, beat)
        end
        after(FRAME, beat)
    end

    function server.join(userId, link, modules, wrap)
        local client =
            { link = link, bytes = {}, cost = {}, upAt = 0, downAt = 0, frameCost = 0, frames = 0 }
        client.player = attributes({ UserId = userId, Parent = Players, client = client })
        table.insert(server.clients, client)
        local seen = attributes({})
        seen.GetAttribute = storage.GetAttribute
        seen.GetAttributeChangedSignal = storage.GetAttributeChangedSignal
        function seen.WaitForChild(_, name)
            local folder = storage:FindFirstChild(name)
            if not folder then
                return node("ReplicatedStorage/" .. name)
            end
            return {
                WaitForChild = function(_, child)
                    return folder:FindFirstChild(child).view(client)
                end,
            }
        end
        client.lens = realm(
            environment({
                HttpService = HttpService,
                Players = { LocalPlayer = client.player },
                RunService = RunService,
                ReplicatedStorage = seen,
            }, "client " .. userId, opts.cpu),
            modules,
            wrap
        )
        client.Client = client.lens("LensStream/Client")
        client.world = client.lens("LensRenderer/StreamWorld").new()
        return client
    end

    function server.leave(client)
        client.left, client.player.Parent = true, nil
        table.remove(server.clients, table.find(server.clients, client))
        server.removing.fire(client.player)
    end
    return server
end

-- ── Players ─────────────────────────────────────────────────────────────────

local function idle()
    return { moveX = 0, moveZ = 0, ascend = 0, roll = 0, gear = 1, yaw = 0, pitch = 0, zoom = 0 }
end

-- Runs all clients for `seconds`; `control(client)` gives each one's input, `each` runs per frame.
local function playFrames(server, seconds, control, each)
    local stop = clock + seconds
    while clock < stop do
        advance(clock + FRAME)
        for _, client in server.clients do
            local keys, from = control(client) or idle(), os.clock()
            server.ran = from
            client.world:sendInput(keys, FRAME)
            client.world:frame()
            client.frameCost += os.clock() - from
            client.frames += 1
        end
        if each then
            each()
        end
    end
end

-- Presses keys at random like a player who never stands still for long.
local function bot(seed, foot)
    local keys, at, rate = idle(), 0, 0
    math.randomseed(seed)
    local random = seed
    local function roll(n)
        random = (random * 48271) % 2147483647
        return random % n + 1
    end
    return function()
        keys.jump, keys.interact, keys.zoom = false, false, 0
        if clock >= at then
            at = clock + 0.15 + roll(90) / 100
            local k = roll(if foot then 7 else 12)
            if k <= 2 then
                keys.moveZ = roll(3) - 2
            elseif k == 3 then
                keys.moveX = roll(3) - 2
            elseif k == 4 then
                keys.jump = true
            elseif k == 5 then
                keys.shiftLock = not keys.shiftLock
            elseif k == 6 then
                rate = (roll(3) - 2) * 0.02
            elseif k == 7 then
                keys.zoom = roll(5) - 3
            elseif k == 8 then
                keys.interact = true
            elseif k == 9 then
                keys.boost = not keys.boost
            elseif k == 10 then
                keys.ascend = roll(3) - 2
            elseif k == 11 then
                keys.gear = roll(4)
            else
                keys.roll = roll(3) - 2
                keys.rollSensitivity = roll(5)
            end
        end
        keys.yaw = rate
        return keys
    end
end
