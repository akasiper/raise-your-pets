-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/StreamWorld.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!optimize 2
-- The planet world as streamed from Lumina (LENS_DATA_SOURCE = "lumina"): feeds the Lens
-- Renderer's inputs (buildView, meshUpdate, propPoses, gpuView) from LensStream.Client.
-- This player is drawn from LensPredict's guess, which answers a key in the same frame and
-- follows Lumina's corrections; the other players from the server's guesses (LensStream.Peers);
-- terrain, props, light and particles as Lumina sent them. Local work here is presentation only:
-- the camera view (look yaw / pitch, sent to Lumina as absolute values), culling and projection.

local Comic = require(script.Parent.Comic)
local ComicFx = require(script.Parent.ComicFx)
local PlanetDraw = require(script.Parent.PlanetDraw)
local Shared = script.Parent.Parent
local Client = require(Shared.LensStream.Client)
local Fx = require(Shared.LensStream.Fx)
local Prediction = require(Shared.LensStream.Prediction)
local Sim = require(Shared.LensStream.Sim)
local playerScale = Prediction.playerScale

local VFOV = math.rad(70)
-- View pitch limits (Lumina clamps the pitch it is sent to the same range).
local PITCH_MIN, PITCH_MAX = -1.2, 1.35
local START_PITCH = 0.38
-- Look yaw units: a u16 turn on the wire, kept unwrapped here.
local YAW_TURN = 65536
local NO_LIGHT = 160
-- Lumina's prop ids; other players get two of their own each (avatar, parked ship).
local CUBE_PROP, BALL_PROP, PLAYER_PROP, SHIP_PROP = 2, 3, 4, 5
local PEER_PROPS = 64
-- This close to the ball its guessed place is drawn, so a push shows at once.
local BALL_REACH = 12

local CONTROLS = {
    "moveX",
    "moveZ",
    "ascend",
    "roll",
    "rollSensitivity",
    "gear",
    "zoom",
    "jump",
    "interact",
    "boost",
    "shiftLock",
}

local StreamWorld = {}
StreamWorld.__index = StreamWorld

function StreamWorld.new(_settings: any?)
    Client.start()
    local self = setmetatable({}, StreamWorld)
    self.frameId = 0
    self.style = "comic"
    self.fx = { krackle = true, speedLines = true }
    self.shading = Comic.SHADING_ALL
    self.lookTurn = 0
    self.lookYaw = 0
    self.lookPitch = START_PITCH
    self.raw = {} :: { [string]: any }
    self.propCache = {} :: { [number]: any }
    self.screenParticles = {}
    self.chunksDrawn = 0
    self.coverReach = 0
    self.missing = math.huge
    self.missingAt = -1
    self.farMode = false
    self.lastRenderMs = 0
    self.geometryMs = 0
    self.resolveMs = 0
    return self
end

function StreamWorld.setStyle(self, style: string)
    self.style = if style == "cel" then "cel" else "comic"
end

function StreamWorld.setEffects(self, fx: { [string]: boolean })
    for _, key in { "krackle", "speedLines" } do
        if type(fx[key]) == "boolean" then
            self.fx[key] = fx[key]
        end
    end
end

function StreamWorld.getEffects(self): { [string]: boolean }
    return table.clone(self.fx)
end

function StreamWorld.setShading(self, flags: any)
    if type(flags) == "number" then
        self.shading = bit32.band(flags, Comic.SHADING_ALL)
        return
    end
    local mask = self.shading
    for name, on in flags do
        local bit = Comic.SHADING_FLAGS[name]
        if bit then
            mask = if on then bit32.bor(mask, bit) else bit32.band(mask, bit32.bnot(bit))
        end
    end
    self.shading = bit32.band(mask, Comic.SHADING_ALL)
end

function StreamWorld.getShading(self): { [string]: boolean }
    local out = {}
    for name, bit in Comic.SHADING_FLAGS do
        out[name] = bit32.btest(self.shading, bit)
    end
    return out
