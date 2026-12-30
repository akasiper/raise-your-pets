-- Compiled from Luau: ServerScriptService/Services/LensStreamRelay.service.server.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- LensStreamRelay: the Roblox server side of the Lens stream (Lumina
-- WebAssembly/Rust/docs/wire-v2.md). Clients cannot use HTTP, so this service collects every
-- player's inputs, sends ONE frame for all players (0x70 SIM_INPUTS) and
-- forwards Lumina's reply: every server frame over the stream socket (`/api/lumina/stream/ws`,
-- Studio only: Roblox offers HttpService:CreateWebStreamClient there) or, as the fallback, one
-- `POST /api/lumina/stream/tick` per TICK_INTERVAL. What Lumina packed for a player is forwarded
-- as it came. Terrain has POSTs of its own (0x08 planet sub-requests only).
--
-- It also predicts every player from the same inputs (LensPredict) so that the other players see
-- an action before Lumina has answered, and see it taken back when Lumina decided otherwise
-- (LensStream.Peers). Lumina's state replaces the guess whenever they differ.
--
-- Runs only while ReplicatedStorage.LENS_DATA_SOURCE == "lumina", and only when Lumina speaks the
-- same wire layout (LensStream.SCHEMA_HASH).

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local LensStream = require(Shared:WaitForChild("LensStream"))
local Frame = require(Shared.LensStream:WaitForChild("Frame"))
local Peers = require(Shared.LensStream:WaitForChild("Peers"))
local Sim = require(Shared.LensStream:WaitForChild("Sim"))
local TerrainDecode = require(Shared.LensStream:WaitForChild("TerrainDecode"))
local Wire = require(Shared.LensStream:WaitForChild("Wire"))
local Field = require(Shared:WaitForChild("LensPredict"):WaitForChild("Field"))
local Predictor = require(Shared.LensPredict:WaitForChild("Predictor"))
local Epi = require(Shared:WaitForChild("Partner"):WaitForChild("Epi"))
local ExperienceHosts = require(Shared:WaitForChild("Constants"):WaitForChild("ExperienceHosts"))

local TICK_URL = ExperienceHosts.luminaBase() .. "/api/lumina/stream/tick"
local CONTRACT_URL = ExperienceHosts.luminaBase() .. "/api/lumina/stream/contract"
local WS_URL = ExperienceHosts.luminaWsBase() .. "/api/lumina/stream/ws"
-- Stream socket: frames in flight at most, a reply older than this means the socket is stuck,
-- and a failed socket is retried this often (the POST path runs meanwhile).
local WS_IN_FLIGHT = 4
local WS_STALL = 2.0
-- A frame of inputs alone is answered at once. Waiting much longer for it than this would let
-- Lumina and the clients give up (after about 1 s) before the POST path takes over.
local WS_SILENCE = 0.5
-- A pause of this server itself is no silence of the socket: replies may be waiting to be read.
local WS_PAUSE = 0.2
local WS_RETRY = 30

-- HttpService allows 500 requests/min per server: one tick POST per 150 ms is 400/min.
local TICK_INTERVAL = 0.15
-- An early POST (controls changed) still waits this long after the previous one started. A
-- terraform waits for nothing but the POST under way.
local EARLY_GAP = 0.1
local BACKOFF_INTERVAL = 0.3
local BACKOFF_SECONDS = 5
-- Every request comes out of a bucket that refills at this rate, so no minute sees more than 480.
-- Early POSTs leave a reserve: the regular ones never have to wait for the bucket.
local REQUESTS_PER_SECOND, REQUESTS_SAVED = 7.8, 12
local EARLY_RESERVE, TERRAFORM_RESERVE, TERRAIN_RESERVE = 4, 2, 2
-- After a refusal Lumina is asked again this often (an update may be on its way).
local CONTRACT_RETRY = 15
-- Terrain has POSTs of its own beside the ticks, one at a time for everyone who misses some, so no
-- input or snapshot waits for it. A player who misses more than one answer brought asks again at
-- once, any other after TERRAIN_EVERY. They take at most this share of the requests: so many saved
-- up, refilled at this rate (always full while the ticks use the socket).
local TERRAIN_EVERY, TERRAIN_EVERY_SOCKET = 1.0, 0.3
local TERRAIN_SAVED, TERRAIN_PER_SECOND = 12, 0.9
local TERRAIN_PLAYERS = 16
-- One answer at most, shared by its players: Lumina's load balancer carries 1.25 MB/s, and the
-- answers to the ticks come through the same pipe.
local TERRAIN_BYTES = 262140 -- the most the wire can ask for
local TERRAIN_RETRY = 2
-- A client confirms every batch it has read. This many may be on their way to it, and their size
-- follows the connection: a batch should take MESH_AIM seconds longer than the fastest one did. The
-- first ones are small, so the ground at the feet does not wait for the rest.
local MESH_UNREAD = 2
local MESH_AIM = 0.3
local MESH_FIRST_BYTES, MESH_MIN_BYTES = 24000, 8000
local MESH_LOST = 10
local FAR_EVERY = 10.0
-- After a terraform the edited cells are fetched, at most this often.
local EDITS_EVERY = 0.4
-- Ticks of input kept per player: one INPUT_BLOCK, and as long as Lumina's stall threshold.
local INPUT_RING = 32
-- Without a word from Lumina for this long the guesses for other players stop too.
local PREDICT_SILENCE = 1

if ReplicatedStorage:GetAttribute(LensStream.FLAG) == nil then
    ReplicatedStorage:SetAttribute(LensStream.FLAG, LensStream.DEFAULT)
