-- Compiled from Luau: ReplicatedStorage/Shared/LensPredict/View.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!optimize 2
-- LensPredict.View: a predicted state in the shape the Lens Renderer already draws (a
-- LensStream.Sim snapshot: positions, rotations, camera rig, HUD numbers), written into a table
-- the caller reuses.

local Ground = require(script.Parent.Ground)
local Motion = require(script.Parent.Motion)

local View = {}

-- PlayerSim flag bits (LensStream.Sim).
local GROUNDED, FREEFALL, ON_SHIP, BOOSTING, SHIFT_LOCK = 1, 2, 4, 8, 16
local ESCAPING, ESCAPED, NEAR_SHIP, UP_LOCKED, HAS_SHIP, RESTING = 32, 64, 256, 512, 1024, 2048
local GEAR = 4096

export type View = { [string]: any }

-- Lumina `facing_quat`: forward laid flat across `up`, as a rotation (forward = -Z).
local function facing(fx: number, fy: number, fz: number, ux: number, uy: number, uz: number)
    fx, fy, fz = Motion.transport(fx, fy, fz, ux, uy, uz)
    local forward, up = Vector3.new(fx, fy, fz), Vector3.new(ux, uy, uz)
    return CFrame.fromMatrix(Vector3.zero, forward:Cross(up), up, -forward)
end

function View.new(): View
    return { ship = {} }
end

-- What other players see of state `s`: the avatar and its ship, without the camera.
function View.pose(s: any, t: any, out: View)
    local ux, uy, uz = Motion.playerUp(s)
    out.x, out.y, out.z = s.px, s.py, s.pz
    out.pos = Vector3.new(s.px, s.py, s.pz)
    out.vel = Vector3.new(s.vx, s.vy, s.vz)
    out.rot = facing(s.faceX, s.faceY, s.faceZ, ux, uy, uz)
    out.squash = s.squash
    out.gear = s.gear
    local sx, sy, sz = Motion.shipUp(s)
    local ship = out.ship
    ship.pos = Vector3.new(s.shipX, s.shipY, s.shipZ)
    ship.vel = Vector3.new(s.shipVx, s.shipVy, s.shipVz)
    ship.rot = facing(s.shipFx, s.shipFy, s.shipFz, sx, sy, sz)
        * CFrame.Angles(s.pitch, 0, s.bank - s.roll)
    ship.thrust = s.thrust
    out.ballPos = Vector3.new(s.ballX, s.ballY, s.ballZ)
    local near = t.props ~= false
        and not s.piloted
        and (out.pos - ship.pos).Magnitude < Motion.SHIP_BOARD
    out.flags = (if s.grounded then GROUNDED elseif s.piloted then 0 else FREEFALL)
        + (if s.piloted then ON_SHIP else 0)
        + (if s.piloted and s.boosting then BOOSTING else 0)
        + (if s.shiftLock then SHIFT_LOCK else 0)
        + (if s.escape == Motion.ESCAPING then ESCAPING else 0)
        + (if s.escape == Motion.ESCAPED then ESCAPED else 0)
        + (if near then NEAR_SHIP else 0)
        + (if s.upLocked then UP_LOCKED else 0)
        + (if t.props ~= false then HAS_SHIP else 0)
        + (if s.resting then RESTING else 0)
        + (s.gear - 1) * GEAR
end