end

local function world(): any
    return Client.world() or {}
end

-- Lumina's settings for the streamed world; a requested change shows until Lumina answers.
function StreamWorld.getSettings(self)
    local current = world().settings or {}
    local requested = self.requested
    if requested and requested.base == current then
        return requested.settings
    end
    self.requested = nil
    return current
end

-- Shared planet: the server relays the patch to Lumina, which clamps and applies it.
function StreamWorld.setSettings(self, s: any)
    Client.sendSettings(s)
    self.requested = { base = world().settings, settings = s }
end

function StreamWorld.presets(_self)
    return world().presets or {}
end

-- One rendered frame's controls: turns the view by the look deltas and hands the absolute look
-- (it steers movement, facing and the ship), the axes, the presses and the krackle toggle to the
-- stream client, which guesses, sends and returns what to draw. While the connection is lost the
-- controls are locked and the view stands still.
function StreamWorld.sendInput(self, input: any, _dt: number)
    if not Client.stalled() then
        self.lookTurn += (input.yaw or 0) * YAW_TURN / (2 * math.pi)
        self.lookYaw = math.round(self.lookTurn)
        self.lookPitch = math.clamp(self.lookPitch + (input.pitch or 0), PITCH_MIN, PITCH_MAX)
    end
    local raw = self.raw
    for _, k in CONTROLS do
        raw[k] = input[k]
    end
    raw.yawAbs = self.lookYaw % YAW_TURN
    raw.pitchAbs = self.lookPitch
    raw.noKrackle = not self.fx.krackle
    self.snap, self.tick = Client.update(raw)
end

-- This frame's view (LensPredict.View shape) and the tick effects are shown at.
function StreamWorld.frame(self)
    return self.snap, self.tick
end

function StreamWorld.cameraPose(self): (Vector3, Vector3, Vector3)
    local snap = self:frame()
    if not snap then
        return Vector3.new(0, 0, 30), Vector3.zero, Vector3.yAxis
    end
    -- The guessed heading turned by the look since the tick it is from.
    local up = snap.camRot.UpVector
    local fwd = snap.camRot.LookVector
    local behind = (self.lookYaw - snap.viewYaw + YAW_TURN / 2) % YAW_TURN - YAW_TURN / 2
    if behind ~= 0 then
        fwd = CFrame.fromAxisAngle(up, -behind * 2 * math.pi / YAW_TURN) * fwd
    end
    local p = self.lookPitch
    local target = snap.pos + up * 1.4
    local eye = target + (-fwd * math.cos(p) + up * math.sin(p)) * snap.camAllowed
    return eye, target, up
end

function StreamWorld.lookVector(self): Vector3
    local eye, target = self:cameraPose()
    return (target - eye).Unit
end

function StreamWorld.requestTerraform(
    _self,
    eye: Vector3,
    dir: Vector3,
    add: boolean,
    brush: number?
)
    Client.terraform(add, brush or 2, eye, dir)
end

function StreamWorld.shipStatus(self)
    local snap = self:frame()
    local ship = world().ship or {}
    local gears = ship.gears or { 1 }
    local flags = if snap then snap.flags else 0
    local gear = if snap then snap.gear else 1
    local vEsc = if snap then snap.escapeVelocity else 0
    local speed = if snap then snap.speed else 0
    local state = if bit32.btest(flags, Sim.ESCAPED)
        then "escaped"
        elseif bit32.btest(flags, Sim.ESCAPING) then "escaping"
        else "bound"
    local piloted = bit32.btest(flags, Sim.ON_SHIP)
    local detach = if snap then snap.detach else 0
    local gearMult = gears[gear] or 1
    local cruise = ship.cruiseSpeed or 0
    return {
        piloted = piloted,
        boosting = piloted and bit32.btest(flags, Sim.BOOSTING),
        near = bit32.btest(flags, Sim.NEAR_SHIP),
        speed = if snap then snap.ship.vel.Magnitude else 0,
        escape = {
            velocity = vEsc,
            speed = speed,
            remaining = math.max(vEsc - speed, 0),
            state = state,
            detach = detach,
            show = piloted or state ~= "bound" or detach > 0,
        },
        gear = gear,
        gearMult = gearMult,
        gearCount = #gears,
        cruiseSpeed = cruise,
        maxSpeed = cruise * (ship.boost or 1) * gearMult,
        gears = gears,
    }