end

local folder = ReplicatedStorage:FindFirstChild(LensStream.REMOTES) or Instance.new("Folder")
folder.Name = LensStream.REMOTES
local function remote(name: string, class: string): any
    local r = folder:FindFirstChild(name) or Instance.new(class)
    r.Name = name
    r.Parent = folder
    return r
end
local inputRemote: UnreliableRemoteEvent = remote(LensStream.INPUT, "UnreliableRemoteEvent")
local snapshotRemote: UnreliableRemoteEvent = remote(LensStream.SNAPSHOT, "UnreliableRemoteEvent")
local peersRemote: UnreliableRemoteEvent = remote(LensStream.PEERS, "UnreliableRemoteEvent")
local meshRemote: RemoteEvent = remote(LensStream.MESH, "RemoteEvent")
local editsRemote: RemoteEvent = remote(LensStream.EDITS, "RemoteEvent")
local settingsRemote: RemoteEvent = remote(LensStream.SETTINGS, "RemoteEvent")
local terraformRemote: RemoteEvent = remote(LensStream.TERRAFORM, "RemoteEvent")
folder.Parent = ReplicatedStorage

-- This Roblox server's id on the wire: two FNV-1a hashes of its JobId.
local function hash32(text: string, seed: number): number
    local h = seed
    for i = 1, #text do
        h = bit32.bxor(h, string.byte(text, i))
        -- h * 16777619 mod 2^32, split so it stays exact.
        h = (h % 256 * 16777216 + h * 403) % 4294967296
    end
    return h
end
local RELAY_LO, RELAY_HI = hash32(game.JobId, 2166136261), hash32(game.JobId, 3421674724)

-- Planet settings this server streams (Lumina clamps them); everyone shares one planet.
local settings: { [string]: any } = {}
local settingsDirty = true
local worldHandle: number? = nil
local chunkCell = 16
-- The ground the guesses stand on, and every edited cell Lumina reported for it.
local field: any = nil
local fieldShape = ""
local allEdits: { number } = {}
local editsRev = 0
local editsDirty = false
local nextEdits = 0
-- A terraform's answer got lost: Lumina may have changed the ground without its meshes coming here.
local meshesMissed = false
type Terraform = { player: Player, id: number?, add: boolean, brush: number, ray: { number } }
local terraforms: { Terraform } = {}
local MAX_TERRAFORMS = 8

type PlayerState = {
    slot: number,
    -- Inputs by tick % INPUT_RING, the newest tick and the newest one given to Lumina.
    inputs: { Sim.Input },
    newest: number,
    sent: number,
    resync: boolean,
    snapSeq: number,
    meshSeq: number,
    have: { [string]: { number } },
    nextTerrain: number,
    nextFar: number,
    behind: boolean, -- misses more terrain than the last answer brought
    meshBytes: number,
    meshTrip: number, -- the shortest time until a batch was confirmed
    unread: { { at: number, bytes: number } }, -- batches the client has not confirmed
    pos: Vector3?,
    look: Vector3?,
    -- The guess for this player.
    p: any,
    snapshot: any,
    state: buffer, -- Lumina's last 0x72 for this player
    started: boolean,
    epoch: number,
    serverTick: number,
    heardAt: number,
    settled: number?, -- newest own terraform the next edits message covers
    hasEdits: boolean,
    -- What the other players were last told.
    entry: any,
    toldAt: number,
    toldShipAt: number,
    told: { [string]: any },
    news: boolean, -- the guess moved since the others were told
}

local states: { [Player]: PlayerState } = {}
local slots: { [number]: boolean } = {}
local leaving: { number } = {}
local inputChanged = false

local function stateFor(p: Player): PlayerState
    local s = states[p]
    if not s then
        local slot = 1
        while slots[slot] do
            slot += 1
        end
        slots[slot] = true
        p:SetAttribute(Peers.SLOT, slot)
        local inputs = table.create(INPUT_RING)
        for i = 1, INPUT_RING do
            inputs[i] = Sim.input()
            inputs[i].tick = -1
        end
        s = {
            slot = slot,
            inputs = inputs,
            newest = -1,
            sent = -1,
            resync = true,
            snapSeq = 0,
            meshSeq = 0,
            have = {},
            nextTerrain = 0,
            nextFar = 0,
            behind = true,
            meshBytes = MESH_FIRST_BYTES,
            meshTrip = math.huge,
            unread = {},
            pos = nil,
            look = nil,
            p = nil,
            snapshot = Sim.snapshot(),
            state = buffer.create(Sim.STATE_MAX),
            started = false,
            epoch = -1,
            serverTick = -1,
            heardAt = 0,
            settled = nil,
            hasEdits = false,
            entry = { slot = slot, tick = 0, view = Predictor.newPose(), withShip = false },
            toldAt = 0,
            toldShipAt = 0,
            told = {},
            news = false,
        }
        states[p] = s
    end
    return s
end

-- ── Inputs ──────────────────────────────────────────────────────────────────

local CONTROLS = { "moveX", "moveZ", "ascend", "roll", "rollSens", "gear", "boost", "shiftLock" }
local reading = Sim.input()
local readingFor: PlayerState? = nil
local readingAt = 0

