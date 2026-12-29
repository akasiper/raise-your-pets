-- Compiled from Luau: ReplicatedStorage/Shared/LensRenderer/init.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!optimize 2
-- LensRenderer: the Experiences Playground renderer (Lens Renderer), owned by this repo.
--
-- 3D + depth live here; a presenting client's EditableImage is present-only.
-- Clients send input, call `render`, and write the returned RGBA buffer as-is.
-- They never build geometry, choose colours or place entities.
--
-- Separate from Lumina's Rust Lens Editor (siper-studios-lumina-engine
-- WebAssembly/Rust/src/lens); the two are not kept in sync.

local Comic = require(script.Comic)
local ComicFx = require(script.ComicFx)
local PlanetBands = require(script.PlanetBands)
local PlanetDraw = require(script.PlanetDraw)
local StreamWorld = require(script.StreamWorld)
local Version = require(script.Parent.Version)

local LensRenderer = {}
LensRenderer.VERSION = Version -- experiences-playground.lensRenderer.version metadata only
LensRenderer.Comic = Comic
LensRenderer.ComicFx = ComicFx
LensRenderer.PlanetBands = PlanetBands
LensRenderer.PlanetDraw = PlanetDraw

-- Planet session: draws the world Lumina streams (terrain, props, particles, snapshots)
-- with comic shading. Every simulated or generated value comes from Lumina.
local PlanetSession = {}
PlanetSession.__index = PlanetSession

export type PlanetSession = typeof(setmetatable(
    {} :: {
        width: number,
        height: number,
        world: any,
        target: Comic.Target,
        published: { [string]: any },
        publishedFar: { far: any? },
    },
    PlanetSession
))

function LensRenderer.newPlanetSession(width: number, height: number): PlanetSession
    local world = StreamWorld.new()
    return setmetatable({
        width = width,
        height = height,
        world = world,
        target = Comic.newTarget(width, height),
        published = {},
        publishedFar = {},
    }, PlanetSession)
end

-- One input sample, sent to Lumina (the simulation runs there).
function PlanetSession.sendInput(self: PlanetSession, input: any, dt: number)
    self.world:sendInput(input, dt)
end

function PlanetSession.render(self: PlanetSession): (buffer, any)
    if not self.target then
        self.target = Comic.newTarget(self.width, self.height)
    end
    local info = self.world:render(self.target)
    return self.target.rgba, info
end

-- Changes the render resolution (dynamic resolution); streamed world and meshes are kept.
-- The single-thread target is rebuilt on the next render() (band pools never need it).
-- Band workers must be recreated at the new size (then call resetBands).
function PlanetSession.resize(self: PlanetSession, width: number, height: number)
    if width == self.width and height == self.height then
        return
    end
    self.width = width
    self.height = height
    self.target = nil :: any
end