end

-- Everything drawn as a mesh: this player and the ship where the guess has them, the cube and the
-- ball, and the other players. Same table shape for every renderer, including the GPU host.
function StreamWorld.propPoses(self)
    local snap, t = self:frame()
    local poses = {}
    if not snap then
        return poses
    end
    local function add(id: number, prop: number, cf: CFrame, scale: Vector3?)
        local def = Client.props[prop]
        local mesh = def and Client.meshes[def.mesh]
        if not mesh then
            return
        end
        scale = scale or def.scale
        table.insert(poses, {
            mesh = mesh,
            cf = cf,
            semi = scale * mesh.semiPerScale,
            scale = scale,
            albedo = def.albedo,
            albedos = mesh.albedos,
            id = id,
            kind = if def.box then "box" elseif mesh.albedos then "mesh" else "sphere",
        })
    end
    for _, prop in { CUBE_PROP, BALL_PROP } do
        local pos, rot = Client.propAt(prop, t or 0)
        if pos and rot then
            if prop == BALL_PROP and (snap.ballPos - snap.pos).Magnitude < BALL_REACH then
                pos = snap.ballPos
            end
            add(prop, prop, CFrame.new(pos) * rot)
        end
    end
    if not bit32.btest(snap.flags, Sim.ON_SHIP) then
        add(PLAYER_PROP, PLAYER_PROP, CFrame.new(snap.pos) * snap.rot, playerScale(snap.squash))
    end
    if bit32.btest(snap.flags, Sim.HAS_SHIP) then
        add(SHIP_PROP, SHIP_PROP, CFrame.new(snap.ship.pos) * snap.ship.rot)
    end
    Client.eachPeer(function(slot, pose, parked)
        local id = PEER_PROPS + slot * 2
        local cf = CFrame.new(pose.pos) * pose.rot
        if pose.onShip then
            add(id + 1, SHIP_PROP, cf)
        else
            add(id, PLAYER_PROP, cf, playerScale(pose.squash))
            if parked then
                add(id + 1, SHIP_PROP, CFrame.new(parked.pos) * parked.rot)
            end
        end
    end)
    return poses
end

function StreamWorld.sun(_self): (Vector3, number)
    local spawn = world().spawn
    if not spawn then
        return Vector3.yAxis, math.rad(3)
    end
    local d = spawn.sunDir
    return Vector3.new(d[1], d[2], d[3]).Unit,
        math.atan((spawn.sunSize or 0) * 0.5 / math.max(spawn.sunDistance or 1, 1e-3))
end

-- Euclidean radius fully covered by received chunks (Manhattan ring m covers m / sqrt 3).
function StreamWorld.updateCover(self)
    local terrain = Client.terrain
    if self.missingAt ~= terrain.changes then
        local missing = math.huge
        for _, c in terrain.wantedList or {} do
            if c.ring and not terrain.chunks[`{c.cx}_{c.cy}_{c.cz}`] then
                missing = math.min(missing, c.dist)
            end
        end
        self.missing, self.missingAt = missing, terrain.changes
    end
    local missing = self.missing
    local cell = world().chunkCell or terrain.blockSize * 8
    self.coverReach = math.max(math.min(terrain.complete, missing - 1), 0) * cell / 1.7321
    self.farMode = terrain.farMode
end

function StreamWorld.radius(_self): number
    local s = world().settings
    return (s and s.planet_radius) or Client.terrain.radius