-- Everything the renderer draws of the player's own state `s` on terrain `t`.
function View.write(s: any, t: any, out: View)
    View.pose(s, t, out)
    local ux, uy, uz = Motion.playerUp(s)
    out.camRot = facing(s.basisX, s.basisY, s.basisZ, ux, uy, uz)
    out.viewYaw = s.yaw
    out.camPitch, out.camDist = s.camPitch, s.camDist
    local fx, fy, fz = Motion.transport(s.basisX, s.basisY, s.basisZ, ux, uy, uz)
    local back, rise = -math.cos(s.camPitch), math.sin(s.camPitch)
    local tx, ty, tz =
        s.px + ux * Motion.EYE_UP, s.py + uy * Motion.EYE_UP, s.pz + uz * Motion.EYE_UP
    local dx, dy, dz = fx * back + ux * rise, fy * back + uy * rise, fz * back + uz * rise
    local reach = Ground.cameraReach(t, tx, ty, tz, dx, dy, dz, s.camDist)
    out.camAllowed = reach
    local ex, ey, ez = tx + dx * reach, ty + dy * reach, tz + dz * reach
    out.atmosphere = Motion.atmosphere(t, math.sqrt(ex * ex + ey * ey + ez * ez))
    out.detach, out.speedFx = s.detach, s.speedFx
    out.speed, out.escapeVelocity, out.gravity = s.speed, s.escapeVelocity, s.gravity
end

-- Blend of two views (`f` 0 = a, 1 = b) into `out`. Yes / no facts (flags, gear) come from `b`:
-- boarding or jumping shows the frame it is pressed.
function View.mix(a: View, b: View, f: number, out: View)
    out.x, out.y, out.z = a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, a.z + (b.z - a.z) * f
    out.pos = Vector3.new(out.x, out.y, out.z)
    out.vel = a.vel:Lerp(b.vel, f)
    out.rot = a.rot:Lerp(b.rot, f)
    out.camRot = a.camRot:Lerp(b.camRot, f)
    out.viewYaw = a.viewYaw + ((b.viewYaw - a.viewYaw + 32768) % 65536 - 32768) * f
    out.camPitch = a.camPitch + (b.camPitch - a.camPitch) * f
    out.camDist = a.camDist + (b.camDist - a.camDist) * f
    out.camAllowed = a.camAllowed + (b.camAllowed - a.camAllowed) * f
    out.squash = a.squash + (b.squash - a.squash) * f
    out.detach = a.detach + (b.detach - a.detach) * f
    out.speedFx = a.speedFx + (b.speedFx - a.speedFx) * f
    out.atmosphere = a.atmosphere + (b.atmosphere - a.atmosphere) * f
    out.speed = a.speed + (b.speed - a.speed) * f
    out.escapeVelocity = a.escapeVelocity + (b.escapeVelocity - a.escapeVelocity) * f
    out.gravity = a.gravity + (b.gravity - a.gravity) * f
    out.gear, out.flags = b.gear, b.flags
    local sa, sb, ship = a.ship, b.ship, out.ship
    ship.pos = sa.pos:Lerp(sb.pos, f)
    ship.vel = sa.vel:Lerp(sb.vel, f)
    ship.rot = sa.rot:Lerp(sb.rot, f)
    ship.thrust = sa.thrust + (sb.thrust - sa.thrust) * f
    out.ballPos = a.ballPos:Lerp(b.ballPos, f)
end

-- View `a` moved by (dx, dy, dz) into `out`.
function View.shift(a: View, dx: number, dy: number, dz: number, out: View)
    out.x, out.y, out.z = a.x + dx, a.y + dy, a.z + dz
    out.pos = Vector3.new(out.x, out.y, out.z)
    out.vel, out.rot, out.camRot, out.viewYaw = a.vel, a.rot, a.camRot, a.viewYaw
    out.camPitch, out.camDist, out.camAllowed = a.camPitch, a.camDist, a.camAllowed
    out.squash, out.detach, out.speedFx = a.squash, a.detach, a.speedFx
    out.atmosphere, out.speed = a.atmosphere, a.speed
    out.escapeVelocity, out.gravity = a.escapeVelocity, a.gravity
    out.gear, out.flags, out.ballPos = a.gear, a.flags, a.ballPos
    local from, ship = a.ship, out.ship
    ship.pos, ship.vel, ship.rot, ship.thrust = from.pos, from.vel, from.rot, from.thrust
end

-- The avatar's scale for a squash value (Lumina `prop_poses`).
function View.playerScale(squash: number): Vector3
    local wide = 0.7 * (1 + squash * 0.5)
    return Vector3.new(wide, 1.05 * (1 - squash), wide)
end

return View
