-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/LensBands.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Parallel Luau host for the LensRenderer planet: one Actor per row band. The session stays
-- on the main thread (physics, streaming, meshing); each frame it publishes mesh changes
-- plus the view, the Actors render their rows at the same time, and the finished frame is
-- assembled here. Roblox desktop clients run Luau interpreted, so splitting the frame
-- across cores is what keeps the comic renderer at a playable frame rate.

local LensBands = {}

local log = (require(script.Parent.Parent:WaitForChild("Libs"):WaitForChild("ChannelLog")) :: any).scope(
    "LensBands"
)

-- A worker that has not answered for this long is treated as dead (caller falls back).
local STALL_SECONDS = 3

export type BandInfo = {
    frameId: number,
    renderMs: number, -- slowest band, wall time inside the worker
    geometryMs: number,
    resolveMs: number,
    triangles: number,
    fragments: number,
    latencyMs: number, -- from the view being taken to its picture being complete
}

-- How the device is coping with this many workers, from recent frames.
export type Load = {
    frames: number,
    -- Sum of all bands' render time / span from the first band starting to the last one
    -- finishing: how many bands actually ran at once (about the usable core count when
    -- oversubscribed).
    parallelism: number,
    -- That span / the slowest band. Near 1 when every band had its own core; far above 1
    -- when bands queued behind each other.
    queueing: number,
}

export type Pool = {
    count: number,
    width: number,
    height: number,
    isReady: () -> boolean,
    hasFailed: () -> boolean,
    -- Called with every frame the moment its last band is in, so it can still be drawn in the
    -- render step it was made for. Without it `tick` hands the frame out one step later.
    present: ((buffer, BandInfo) -> ())?,
    -- Returns the newest completed frame not presented yet (or nil) and dispatches the next one.
    tick: () -> (buffer?, BandInfo?),
    load: () -> Load,
    destroy: () -> (),
}