end

function StreamWorld.gpuView(self)
    self:updateCover()
    local eye, look, worldUp = self:cameraPose()
    local snap = self:frame()
    local r = self:radius()
    local sunDir = self:sun()
    return {
        eye = eye,
        look = look,
        up = worldUp,
        fovY = VFOV,
        farSkip = if self.farMode then 0 else self.coverReach,
        player = if snap then snap.pos else eye,
        props = self:propPoses(),
        sunDir = sunDir,
        atmosphere = if snap then snap.atmosphere else 1,
        fogStart = math.max(self.coverReach, 60),
        fogEnd = math.max(self.coverReach, 60) + r * 1.6,
    }
end

-- Everything a frame needs: camera, visible chunk keys (front to back), far-planet skip
-- radius, props in world space with Lumina's light, resolve parameters, particles.
function StreamWorld.buildView(self, width: number, height: number): PlanetDraw.View
    self:updateCover()
    local snap, t = self:frame()
    local eye, look, worldUp = self:cameraPose()
    local f = (look - eye).Unit
    local rgt = f:Cross(worldUp)
    if rgt.Magnitude < 1e-4 then
        rgt = f:Cross(Vector3.xAxis)
    end
    rgt = rgt.Unit
    local u = rgt:Cross(f)
    local tanY = math.tan(VFOV * 0.5)
    local tanX = tanY * width / height
    local ex, ey, ez = eye.X, eye.Y, eye.Z
    local fx, fy, fz = f.X, f.Y, f.Z
    local rx, ry, rz = rgt.X, rgt.Y, rgt.Z
    local ux, uy, uz = u.X, u.Y, u.Z
    local cullX = math.sqrt(1 + tanX * tanX)
    local cullY = math.sqrt(1 + tanY * tanY)

    local order, dist = {}, {}
    for key, mesh in Client.terrain.chunks do
        if mesh.triCount > 0 then
            local dx, dy, dz = mesh.centerX - ex, mesh.centerY - ey, mesh.centerZ - ez
            local br = mesh.boundRadius + 1
            local vw = dx * fx + dy * fy + dz * fz
            if vw >= -br then
                local vx = dx * rx + dy * ry + dz * rz
                local vy = dx * ux + dy * uy + dz * uz
                if
                    math.abs(vx) - vw * tanX < br * cullX
                    and math.abs(vy) - vw * tanY < br * cullY
                then
                    table.insert(order, key)
                    dist[key] = dx * dx + dy * dy + dz * dz
                end
            end
        end
    end
    table.sort(order, function(a, b)
        return dist[a] < dist[b]
    end)
    self.chunksDrawn = #order

    local L, sunAngle = self:sun()
    local r = self:radius()
    local props, casters = {}, {}
    local propCache = self.propCache
    local shipCf = nil
    for _, pose in self:propPoses() do
        local mesh, cf, scale, id = pose.mesh, pose.cf, pose.scale, pose.id
        if id == SHIP_PROP then
            shipCf = cf
        end
        local center = cf.Position
        local rv, uv, bv = cf.RightVector, cf.UpVector, -cf.LookVector
        local lightVersion, light = Client.lightAt(id, t or 0)
        if not light or #light ~= #mesh.positions then
            light = table.create(#mesh.positions, NO_LIGHT)
            lightVersion = -1
        end
        local cached = propCache[id]
        local verts
        if cached and cached.mesh == mesh and cached.cf == cf and cached.scale == scale then
            verts = cached.verts
        else
            verts = table.create(#mesh.positions * 3)
            for i, p in mesh.positions do
                local wp = cf:PointToWorldSpace(p * scale)
                verts[(i - 1) * 3 + 1], verts[(i - 1) * 3 + 2], verts[(i - 1) * 3 + 3] =
                    wp.X, wp.Y, wp.Z
            end
            cached = { mesh = mesh, cf = cf, scale = scale, verts = verts }
            propCache[id] = cached
        end
        if cached.lightVersion ~= lightVersion then
            cached.lightVersion, cached.light = lightVersion, light
        end
        table.insert(props, {
            verts = verts,
            light = cached.light,
            tris = mesh.tris,
            mats = mesh.parts,
            vertCount = #mesh.positions,
            albedo = pose.albedo,
            albedos = pose.albedos,
            id = id,
        })
        local semi = pose.semi
        table.insert(casters, {
            kind = if pose.kind == "mesh" then "sphere" else pose.kind,
            id = id,
            px = center.X,
            py = center.Y,
            pz = center.Z,
            ux = rv.X,
            uy = rv.Y,
            uz = rv.Z,
            vx = uv.X,
            vy = uv.Y,
            vz = uv.Z,
            wx = bv.X,
            wy = bv.Y,
            wz = bv.Z,
            hx = semi.X,
            hy = semi.Y,
            hz = semi.Z,
            reach = math.max(semi.X, semi.Y, semi.Z) * 20,
        })
    end

    local skyUp = eye.Unit
    local reach = if self.farMode then 0 else self.coverReach
    local pp = if snap then snap.pos else eye
    local effects = self.fx
    local motion = if snap then snap.vel else Vector3.zero
    local speedNdcX, speedNdcY = 0, 0
    local mw = motion:Dot(f)
    if mw > 1e-3 then
        speedNdcX = math.clamp(motion:Dot(rgt) / mw / tanX, -0.35, 0.35)
        speedNdcY = math.clamp(motion:Dot(u) / mw / tanY, -0.35, 0.35)
    end
    local speedFx = if snap then snap.speedFx else 0
    local fxTick = if t then t // 1 else 0
    local view: PlanetDraw.View = {
        ex = ex,
        ey = ey,
        ez = ez,
        fx = fx,
        fy = fy,
        fz = fz,
        rx = rx,
        ry = ry,
        rz = rz,
        ux = ux,
        uy = uy,
        uz = uz,
        tanX = tanX,
        tanY = tanY,
        chunks = order,
        farSkip = reach,
        px = pp.X,
        py = pp.Y,
        pz = pp.Z,
        props = props,
        resolve = {
            eyeX = ex,
            eyeY = ey,
            eyeZ = ez,
            fwdX = fx,
            fwdY = fy,
            fwdZ = fz,
            rightX = rx,
            rightY = ry,
            rightZ = rz,
            upX = ux,
            upY = uy,
            upZ = uz,
            tanX = tanX,
            tanY = tanY,
            sunX = L.X,
            sunY = L.Y,
            sunZ = L.Z,
            skyUpX = skyUp.X,
            skyUpY = skyUp.Y,
            skyUpZ = skyUp.Z,
            atmosphere = if snap then snap.atmosphere else 1,
            planetRadius = r,
            sunCos = math.cos(math.max(sunAngle, math.rad(3))),
            fogStart = math.max(self.coverReach, 60),
            fogEnd = math.max(self.coverReach, 60) + r * 1.6,
            casters = casters,
            shadowRange = 120,
            style = self.style,
            speedLines = if effects.speedLines and speedFx > 0.01 then speedFx else nil,
            speedNdcX = speedNdcX,
            speedNdcY = speedNdcY,
            fxTick = fxTick,
            shading = self.shading,
        },
    }
    local particles = if t then Client.particlesAt(t) else nil
    local plist = if particles then particles.list else {}
    if particles and #particles.attached > 0 then
        -- Ship-frame particles (jets) ride the ship pose drawn this frame.
        local ship = shipCf
        plist = table.clone(plist)
        for _, k in particles.attached do
            local w = if ship
                then ship:PointToWorldSpace(Vector3.new(plist[k + 1], plist[k + 2], plist[k + 3]))
                else Vector3.zero
            plist[k + 1], plist[k + 2], plist[k + 3] = w.X, w.Y, w.Z
            if not ship then
                plist[k + 6] = 0
            end
        end
    end
    view.particles = ComicFx.projectParticles(
        plist,
        Fx.STRIDE,
        view.resolve,
        width,
        height,
        effects.krackle,
        self.screenParticles
    )
    return view
end

function StreamWorld.render(self, target: Comic.Target)
    local started = os.clock()
    self.frameId += 1
    local view = self:buildView(target.width, target.height)
    self.geometryMs, self.resolveMs =
        PlanetDraw.draw(target, view, Client.terrain.chunks, Client.terrain.far)
    self.lastRenderMs = (os.clock() - started) * 1000
    return {
        frameId = self.frameId,
        width = target.width,
        height = target.height,
        stride = target.width * 4,
        byteCount = buffer.len(target.rgba),
        format = "rgba8",
        fragments = target.fragments,
        triangles = target.triangles,
        renderMs = self.lastRenderMs,
    }
end

-- Mesh changes since `published` (key -> mesh last sent) for band workers: arrays only,
-- so the packet survives Actor messaging. Updates `published` in place.
function StreamWorld.meshUpdate(_self, published: { [string]: any }, publishedFar: { far: any? })
    local chunks = Client.terrain.chunks
    local set, remove = {}, {}
    for key, mesh in chunks do
        local live = if mesh.triCount > 0 then mesh else nil
        if published[key] ~= live then
            if live then
                table.insert(set, {
                    key = key,
                    mesh = {
                        verts = live.verts,
                        light = live.light,
                        tris = live.tris,
                        mats = live.mats,
                        vertCount = live.vertCount,
                        centerX = live.centerX,
                        centerY = live.centerY,
                        centerZ = live.centerZ,
                        boundRadius = live.boundRadius,
                    },
                })
            else
                table.insert(remove, key)
            end
            published[key] = live
        end
    end
    for key in published do
        if not chunks[key] then
            table.insert(remove, key)
            published[key] = nil
        end
    end
    local far = nil
    local streamedFar = Client.terrain.far
    if streamedFar and publishedFar.far ~= streamedFar then
        publishedFar.far = streamedFar
        far = {
            verts = streamedFar.verts,
            light = streamedFar.light,
            tris = streamedFar.tris,
            mats = streamedFar.mats,
            vertCount = streamedFar.count,
        }
    end
    return { set = set, remove = remove, far = far }
end

function StreamWorld.stats(self)
    local snap = self:frame()
    local r = self:radius()
    local n = 0
    for _ in Client.terrain.chunks do
        n += 1
    end
    local flags = if snap then snap.flags else 0
    local vEsc = if snap then snap.escapeVelocity else 0
    local speed = if snap then snap.speed else 0
    local pos = if snap then snap.pos else Vector3.zero
    return {
        chunks = n,
        chunks_drawn = self.chunksDrawn,
        queue = 0,
        mesh_ms = 0,
        stream_ms = 0,
        render_ms = self.lastRenderMs,
        geometry_ms = self.geometryMs,
        resolve_ms = self.resolveMs,
        far_mode = self.farMode,
        cover_reach = self.coverReach,
        position = pos,
        velocity = if snap then snap.vel else Vector3.zero,
        grounded = bit32.btest(flags, Sim.GROUNDED),
        altitude = pos.Magnitude - r,
        radius_from_core = pos.Magnitude,
        gravity = if snap then snap.gravity else 0,
        escape_velocity = vEsc,
        speed = speed,
        escape_remaining = math.max(vEsc - speed, 0),
        escape_state = if bit32.btest(flags, Sim.ESCAPED)
            then "escaped"
            elseif bit32.btest(flags, Sim.ESCAPING) then "escaping"
            else "bound",
        detach = if snap then snap.detach else 0,
        sphere_of_influence = world().sphereOfInfluence,
        edits = Client.terrain.rev,
        sun_dir = (self:sun()),
    }
end

return StreamWorld
