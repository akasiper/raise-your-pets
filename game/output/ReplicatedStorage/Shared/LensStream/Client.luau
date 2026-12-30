-- Compiled from Luau: ReplicatedStorage/Shared/LensStream/Client.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Client side of the Lens stream: hands input to Prediction, feeds it Lumina's answers, and keeps
-- what the Lens Renderer draws: this player's predicted view, the other players (Peers), terrain,
-- meshes, props, light and particles. It computes nothing about the world itself.

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Clock = require(script.Parent.Clock)
local Frame = require(script.Parent.Frame)
local Fx = require(script.Parent.Fx)
local LensStream = require(script.Parent)
local Peers = require(script.Parent.Peers)
local Prediction = require(script.Parent.Prediction)
local Sim = require(script.Parent.Sim)
local TerrainDecode = require(script.Parent.TerrainDecode)
local TerrainIntake = require(script.Parent.TerrainIntake)
local Wire = require(script.Parent.Wire)

local Client = {}

export type Terrain = {
    chunks: { [string]: any }, -- "cx_cy_cz" -> decoded chunk mesh
    far: any?,
    rev: number,
    blockSize: number,
    radius: number,
    wantedList: { any }?,
    farMode: boolean,
    complete: number,
    changes: number, -- counts what may change which wanted chunks are here
}

local BALL = 3
-- Ticks of props and particles kept, by tick % size, in tables that are reused.
local POSES, SPECKS = 64, 32

local terrain: Terrain = {
    chunks = {},
    far = nil,
    rev = 0,
    blockSize = 2,
    radius = 0,
    farMode = false,
    complete = 0,
    changes = 0,
}
local prediction = Prediction.new()
local peers = Peers.new()
local clock = Clock.new()
local intake = TerrainIntake.new()
local meshes: { [number]: Fx.MeshDef } = {}
local props: { [number]: Fx.PropDef } = {}
local particleDefs: { [number]: any } = {}
local poses: { [number]: any } = {}
local specks: { any } = {}
local lights: { [number]: { { tick: number, version: number, light: { number } } } } = {}
local snapshot = Sim.snapshot()
local state = buffer.create(Sim.STATE_MAX)
local newestTick: number? = nil
local inputRemote: UnreliableRemoteEvent? = nil
local settingsRemote: RemoteEvent? = nil
local terraformRemote: RemoteEvent? = nil
local meshRemote: RemoteEvent? = nil
local started = false
-- This player's terraforms Lumina's meshes do not show yet, oldest first, and Lumina's own version of
-- every chunk they changed on this screen (LensPredict.Dent).
local strokes: { { id: number, at: number, stroke: any } } = {}
local originals: { [string]: any } = {}
local lastView: any, lastTick: number? = nil, nil
local lastAt: number? = nil

Client.prediction = prediction
Client.peers = peers
Client.terrain = terrain
Client.meshes = meshes
Client.props = props

local function plain(low: number): number
    return if newestTick then Wire.nearTick(low, newestTick) else low
end

local function onPose(low: number, prop: number, x: number, y: number, z: number, rot: CFrame)
    local ring = poses[prop]
    if not ring then
        ring = table.create(POSES)
        for i = 1, POSES do
            ring[i] = { tick = -1, pos = Vector3.zero, rot = CFrame.identity }
        end
        poses[prop] = ring
    end
    local tick = plain(low)
    local slot = ring[tick % POSES + 1]
    slot.tick, slot.pos, slot.rot = tick, Vector3.new(x, y, z), rot
end

local function poseAt(prop: number, tick: number): any
    local ring = poses[prop]
    local slot = ring and ring[tick % POSES + 1]
    return if slot and slot.tick == tick then slot else nil
end

local function onSnapshot(b: buffer, o: number, now: number)
    local s = snapshot
    Sim.readSnapshot(b, o, s, newestTick or buffer.readu32(b, o + 2), state)
    if not newestTick or s.serverTick > newestTick then
        newestTick = s.serverTick
    end
    s.ball, s.ballBefore = nil, nil
    if s.count > 0 then
        Clock.arrive(clock, s.tick, now)
        local at, before = poseAt(BALL, s.tick), poseAt(BALL, s.tick - 1)
        if at and before then
            s.ball, s.ballBefore = at.pos, before.pos
        end
    end
    Prediction.receive(prediction, s, now)