function LensBands.start(
    session: any,
    width: number,
    height: number,
    count: number,
    parent: Instance
): Pool?
    local template = script.Parent:FindFirstChild("LensBandWorker")
    if not template or not template:IsA("LocalScript") then
        log.warn("band_pool_unavailable", { reason = "LensBandWorker template missing" })
        return nil
    end
    local LensRenderer = require(script.Parent.Parent:WaitForChild("LensRenderer")) :: any
    if not LensRenderer.PlanetBands or not LensRenderer.PlanetBands.pack then
        log.warn("band_pool_unavailable", { reason = "LensRenderer.PlanetBands missing" })
        return nil
    end

    local folder = Instance.new("Folder")
    folder.Name = "LensBandActors"
    local done = Instance.new("BindableEvent")
    done.Name = "Done"
    done.Parent = folder

    local bands = LensRenderer.PlanetBands.split(height, count)
    local stride = width * 4
    local frame = buffer.create(stride * height)
    local actors: { Actor } = {}
    -- Bands are handed out costliest first (smoothed render time of recent frames), so the
    -- cheap ones fill the gaps at the end. Each band keeps its rows, so pixels stay the same.
    local order: { number } = {}
    local costMs: { number } = {}
    local function costlier(a: number, b: number): boolean
        if costMs[a] == costMs[b] then
            return a < b
        end
        return costMs[a] > costMs[b]
    end
    local readyCount = 0
    local failed = false
    local frameId = 0
    local inFlight = false
    local received = 0
    local sentAt = 0
    local completed: BandInfo? = nil
    local sumMs = 0
    local firstStart, lastFinish = math.huge, -math.huge
    local measured: Load = { frames = 0, parallelism = 0, queueing = 0 }
    local pendingInfo: BandInfo = {
        frameId = 0,
        renderMs = 0,
        geometryMs = 0,
        resolveMs = 0,
        triangles = 0,
        fragments = 0,
        latencyMs = 0,
    }
    local pool: Pool

    done.Event:Connect(
        function(
            kind: string,
            index: number,
            id: number?,
            rows: buffer?,
            ms: number?,
            geometryMs: number?,
            resolveMs: number?,
            triangles: number?,
            fragments: number?,
            startedAt: number?,
            finishedAt: number?
        )
            if kind == "ready" then
                readyCount += 1
                if readyCount == #actors then
                    log.emit("render", "band_pool_ready", {
                        width = width,
                        height = height,
                        band_threads = #actors,
                    })
                end
                return
            end
            if kind ~= "band" or id ~= frameId or not rows then
                return
            end
            local band = bands[index]
            buffer.copy(frame, band.y0 * stride, rows)
            pendingInfo.renderMs = math.max(pendingInfo.renderMs, ms or 0)
            sumMs += ms or 0
            costMs[index] += ((ms or 0) - costMs[index]) * 0.2
            if startedAt and finishedAt then
                firstStart = math.min(firstStart, startedAt)
                lastFinish = math.max(lastFinish, finishedAt)
            end
            pendingInfo.geometryMs = math.max(pendingInfo.geometryMs, geometryMs or 0)
            pendingInfo.resolveMs = math.max(pendingInfo.resolveMs, resolveMs or 0)
            pendingInfo.triangles += triangles or 0
            pendingInfo.fragments += fragments or 0
            received += 1
            if received == #actors then
                pendingInfo.latencyMs = (os.clock() - sentAt) * 1000
                local info = table.clone(pendingInfo)
                inFlight = false
                local wallMs = (lastFinish - firstStart) * 1000
                if wallMs > 0 and pendingInfo.renderMs > 0 then
                    local k = if measured.frames == 0 then 1 else 0.1
                    measured.parallelism += (sumMs / wallMs - measured.parallelism) * k
                    measured.queueing += (wallMs / pendingInfo.renderMs - measured.queueing) * k
                    measured.frames += 1
                end
                if pool.present then
                    pool.present(frame, info)
                else
                    completed = info
                end
            end
        end
    )

    for i, band in bands do
        local actor = Instance.new("Actor")
        actor.Name = `LensBand{i}`
        actor:SetAttribute("Index", i)
        actor:SetAttribute("Width", width)
        actor:SetAttribute("Height", height)
        actor:SetAttribute("Y0", band.y0)
        actor:SetAttribute("Y1", band.y1)
        local worker = template:Clone()
        worker.Parent = actor
        actor.Parent = folder
        table.insert(actors, actor)
        order[i] = i
        costMs[i] = 0
    end
    -- Pools track what their own workers hold, so a new-resolution pool can warm up while
    -- the current one keeps presenting (older sessions only support one pool at a time).
    local state = if session.bandFrameFor then { published = {}, publishedFar = {} } else nil
    if not state then
        session:resetBands()
    end
    folder.Parent = parent

    pool = {
        count = count,
        width = width,
        height = height,
        isReady = function()
            return readyCount >= #actors and not failed
        end,
        hasFailed = function()
            return failed
        end,
        tick = function()
            local out, info = nil, nil
            if completed then
                out, info = frame, completed
                completed = nil
            end
            if not inFlight then
                frameId += 1
                local update, view
                if state then
                    update, view = session:bandFrameFor(state, width, height)
                else
                    update, view = session:bandFrame()
                end
                received = 0
                sumMs = 0
                firstStart, lastFinish = math.huge, -math.huge
                pendingInfo = {
                    frameId = frameId,
                    renderMs = 0,
                    geometryMs = 0,
                    resolveMs = 0,
                    triangles = 0,
                    fragments = 0,
                    latencyMs = 0,
                }
                inFlight = true
                sentAt = os.clock()
                -- One packed buffer per frame: actor messages copy tables value by value for
                -- every recipient, but a buffer in one block.
                local packet = LensRenderer.PlanetBands.pack({ u = update, v = view })
                table.sort(order, costlier)
                for _, i in order do
                    actors[i]:SendMessage("frame", frameId, packet)
                end
            elseif os.clock() - sentAt > STALL_SECONDS then
                if not failed then
                    log.warn("band_pool_stalled", {
                        width = width,
                        height = height,
                        frame_id = frameId,
                        received = received,
                        band_threads = #actors,
                        stall_s = STALL_SECONDS,
                    })
                end
                failed = true
            end
            return out, info
        end,
        load = function()
            return table.clone(measured)
        end,
        destroy = function()
            folder:Destroy()
        end,
    }
    return pool
end

return LensBands