-- Band workers keep each prop's triangles and its latest vertices / light (Worker.render
-- fills them back in), so the per-frame view only carries what changed since `sent` (prop id
-- -> tables last sent): a parked ship or a resting cube costs nothing per frame.
local function slimProps(sent: { [number]: any }, view: any)
    local slim = table.create(#view.props)
    for i, p in view.props do
        local last = sent[p.id]
        if not last then
            last = {}
            sent[p.id] = last
        end
        local entry: any =
            { id = p.id, vertCount = p.vertCount, albedo = p.albedo, albedos = p.albedos }
        if not last.sent or last.tris ~= p.tris or last.mats ~= p.mats then
            entry.shape = { tris = p.tris, mats = p.mats }
            last.tris, last.mats = p.tris, p.mats
        end
        if not last.sent or last.verts ~= p.verts or last.light ~= p.light then
            entry.verts, entry.light = p.verts, p.light
            last.verts, last.light = p.verts, p.light
        end
        last.sent = true
        slim[i] = entry
    end
    view.props = slim
    return view
end

-- Parallel path: mesh changes since the last call (send to every band worker first) and
-- this frame's view (send to every worker; each returns its band from Worker.render).
function PlanetSession.bandFrame(self: PlanetSession): (any, PlanetDraw.View)
    self.world.frameId += 1
    local update = self.world:meshUpdate(self.published, self.publishedFar)
    local sent = (self :: any).publishedProps
    if not sent then
        sent = {}
        (self :: any).publishedProps = sent
    end
    return update, slimProps(sent, self.world:buildView(self.width, self.height))
end

-- Same as bandFrame for a pool that tracks what its own workers hold (`state` starts as
-- { published = {}, publishedFar = {} }) at its own size, so an old and a new pool can run
-- side by side while the resolution changes.
function PlanetSession.bandFrameFor(
    self: PlanetSession,
    state: {
        published: { [string]: any },
        publishedFar: { far: any? },
        props: any?,
    },
    width: number,
    height: number
): (any, PlanetDraw.View)
    self.world.frameId += 1
    local update = self.world:meshUpdate(state.published, state.publishedFar)
    local sent = state.props
    if not sent then
        sent = {}
        state.props = sent
    end
    return update, slimProps(sent, self.world:buildView(width, height))
end

-- GPU path: mesh changes since `state` last saw them (same packet as bandFrameFor, no
-- software view) plus the camera / props / sun for the host renderer.
function PlanetSession.meshUpdateFor(
    self: PlanetSession,
    state: {
        published: { [string]: any },
        publishedFar: { far: any? },
    }
): any
    return self.world:meshUpdate(state.published, state.publishedFar)
end

-- { piloted, boosting, near (close enough to board), speed, gear, gearMult, gearCount,
-- cruiseSpeed, maxSpeed (boosted top speed at the current gear), gears } for host prompts.
function PlanetSession.shipStatus(self: PlanetSession): any
    return self.world:shipStatus()
end

function PlanetSession.gpuView(self: PlanetSession): any
    return self.world:gpuView()
end

-- Forget what band workers hold (call when workers are recreated).
function PlanetSession.resetBands(self: PlanetSession)
    table.clear(self.published)
    self.publishedFar.far = nil
    (self :: any).publishedProps = nil
end

-- Frame pixel -> view ray (eye, unit direction) for the terraform brush.
function PlanetSession.pickRay(self: PlanetSession, px: number, py: number): (Vector3, Vector3)
    local eye, look, worldUp = self.world:cameraPose()
    local f = (look - eye).Unit
    local rgt = f:Cross(worldUp).Unit
    local u = rgt:Cross(f)
    local tanY = math.tan(math.rad(70) * 0.5)
    local tanX = tanY * self.width / self.height
    local nx = (px / self.width * 2 - 1) * tanX
    local ny = (1 - py / self.height * 2) * tanY
    return eye, (f + rgt * nx + u * ny).Unit
end

-- Terraform where the ray first hits terrain (Lumina ray-marches and edits the shared planet).
function PlanetSession.terraformRay(
    self: PlanetSession,
    eye: Vector3,
    dir: Vector3,
    add: boolean,
    brush: number?
)
    self.world:requestTerraform(eye, dir, add, brush)
end

-- Shading style for the software renderer: "comic" (halftone + hatching) or "cel".
function PlanetSession.setStyle(self: PlanetSession, style: string)
    self.world:setStyle(style)
end

-- Comic effect flags (all on by default): krackle (Kirby krackle on every particle and the
-- sun corona), speedLines (ink streaks while moving fast). Missing keys keep their value.
function PlanetSession.setEffects(self: PlanetSession, fx: { [string]: boolean })
    self.world:setEffects(fx)
end

function PlanetSession.getEffects(self: PlanetSession): { [string]: boolean }
    return self.world:getEffects()
end

-- Comic print effects (all on by default): hueShift, benDay, misregister, stipple, contour,
-- grain, rim. Takes a table of names -> booleans (others unchanged) or a Comic.SHADE_* mask.
function PlanetSession.setShading(self: PlanetSession, flags: any)
    self.world:setShading(flags)
end

function PlanetSession.getShading(self: PlanetSession): { [string]: boolean }
    return self.world:getShading()
end

function PlanetSession.getSettings(self: PlanetSession)
    return self.world:getSettings()
end

function PlanetSession.setSettings(self: PlanetSession, settings: any)
    self.world:setSettings(settings)
end

function PlanetSession.presets(self: PlanetSession)
    return self.world:presets()
end

function PlanetSession.stats(self: PlanetSession)
    return self.world:stats()
end

function PlanetSession.lookVector(self: PlanetSession): Vector3
    return self.world:lookVector()
end

return LensRenderer