end

-- Lumina's mesh of a chunk, with the strokes it does not show yet.
local function show(key: string, mesh: any)
    if not terrain.chunks[key] then
        terrain.changes += 1
    end
    local out = mesh
    for _, s in strokes do
        out = Prediction.dent(out, s.stroke)
    end
    terrain.chunks[key] = out
    originals[key] = if out ~= mesh then mesh else nil
end

-- Lumina's meshes show every stroke up to `id` now, or it refused them.
local function settle(id: number)
    local before = #strokes
    while strokes[1] and strokes[1].id <= id do
        table.remove(strokes, 1)
    end
    if #strokes < before then
        for key, mesh in table.clone(originals) do
            show(key, mesh)
        end
    end
end

-- The same once all terrain that has arrived is decoded: until then the old ground would show again.
local function settleWhenRead(id: number)
    if not TerrainIntake.mark(intake, id) then
        settle(id)
    end
end

local function onTerrain(kind: number, b: buffer, at: number, blockSize: number)
    if kind == 0x41 then
        local chunk = TerrainDecode.chunk(b, at, blockSize)
        show(chunk.key, chunk)
    elseif kind == 0x42 then
        terrain.far = TerrainDecode.far(b, at)
    elseif kind == 0x43 then
        local set = TerrainDecode.wanted(b, at)
        local wanted = {}
        for _, c in set.coords do
            wanted[`{c.cx}_{c.cy}_{c.cz}`] = true
        end
        terrain.wantedList = set.coords
        terrain.farMode, terrain.complete = set.far, set.complete
        for key in terrain.chunks do
            if not wanted[key] then
                terrain.chunks[key], originals[key] = nil, nil
            end
        end
        terrain.changes += 1
    end
end

local function onRecord(kind: number, b: buffer, at: number, header: any)
    terrain.rev, terrain.blockSize, terrain.radius = header.rev, header.blockSize, header.radius
    onTerrain(kind, b, at, header.blockSize)
end

-- Tells the server that a batch is read: it sends the next ones as fast as this client takes them.
local function onBatchRead(stroke: number?)
    if stroke then
        settle(stroke)
    end
    if meshRemote then
        meshRemote:FireServer()
    end
end

-- Decodes the terrain that waits, as much as fits into a frame.
local function readTerrain()
    local ok, err = pcall(TerrainIntake.read, intake, false, onRecord, onBatchRead)
    if not ok then
        warn("LensStream terrain:", err)
    end
end

local function onLight(low: number, id: number, version: number, light: { number })
    local list = lights[id]
    if not list then
        list = {}
        lights[id] = list
    end
    table.insert(list, { tick = plain(low), version = version, light = light })
    if #list > 8 then
        table.remove(list, 1)
    end
end

-- Snapshots wait until the rest of their frame is read: the ball's poses come behind them.
local waiting: { number } = {}
local arrived = 0

local function onMessage(id: number, b: buffer, o: number, stop: number)
    if id == 0x71 then
        table.insert(waiting, o)
    elseif id == 0x72 then
        -- Kept: a full packet may put it one packet ahead of its snapshot.
        buffer.copy(state, 0, b, o, stop - o)
    elseif id == 0x63 then
        Fx.poses(b, o, onPose)
    elseif id == 0x60 then
        local tick = plain(buffer.readu32(b, o + 2))
        local i = tick % SPECKS + 1
        specks[i] = Fx.particles(b, o, particleDefs, specks[i])
        specks[i].tick = tick
        specks[i].at = arrived
    elseif id == 0x40 then
        TerrainIntake.add(intake, b, o)
    elseif id == 0x62 then
        local def = Fx.meshDef(b, o)
        meshes[def.id] = def
    elseif id == 0x65 then
        for prop, def in Fx.propDefs(b, o) do
            props[prop] = def
        end
    elseif id == 0x66 then
        particleDefs = Fx.particleDefs(b, o)
    elseif id == 0x64 then
        local tick = buffer.readu32(b, o + 2)
        Fx.light(b, o, function(prop, version, light)
            onLight(tick, prop, version, light)
        end)
    end