-- One input of a client packet. Packets repeat inputs against loss: known ticks are skipped.
local function onInput(i: Sim.Input)
    local s = readingFor :: PlayerState
    local tick = i.tick
    if tick <= s.newest then
        return
    end
    -- Lumina refuses stamps from the future; so does the guess.
    if s.serverTick >= 0 and tick > s.serverTick + (readingAt - s.heardAt) * 30 + 30 then
        return
    end
    local before = s.inputs[s.newest % INPUT_RING + 1]
    -- Changed controls or a press send the next tick POST without waiting.
    if i.jump or i.interact then
        inputChanged = true
    else
        for _, k in CONTROLS do
            if (i :: any)[k] ~= (before :: any)[k] then
                inputChanged = true
                break
            end
        end
    end
    Sim.copyInput(i, s.inputs[tick % INPUT_RING + 1])
    s.newest = tick
    if s.started and readingAt - s.heardAt < PREDICT_SILENCE then
        Predictor.step(s.p, tick, i)
        s.news = true
    end
end

inputRemote.OnServerEvent:Connect(function(player: Player, b: any)
    if
        not LensStream.useLumina()
        or typeof(b) ~= "buffer"
        or buffer.len(b) < 3
        or buffer.len(b) > 2 + Sim.BLOCK_MAX
        or buffer.readu8(b, 0) ~= 0x73
        or buffer.readu8(b, 1) ~= Wire.VERSION
    then
        return
    end
    local s = stateFor(player)
    readingFor, readingAt = s, os.clock()
    -- A broken packet from a client is dropped at the first bad field.
    pcall(Sim.readBlock, b, 2, reading, onInput, if s.serverTick >= 0 then s.serverTick else nil)
end)

settingsRemote.OnServerEvent:Connect(function(_player: Player, patch: any)
    if not LensStream.useLumina() or type(patch) ~= "table" then
        return
    end
    for key, v in patch do
        if type(key) == "string" and (type(v) == "number" or type(v) == "boolean") then
            settings[key] = v
        elseif key == "renderer" and type(v) == "table" then
            local r = table.clone(settings.renderer or {})
            for k, x in v do
                if type(k) == "string" and (type(x) == "number" or type(x) == "boolean") then
                    r[k] = x
                end
            end
            settings.renderer = r
        end
    end
    settingsDirty = true
end)

terraformRemote.OnServerEvent:Connect(
    function(player: Player, add: any, brush: any, ray: any, id: any)
        if
            not LensStream.useLumina()
            or type(add) ~= "boolean"
            or type(brush) ~= "number"
            or type(ray) ~= "table"
            or #terraforms >= MAX_TERRAFORMS
        then
            return
        end
        local r = table.create(6)
        for i = 1, 6 do
            local v = ray[i]
            if type(v) ~= "number" or v ~= v then
                return
            end
            r[i] = v
        end
        table.insert(terraforms, {
            player = player,
            id = if type(id) == "number" then id else nil,
            add = add,
            brush = math.clamp(brush, 0.5, 8),
            ray = r,
        })
    end
)

meshRemote.OnServerEvent:Connect(function(player: Player)
    local s = states[player]
    local batch = s and table.remove(s.unread, 1)
    if s and batch then
        local took = os.clock() - batch.at
        s.meshTrip = math.min(s.meshTrip, took)
        local fits = batch.bytes * MESH_AIM // math.max(took - s.meshTrip, 0.001)
        -- A small batch says little about a fast connection, so it never lowers the size.
        if fits > s.meshBytes or took - s.meshTrip > MESH_AIM then
            s.meshBytes = math.clamp(fits, MESH_MIN_BYTES, math.min(s.meshBytes * 2, TERRAIN_BYTES))
        end
    end
end)

Players.PlayerRemoving:Connect(function(player: Player)
    local s = states[player]
    if s then
        states[player] = nil
        slots[s.slot] = nil
        table.insert(leaving, player.UserId)
    end
end)

-- ── Terrain ─────────────────────────────────────────────────────────────────

local function worldRef(): { [string]: any }
    if settings.seed == nil then
        settings.seed = workspace:GetAttribute("PlanetSeed")
    end
    return Epi.stamp({ world = game.JobId, settings = settings })
end

-- The `rev` that last changed a chunk: a batch meshed before it may arrive after it.
local changedRev: { [string]: number } = {}

-- These chunks changed with `rev`: whoever holds one streams it again.
local function invalidate(touched: { { number } }, rev: number)
    for _, c in touched do
        local key = `{c[1]}_{c[2]}_{c[3]}`
        changedRev[key] = rev
        for _, s in states do
            if s.have[key] then
                s.have[key] = nil
                s.nextTerrain = 0
            end
        end
    end
end

-- True when a chunk in the batch was terraformed after the batch was made.
local function outdated(b: buffer, o: number): boolean
    local rev, old = buffer.readu32(b, o + 5), false
    TerrainDecode.records(b, o, function(kind, at)
        if kind == 0x41 then
            local cx, cy, cz = TerrainDecode.chunkId(b, at)
            old = old or (changedRev[`{cx}_{cy}_{cz}`] or 0) > rev
        end
    end)
    return old
end

-- Tracks which chunks a player holds from the terrain batch it is about to receive.
local function trackTerrain(s: PlayerState, b: buffer, o: number)
    local set = false
    local header = TerrainDecode.records(b, o, function(kind, at)
        if kind == 0x41 then
            local cx, cy, cz, lod = TerrainDecode.chunkId(b, at)
            s.have[`{cx}_{cy}_{cz}`] = { cx, cy, cz, lod }
        elseif kind == 0x43 then
            set = true
            local wanted = {}
            for _, c in TerrainDecode.wanted(b, at).coords do
                wanted[`{c.cx}_{c.cy}_{c.cz}`] = true
            end
            for key in s.have do
                if not wanted[key] then
                    s.have[key] = nil
                end
            end
        end
    end)
    if set then
        s.behind = header.more
    end
