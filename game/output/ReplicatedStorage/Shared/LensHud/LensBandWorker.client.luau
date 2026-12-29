-- Compiled from Luau: ReplicatedStorage/Shared/LensHud/LensBandWorker.client.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- One LensRenderer band worker. LensBands clones this template into an Actor under
-- PlayerScripts (the template itself never runs from ReplicatedStorage). It mirrors the
-- planet meshes and renders rows [Y0, Y1) of every frame in parallel.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local actor = script:GetActor()
if not actor then
    return
end

local LensRenderer =
    require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("LensRenderer")) :: any
local done = (actor.Parent :: Instance):WaitForChild("Done") :: BindableEvent
local index = actor:GetAttribute("Index") :: number
local worker = LensRenderer.PlanetBands.newWorker(
    actor:GetAttribute("Width") :: number,
    actor:GetAttribute("Height") :: number,
    actor:GetAttribute("Y0") :: number,
    actor:GetAttribute("Y1") :: number
)

actor:BindToMessageParallel("frame", function(frameId: number, packet: buffer)
    local started = os.clock()
    local frame = LensRenderer.PlanetBands.unpack(packet)
    worker:apply(frame.u)
    local rows, info = worker:render(frame.v)
    local finished = os.clock()
    local ms = (finished - started) * 1000
    task.synchronize()
    -- Plain numbers: an event argument table costs far more to hand back than the values.
    done:Fire(
        "band",
        index,
        frameId,
        rows,
        ms,
        info.geometryMs,
        info.resolveMs,
        info.triangles,
        info.fragments,
        started,
        finished
    )
end)

done:Fire("ready", index)