end

local function read(f: Frame.View)
    Frame.each(f, onMessage)
    for _, o in waiting do
        onSnapshot(f.b, o, arrived)
    end
end

-- A frame on either remote: which one only says whether it may get lost. `stroke`: this player's
-- newest terraform the meshes in it include.
local function onFrame(b: any, stroke: any)
    if typeof(b) ~= "buffer" then
        return
    end
    local f = Frame.decode(b)
    if not f then
        return
    end
    arrived = os.clock()
    table.clear(waiting)
    local ok, err = pcall(read, f)
    if not ok then
        warn("LensStream frame:", err)
    end
    if type(stroke) == "number" then
        settleWhenRead(stroke)
    end
end

local function onPeers(b: any)
    if typeof(b) == "buffer" then
        local own = Players.LocalPlayer:GetAttribute(Peers.SLOT)
        local ok, err = pcall(Peers.receive, peers, b, own, os.clock())
        if not ok then
            warn("LensStream peers:", err)
        end
    end
end

local function onEdits(b: any, replace: any, settled: any)
    local cells = nil
    if typeof(b) == "buffer" then
        cells = TerrainDecode.edits(b, 0).cells
    end
    Prediction.edited(prediction, cells, replace == true, settled)
    if type(settled) == "number" then
        settleWhenRead(settled)
    end
end

-- Whether the attribute has to be read again: every read copies a long text.
local worldStale = true
local worldText: string? = nil
local worldInfo: any = nil
local shaped = ""

-- The planet's shape: everything in its settings but the renderer's own part.
local function shapeOf(settings: { [string]: any }): string
    local names = {}
    for name, v in settings do
        if type(v) ~= "table" then
            table.insert(names, `{name}={v}`)
        end
    end
    table.sort(names)
    return table.concat(names, " ")
end

-- Lumina's planet `settings` reply for the streamed world (settings, presets, spawn, ship).
function Client.world(): any
    if not worldStale then
        return worldInfo
    end
    local text = ReplicatedStorage:GetAttribute(LensStream.WORLD)
    if type(text) == "string" and text ~= worldText then
        local ok, decoded = pcall(HttpService.JSONDecode, HttpService, text)
        if ok then
            worldText, worldInfo = text, decoded
            local shape = if decoded.settings then shapeOf(decoded.settings) else shaped
            if shape ~= shaped then
                shaped = shape
                Prediction.setWorld(prediction, decoded.settings)
            end
        end
    end
    -- Nothing tells of changes before `start`; a text that did not decode is tried again.
    worldStale = not started or text ~= worldText
    return worldInfo
end

function Client.start()
    if started then
        return
    end
    started = true
    ReplicatedStorage:GetAttributeChangedSignal(LensStream.WORLD):Connect(function()
        worldStale = true
    end)
    local folder = ReplicatedStorage:WaitForChild(LensStream.REMOTES)
    inputRemote = folder:WaitForChild(LensStream.INPUT) :: UnreliableRemoteEvent
    settingsRemote = folder:WaitForChild(LensStream.SETTINGS) :: RemoteEvent
    terraformRemote = folder:WaitForChild(LensStream.TERRAFORM) :: RemoteEvent
    folder:WaitForChild(LensStream.SNAPSHOT).OnClientEvent:Connect(onFrame)
    meshRemote = folder:WaitForChild(LensStream.MESH) :: RemoteEvent
    meshRemote.OnClientEvent:Connect(onFrame)
    folder:WaitForChild(LensStream.PEERS).OnClientEvent:Connect(onPeers)
    folder:WaitForChild(LensStream.EDITS).OnClientEvent:Connect(onEdits)
end