end

-- One of Lumina's terrain batches for one player. `stroke`: their newest terraform it includes.
local function giveTerrain(
    player: Player,
    s: PlayerState,
    b: buffer,
    at: number,
    stop: number,
    stroke: number?
)
    trackTerrain(s, b, at)
    table.insert(s.unread, { at = os.clock(), bytes = stop - at })
    s.meshSeq += 1
    local frame = Frame.writer(Frame.HEADER + 6 + stop - at)
    Frame.begin(frame, s.meshSeq, 0)
    Frame.add(frame, b, at, stop - at)
    meshRemote:FireClient(player, Wire.slice(frame.b, 0, Frame.finish(frame)), stroke)
end

-- A terraform's answer: the touched chunks and their new full-detail meshes. Whoever sees one of
-- them in full detail gets the meshes at once; coarser and finer copies are streamed again.
local function onTerraform(t: Terraform, b: buffer, at: number, stop: number)
    local touched = {}
    TerrainDecode.records(b, at, function(kind, from)
        if kind == 0x44 then
            local ack = TerrainDecode.terraform(b, from)
            touched = ack.touched
            for _, c in touched do
                changedRev[`{c[1]}_{c[2]}_{c[3]}`] = ack.rev
            end
        end
    end)
    for player, s in states do
        local full, other = false, false
        for _, c in touched do
            local held = s.have[`{c[1]}_{c[2]}_{c[3]}`]
            if held then
                full = full or held[4] == 0
                other = other or held[4] ~= 0
            end
        end
        if other then
            s.nextTerrain = 0
        end
        if full then
            giveTerrain(player, s, b, at, stop, if player == t.player then t.id else nil)
        elseif other then
            for _, c in touched do
                s.have[`{c[1]}_{c[2]}_{c[3]}`] = nil
            end
        end
    end
end

-- Gives a player the edits they miss: all of them once, then only the new cells.
local function sendEdits(player: Player, s: PlayerState, fresh: { number })
    local settled = s.settled
    s.settled = nil
    if not s.hasEdits then
        s.hasEdits = true
        editsRemote:FireClient(player, TerrainDecode.putEdits(editsRev, allEdits), true, settled)
    elseif #fresh > 0 then
        editsRemote:FireClient(player, TerrainDecode.putEdits(editsRev, fresh), false, settled)
    elseif settled then
        editsRemote:FireClient(player, nil, false, settled)
    end
end

local function onEdits(b: buffer, at: number)
    local edits = TerrainDecode.edits(b, at)
    allEdits, editsRev = edits.cells, edits.rev
    local fresh = field.newCells(allEdits)
    if #fresh > 0 then
        field.confirmCells(fresh, false)
    end
    if meshesMissed then
        meshesMissed = false
        -- A cell shapes the ground up to a block away, in the next chunk too.
        local touched = {}
        for i = 1, #fresh, 4 do
            for corner = 0, 7 do
                local c = {}
                for axis = 0, 2 do
                    local side = if bit32.btest(corner, bit32.lshift(1, axis)) then 1 else -1
                    c[axis + 1] = (fresh[i + axis] + side * chunkCell / 8) // chunkCell
                end
                touched[`{c[1]}_{c[2]}_{c[3]}`] = c
            end
        end
        local list = {}
        for _, c in touched do
            table.insert(list, c)
        end
        invalidate(list, editsRev)
    end
    for player, s in states do
        sendEdits(player, s, fresh)
    end
end

-- Lumina's `settings` reply: the handle for values-only requests, and the ground for the guesses.
local function onWorld(text: string)
    local world = HttpService:JSONDecode(text)
    worldHandle, chunkCell = world.handle, world.chunkCell or chunkCell
    ReplicatedStorage:SetAttribute(LensStream.WORLD, text)
    local names = {}
    for name, v in world.settings do
        if type(v) ~= "table" then
            table.insert(names, `{name}={v}`)
        end
    end
    table.sort(names)
    local shape = table.concat(names, " ")
    if shape ~= fieldShape then
        fieldShape = shape
        field = Field.new(world.settings)
        allEdits, editsRev, editsDirty = {}, 0, true
        table.clear(changedRev)
        for _, s in states do
            s.p, s.started, s.hasEdits, s.epoch = nil, false, false, -1
            table.clear(s.have)
            s.behind, s.nextTerrain, s.nextFar = true, 0, 0
        end
    end
end

-- ── One exchange with Lumina ────────────────────────────────────────────────

local requests, requestsAt = REQUESTS_SAVED, 0
-- True when a request may go out now and `reserve` more could follow it.
local function mayRequest(now: number, reserve: number): boolean
    requests = math.min(requests + (now - requestsAt) * REQUESTS_PER_SECOND, REQUESTS_SAVED)
    requestsAt = now
    return requests >= 1 + reserve
end

local contractOk = false
local contractAt = 0
local contractSaid = ""
local failures = 0
local backoffUntil = 0

-- Asks Lumina which wire layout it speaks. Refuses to stream on a difference: misread bytes would
-- show a broken world instead of a clear message.
local function checkContract(now: number): boolean
    if contractOk then
        return true
    end
    if now < contractAt then
        return false
    end
    requests -= 1
    local ok, res = pcall(HttpService.RequestAsync, HttpService, {
        Url = Epi.withQuery(CONTRACT_URL),
        Method = "GET",
        Headers = Epi.withHeader(),
    })
    local said = "no answer from " .. CONTRACT_URL
    if not ok or not res.Success then
        contractAt = os.clock() + BACKOFF_INTERVAL
    else
        local decoded, contract = pcall(HttpService.JSONDecode, HttpService, res.Body)
        local theirs = if decoded and type(contract) == "table" then contract.schemaHash else nil
        contractOk = theirs == LensStream.SCHEMA_HASH
        contractAt = if contractOk then 0 else os.clock() + CONTRACT_RETRY
        said = "Lumina speaks wire layout "
            .. tostring(theirs)
            .. ", this game "
            .. LensStream.SCHEMA_HASH
    end
    if not contractOk and said ~= contractSaid then
        warn("LensStreamRelay: Lens stream refused: " .. said)
    end
    contractSaid = if contractOk then "" else said
    return contractOk
end

local writer = Frame.writer(16 * 1024)
local encoded = buffer.create(24 * 1024)
local tickSeq = 0
local wsOpen = false

type Exchange = {
    byUser: { [number]: Player },
    sentBefore: { [Player]: number },
    resynced: { Player },
    subs: { [number]: Player },
    handle: number?, -- the world `subs` asked for
    settingsReq: number?,
    editsReq: number?,
    terraforms: { [number]: Terraform },
    sentAt: number,
}

local sending: { Sim.Input } = {}