local function fire(b: buffer)
    if inputRemote then
        inputRemote:FireServer(b)
    end
end

-- Once per rendered frame: takes the controls (LensRenderer `Input` shape with absolute look),
-- runs the ticks that are due and returns the view to draw and the tick effects are shown at.
function Client.update(raw: { [string]: any }): (any, number?)
    local now = os.clock()
    local dt = if lastAt then math.max(now - lastAt, 0) else 0
    lastAt = now
    Client.world()
    if strokes[1] and now - strokes[1].at > Prediction.DIG_TIMEOUT then
        settle(strokes[1].id)
    end
    Prediction.input(prediction, raw)
    Prediction.advance(prediction, now, dt, fire)
    lastView, lastTick = Prediction.frame(prediction, dt), Clock.at(clock, now)
    readTerrain()
    return lastView, lastTick
end

-- What `update` last returned.
function Client.view(): (any, number?)
    return lastView, lastTick
end

-- Calls `visit(slot, pose, parkedShip?)` for every other player to draw (LensStream.Peers).
function Client.eachPeer(visit: (number, any, any) -> ())
    Peers.each(peers, os.clock(), visit)
end

-- True while the connection is lost and the controls are locked.
function Client.stalled(): boolean
    return prediction.locked
end

-- True when the player should be told so: not for a moment after a long frame of their own.
function Client.lost(): boolean
    return Prediction.lost(prediction, os.clock())
end

-- Asks the server to change the shared planet's settings (Lumina clamps them).
function Client.sendSettings(patch: { [string]: any })
    if settingsRemote then
        settingsRemote:FireServer(patch)
    end
end

-- Terraform at the first terrain hit of the ray (Lumina ray-marches its density field; the
-- predictor stands on the change and the meshes show a guess of it at once, until Lumina's come).
function Client.terraform(add: boolean, brush: number, origin: Vector3, dir: Vector3)
    if terraformRemote and not prediction.locked then
        local now = os.clock()
        local id, stroke = Prediction.dig(prediction, add, brush, origin, dir, now)
        if id then
            table.insert(strokes, { id = id, at = now, stroke = stroke })
            for key, mesh in terrain.chunks do
                local out = Prediction.dent(mesh, stroke)
                if out ~= mesh then
                    originals[key] = originals[key] or mesh
                    terrain.chunks[key] = out
                end
            end
        end
        terraformRemote:FireServer(
            add,
            brush,
            { origin.X, origin.Y, origin.Z, dir.X, dir.Y, dir.Z },
            id
        )
    end
end

-- A world prop (cube, ball) at tick `t`, between the two ticks around it.
function Client.propAt(prop: number, t: number): (Vector3?, CFrame?)
    local ring = poses[prop]
    if not ring then
        return nil, nil
    end
    local floor = t // 1
    local a, b = poseAt(prop, floor), poseAt(prop, floor + 1)
    if a and b then
        return a.pos:Lerp(b.pos, t - floor), a.rot:Lerp(b.rot, t - floor)
    end
    -- Nothing there: the closest tick held.
    local best = nil
    for _, slot in ring do
        if slot.tick >= 0 and (not best or math.abs(slot.tick - t) < math.abs(best.tick - t)) then
            best = slot
        end
    end
    if best then
        return best.pos, best.rot
    end
    return nil, nil
end

-- Newest per-vertex light for a prop at tick `t`.
function Client.lightAt(id: number, t: number): (number?, { number }?)
    local list = lights[id]
    if not list or #list == 0 then
        return nil, nil
    end
    local pick = list[1]
    for _, e in list do
        if e.tick <= t then
            pick = e
        end
    end
    return pick.version, pick.light
end

-- Newest particle step at or before tick `t`; none when it is older than 150 ms (Lumina sends one
-- every tick while there are particles).
function Client.particlesAt(t: number): Fx.Particles?
    local pick = nil
    for _, p in specks do
        if p.tick <= t and t - p.tick < 5 and (not pick or p.tick > pick.tick) then
            pick = p
        end
    end
    return pick
end

return Client