-- 0x70 SIM_INPUTS for everyone, straight into the frame being written.
local function writeInputs(ex: Exchange): boolean
    local count = #leaving
    for player in states do
        if player.Parent then
            count += 1
        end
    end
    if count == 0 then
        return false
    end
    local o = Frame.open(writer, 12 + count * (8 + Sim.BLOCK_MAX))
    local b = writer.b
    o = Sim.putInputsHeader(b, o, RELAY_LO, RELAY_HI, count)
    for _, id in leaving do
        Wire.putUserId(b, o, id)
        o = Sim.putBlock(b, o + 8, Sim.LEAVE, sending, 1, 0)
    end
    table.clear(leaving)
    for player, s in states do
        if player.Parent then
            table.clear(sending)
            for tick = math.max(s.sent + 1, s.newest - INPUT_RING + 2), s.newest do
                local i = s.inputs[tick % INPUT_RING + 1]
                if i.tick == tick then
                    table.insert(sending, i)
                end
            end
            ex.sentBefore[player] = s.sent
            Wire.putUserId(b, o, player.UserId)
            local control = if s.resync then Sim.RESYNC else 0
            if s.resync then
                s.resync = false
                table.insert(ex.resynced, player)
            end
            local nextIndex
            o, nextIndex = Sim.putBlock(b, o + 8, control, sending, 1, #sending)
            if nextIndex > 1 then
                s.sent = sending[nextIndex - 1].tick
            end
            ex.byUser[player.UserId] = player
        end
    end
    Frame.close(writer, o)
    return true
end

local function jsonRequest(reqId: number, route: number, body: { [string]: any })
    local text = HttpService:JSONEncode(body)
    local o = Frame.open(writer, 5 + #text)
    o = Frame.subRequest(writer.b, o, reqId, route)
    buffer.writestring(writer.b, o, text)
    Frame.close(writer, o + #text)
end

local function newExchange(now: number): Exchange
    tickSeq = (tickSeq + 1) % 65536
    Frame.begin(writer, tickSeq, Frame.ACCEPT_LZ4)
    return {
        byUser = {},
        sentBefore = {},
        resynced = {},
        subs = {},
        handle = worldHandle,
        settingsReq = nil,
        editsReq = nil,
        terraforms = {},
        sentAt = now,
    }
end

-- Asks for the terrain a player misses, and for the far planet when it is due. Returns the last
-- request id used.
local function askTerrain(
    ex: Exchange,
    reqId: number,
    player: Player,
    s: PlayerState,
    now: number,
    maxBytes: number
): number
    local handle, pos = ex.handle :: number, s.pos :: Vector3
    s.nextTerrain = now + (if wsOpen then TERRAIN_EVERY_SOCKET else TERRAIN_EVERY)
    if now >= s.nextFar then
        s.nextFar = now + FAR_EVERY
        reqId += 1
        ex.subs[reqId] = player
        local o = Frame.subRequest(writer.b, Frame.open(writer, 5 + 32), reqId, Frame.FAR)
        Frame.close(writer, TerrainDecode.putFar(writer.b, o, handle, pos, 0))
    end
    local held = 0
    for _ in s.have do
        held += 1
    end
    reqId += 1
    ex.subs[reqId] = player
    local at = Frame.open(writer, 5 + TerrainDecode.streamSize(held))
    local o = Frame.subRequest(writer.b, at, reqId, Frame.STREAM)
    local units = maxBytes // TerrainDecode.BYTES_UNIT
    o = TerrainDecode.putStream(
        writer.b,
        o,
        handle,
        pos,
        s.look,
        units,
        s.have,
        TerrainDecode.ALL_MESHES
    )
    Frame.close(writer, o)
    return reqId
end

-- Whether a player's next terrain request may go out.
local function terrainDue(s: PlayerState, now: number): boolean
    if s.unread[1] and now - s.unread[1].at > MESH_LOST then
        table.clear(s.unread)
    end
    return worldHandle ~= nil
        and s.pos ~= nil
        and #s.unread < MESH_UNREAD
        and (s.behind or now >= s.nextTerrain)
end

-- Writes this tick's request frame into `writer`; nil when nobody is streaming.
local function build(now: number): Exchange?
    local ex = newExchange(now)
    if not writeInputs(ex) then
        return nil
    end
    local reqId = 0
    if settingsDirty then
        settingsDirty = false
        reqId += 1
        ex.settingsReq = reqId
        jsonRequest(reqId, Frame.SETTINGS, worldRef())
    end
    for _, t in terraforms do
        local body = worldRef()
        body.pos = { 0, 0, 0 }
        body.ray = t.ray
        body.add = t.add
        body.brush = t.brush
        body.meshes = true
        reqId += 1
        ex.terraforms[reqId] = t
        jsonRequest(reqId, Frame.TERRAFORM, body)
    end
    table.clear(terraforms)
    -- Behind the terraforms: Lumina answers in order, so their cells are in it.
    if (editsDirty or next(ex.terraforms)) and field and now >= nextEdits then
        editsDirty = false
        nextEdits = now + EDITS_EVERY
        reqId += 1
        ex.editsReq = reqId
        jsonRequest(reqId, Frame.EDITS, worldRef())
    end
    return ex
end

-- Lumina's state for one player: corrects the guess the others see.
local function reconcile(s: PlayerState, b: buffer, o: number, now: number)
    local snap = s.snapshot
    local near = if s.serverTick >= 0 then s.serverTick else buffer.readu32(b, o + 2)
    Sim.readSnapshot(b, o, snap, near, s.state)
    if snap.serverTick < s.serverTick then
        return
    end
    s.serverTick, s.heardAt = snap.serverTick, now
    if snap.count == 0 then
        return
    end
    s.pos, s.look = snap.pos, snap.camRot.LookVector
    if not field then
        return
    end
    if not s.p then
        s.p = Predictor.new(field)
    end
    if s.started and snap.epoch == s.epoch and snap.status ~= Sim.STALLED then
        Predictor.confirm(s.p, snap)
        s.news = true
        return
    end
    -- A new session, a stall, or the end of one: Lumina's state as it is, then only the inputs
    -- made since.
    Predictor.reset(s.p, snap, math.max(snap.ackInput, snap.resumeTick or 0))
    s.news = true
    s.epoch = snap.epoch
    s.started = snap.status ~= Sim.STALLED
    if s.started then
        for tick = math.max(s.p.tick + 1, s.newest - INPUT_RING + 1), s.newest do
            local i = s.inputs[tick % INPUT_RING + 1]
            if i.tick == tick then
                Predictor.step(s.p, tick, i)
            end
        end
    end
end

-- What Lumina packed for one player goes out as it came, behind a new frame header.
local function forward(
    b: buffer,
    o: number,
    stop: number,
    byUser: { [number]: Player },
    now: number
)
    local userId, reliable, count, from = Frame.forPlayer(b, o)
    local player = byUser[userId]
    local s = player and states[player]
    if not s then
        return
    end
    if reliable or stop - from + Frame.HEADER > Frame.UNRELIABLE_MAX then
        s.meshSeq += 1
        meshRemote:FireClient(player, Frame.wrap(b, from, stop, s.meshSeq, count))
    else
        s.snapSeq += 1
        snapshotRemote:FireClient(player, Frame.wrap(b, from, stop, s.snapSeq, count))
    end
    Frame.messages(b, from, count, function(id, _, at, last)
        if id == 0x72 then
            buffer.copy(s.state, 0, b, at, last - at)
        elseif id == 0x71 then
            reconcile(s, b, at, now)
        end
    end)
end

-- Answered or given up: the next edits message settles the player's guess.
local function terraformed(t: Terraform)
    local s = states[t.player]
    if s and t.id then
        s.settled = math.max(s.settled or 0, t.id)
    end
    editsDirty = true
end

local function onSubResponse(ex: Exchange, b: buffer, o: number, stop: number)
    local id, status, isText, at = Frame.subResponse(b, o)
    if id == ex.settingsReq then
        if status == 200 and isText then
            ex.settingsReq = nil
            onWorld(buffer.readstring(b, at, stop - at))
        end
    elseif ex.terraforms[id] then
        if status == 200 and not isText then
            onTerraform(ex.terraforms[id], b, at, stop)
        end
        terraformed(ex.terraforms[id])
        ex.terraforms[id] = nil
    elseif id == ex.editsReq then
        if status == 200 and not isText then
            ex.editsReq = nil
            editsDirty = false
            TerrainDecode.records(b, at, function(kind, from)
                if kind == 0x45 then
                    onEdits(b, from)
                end
            end)
        end
    else
        local player = ex.subs[id]
        local s = player and states[player]
        if not s then
            return
        end
        if status == 404 then
            -- Lumina restarted and does not know the world's handle any more.
            settingsDirty, worldHandle = true, nil
            table.clear(s.have)
        elseif status == 200 and not isText and buffer.readu8(b, at) == 0x40 then
            if ex.handle ~= worldHandle or outdated(b, at) then
                s.nextTerrain = 0
                return
            end
            giveTerrain(player, s, b, at, stop)
        end
    end
end

-- What was asked but not answered is asked again.
local function failed(ex: Exchange)
    if ex.settingsReq then
        settingsDirty = true
    end
    if ex.editsReq then
        editsDirty = true
    end
    for _, t in ex.terraforms do
        meshesMissed = true
        terraformed(t)
    end
end

-- Nothing arrived at all: the inputs are still in the ring and go out again (Lumina drops repeats
-- by tick).
local function lost(ex: Exchange)
    failed(ex)
    for player, sent in ex.sentBefore do
        local s = states[player]
        if s then
            s.sent = math.min(s.sent, sent)
        end
    end
    for _, player in ex.resynced do
        local s = states[player]
        if s then
            s.resync = true
        end
    end
end

local errorSaid = -math.huge

local function deliver(reply: Frame.View, ex: Exchange)
    local now = os.clock()
    Frame.each(reply, function(id, b, o, stop)
        if id == 0x03 then
            forward(b, o, stop, ex.byUser, now)
        elseif id == 0x09 then
            onSubResponse(ex, b, o, stop)
        elseif id == 0x02 and now - errorSaid > 60 then
            errorSaid = now
            warn(
                "LensStreamRelay: Lumina refused message "
                    .. buffer.readu8(b, o + 2)
                    .. ": "
                    .. buffer.readstring(b, o + 3, stop - o - 3)
            )
        end
    end)
    failed(ex)
end

-- The written frame as text for an HTTP body.
local function encodeTick(): string
    local n = Frame.finish(writer)
    encoded = Wire.room(encoded, (n + 2) // 3 * 4)
    return buffer.readstring(encoded, 0, Wire.base64Into(writer.b, n, encoded))
end

-- One tick POST (fallback path; counts against the HttpService budget).
local function postTick(now: number)
    local ex = build(now)
    if not ex then
        return
    end
    requests -= 1
    local ok, res = pcall(HttpService.RequestAsync, HttpService, {
        Url = TICK_URL,
        Method = "POST",
        Headers = Epi.withHeader({ ["Content-Type"] = "text/plain" }),
        Body = encodeTick(),
    })
    local raw = if ok and res.Success then Wire.base64Decode(res.Body) else nil
    local reply = raw and Frame.decode(raw)
    if not reply then
        failures += 1
        -- One lost POST is sent again at once: waiting would make every player's inputs late.
        if failures >= 2 then
            backoffUntil = os.clock() + BACKOFF_SECONDS
        end
        -- An answer that is no frame, or several failures: another version may be starting.
        if raw or failures >= 3 then
            contractOk = false
        end
        lost(ex)
        return
    end
    failures = 0
    deliver(reply, ex)
end

local terrainSaved, terrainAt = TERRAIN_SAVED, 0
local terrainRetryAt = 0

-- One POST with the terrain requests that are due.
local function postTerrain()
    local now = os.clock()
    terrainSaved = if wsOpen
        then TERRAIN_SAVED
        else math.min(terrainSaved + (now - terrainAt) * TERRAIN_PER_SECOND, TERRAIN_SAVED)
    terrainAt = now
    if
        terrainSaved < 1
        or now < terrainRetryAt
        or not contractOk
        or not mayRequest(now, TERRAIN_RESERVE)
    then
        return
    end
    local due = {}
    for player, s in states do
        if #due < TERRAIN_PLAYERS and terrainDue(s, now) then
            table.insert(due, player)
        end
    end
    if #due == 0 then
        return
    end
    terrainSaved -= 1
    requests -= 1
    local ex, reqId = newExchange(now), 0
    for _, player in due do
        local s = states[player]
        reqId = askTerrain(ex, reqId, player, s, now, math.min(s.meshBytes, TERRAIN_BYTES // #due))
    end
    local ok, res = pcall(HttpService.RequestAsync, HttpService, {
        Url = TICK_URL,
        Method = "POST",
        Headers = Epi.withHeader({ ["Content-Type"] = "text/plain" }),
        Body = encodeTick(),
    })
    local raw = if ok and res.Success then Wire.base64Decode(res.Body) else nil
    local reply = raw and Frame.decode(raw)
    if reply then
        deliver(reply, ex)
    else
        terrainRetryAt = os.clock() + TERRAIN_RETRY
        for _, player in due do
            if states[player] then
                states[player].nextFar = 0
            end
        end
    end
end

-- ── Stream socket ───────────────────────────────────────────────────────────

-- Replies echo the request seq; requests in flight wait in `wsPending`.
local ws: any = nil
local wsRetryAt = 0
local wsPending: { [number]: Exchange } = {}
local wsInFlight = 0
local wsBeat, wsGraceUntil = 0, 0

local function wsDrop(why: string)
    if ws then
        warn("LensStreamRelay: stream socket down (" .. why .. "), using tick POSTs")
        pcall(ws.Close, ws)
    end
    ws, wsOpen = nil, false
    contractOk = false
    wsRetryAt = os.clock() + WS_RETRY
    for _, ex in wsPending do
        lost(ex)
    end
    table.clear(wsPending)
    wsInFlight = 0
end

local function wsConnect()
    local ok, client = pcall(
        HttpService.CreateWebStreamClient,
        HttpService,
        Enum.WebStreamClientType.WebSocket,
        { Url = Epi.withQuery(WS_URL), Method = "GET", Headers = Epi.withHeader() }
    )
    if not ok then
        -- Live servers: CreateWebStreamClient is Studio-only, so stay on the POST path.
        wsRetryAt = math.huge
        return
    end
    ws = client
    client.Opened:Connect(function()
        wsOpen = true
    end)
    client.MessageReceived:Connect(function(message: string)
        local raw = Wire.base64Decode(message)
        local reply = raw and Frame.decode(raw)
        local ex = reply and wsPending[reply.seq]
        if not ex then
            return
        end
        wsPending[reply.seq] = nil
        wsInFlight -= 1
        local okDeliver, err = pcall(deliver, reply, ex)
        if not okDeliver then
            warn("LensStreamRelay deliver:", err)
        end
    end)
    client.Error:Connect(function(status: number, message: string)
        if ws == client then
            wsDrop(tostring(status) .. " " .. message)
        end
    end)
    client.Closed:Connect(function()
        if ws == client then
            wsDrop("closed")
        end
    end)
end

local function wsTick(now: number)
    if now - wsBeat > WS_PAUSE then
        wsGraceUntil = now + WS_SILENCE
    end
    wsBeat = now
    -- Frames are answered in order: one that carries more than inputs holds up those behind it.
    local limit = WS_SILENCE
    for _, ex in wsPending do
        if
            ex.settingsReq
            or ex.editsReq
            or next(ex.terraforms)
            or #ex.resynced > 0
            or not worldHandle
        then
            limit = WS_STALL
            break
        end
    end
    if now < wsGraceUntil then
        limit = WS_STALL
    end
    for seq, ex in wsPending do
        if now - ex.sentAt > limit then
            wsDrop("no reply to frame " .. seq)
            return
        end
    end
    if wsInFlight >= WS_IN_FLIGHT then
        return
    end
    local ex = build(now)
    if not ex then
        return
    end
    wsPending[tickSeq] = ex
    wsInFlight += 1
    local ok = pcall(ws.Send, ws, encodeTick())
    if not ok then
        wsDrop("send failed")
    end
end

-- ── Other players ───────────────────────────────────────────────────────────

local entries: { Peers.Entry } = {}
local peerScratch = buffer.create(1024)
local nextPeers = 0

local function changed(told: any, v: any): boolean
    return told.x ~= v.x
        or told.y ~= v.y
        or told.z ~= v.z
        or told.flags ~= v.flags
        or told.rot ~= v.rot
        or told.shipRot ~= v.ship.rot
        or told.squash ~= v.squash
        or told.vel ~= v.vel
end

-- Tells everyone where the guesses put the players now: every new pose in the server frame its
-- input arrived in, or all together every SEND_EVERY on a full server. Standing players cost a
-- repeat a second.
local function tellPeers(now: number)
    local count, playing = 0, 0
    for _ in states do
        playing += 1
    end
    if playing < 2 then
        return
    end
    if playing > Peers.FEW then
        if now < nextPeers then
            return
        end
        nextPeers = now + Peers.SEND_EVERY
    end
    for _, s in states do
        local since = now - s.toldAt
        -- A stalled player stays where Lumina keeps them.
        if s.p and s.epoch >= 0 and (s.news or since >= Peers.REFRESH) then
            s.news = false
            local entry, told = s.entry, s.told
            local v = Predictor.pose(s.p, entry.view)
            local piloted = bit32.btest(v.flags, Sim.ON_SHIP)
            local parked = not piloted and bit32.btest(v.flags, Sim.HAS_SHIP)
            entry.withShip = parked
                and (told.piloted ~= false or now - s.toldShipAt >= Peers.REFRESH)
            local moved = changed(told, v)
            if moved or entry.withShip or since >= Peers.REFRESH then
                -- A correction between two inputs is news too, so its tick has to be newer.
                entry.tick = math.max(s.p.tick, entry.tick + (if moved then 1 else 0))
                told.x, told.y, told.z, told.flags = v.x, v.y, v.z, v.flags
                told.rot, told.shipRot, told.squash = v.rot, v.ship.rot, v.squash
                told.vel, told.piloted = v.vel, piloted
                s.toldAt = now
                if entry.withShip then
                    s.toldShipAt = now
                end
                count += 1
                entries[count] = entry
            end
        end
    end
    if count > 0 then
        Peers.encode(peerScratch, entries, count, Frame.UNRELIABLE_MAX, function(b)
            peersRemote:FireAllClients(b)
        end)
    end
end

-- Socket: a frame every server frame. Otherwise one POST per TICK_INTERVAL, or sooner (once the
-- previous POST has returned) for a terraform or changed controls, as far as the bucket allows.
local nextPost = 0
local lastPost = -math.huge
RunService.Heartbeat:Connect(function()
    if not LensStream.useLumina() then
        return
    end
    local now = os.clock()
    if not ws and contractOk and now >= wsRetryAt then
        wsConnect()
    end
    for _, player in Players:GetPlayers() do
        stateFor(player)
    end
    local told, why = pcall(tellPeers, now)
    if not told then
        warn("LensStreamRelay peers:", why)
    end
    if wsOpen then
        inputChanged = false
        local ok, err = pcall(wsTick, now)
        if not ok then
            warn("LensStreamRelay tick:", err)
        end
    end
end)

task.spawn(function()
    while true do
        local started = os.clock()
        local reserve = nil
        if started >= nextPost then
            reserve = 0
        elseif started >= backoffUntil then
            if #terraforms > 0 then
                reserve = TERRAFORM_RESERVE
            elseif inputChanged and started - lastPost >= EARLY_GAP then
                reserve = EARLY_RESERVE
            end
        end
        if
            LensStream.useLumina()
            and not wsOpen
            and reserve
            and mayRequest(started, reserve)
            and checkContract(started)
        then
            nextPost = started + TICK_INTERVAL
            lastPost = started
            inputChanged = false
            local ok, err = pcall(postTick, started)
            if not ok then
                warn("LensStreamRelay tick:", err)
            end
            if os.clock() < backoffUntil then
                nextPost = started + BACKOFF_INTERVAL
            elseif failures > 0 then
                nextPost = 0
            end
        end
        task.wait()
    end
end)

task.spawn(function()
    while true do
        if LensStream.useLumina() then
            local ok, err = pcall(postTerrain)
            if not ok then
                warn("LensStreamRelay terrain:", err)
                terrainRetryAt = os.clock() + TERRAIN_RETRY
            end
        end
        task.wait()
    end
end)
