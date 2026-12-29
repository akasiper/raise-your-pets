-- Compiled from Luau: ServerScriptService/Services/LensRenderer.service.server.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Starts the server side of the Lens Renderer when LensConfig.ENABLED is true. Both scripts below
-- are disabled in the place (their .meta.json files in game/output), so without this they never run.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Constants = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants")
local LensConfig = require(Constants:WaitForChild("LensConfig"))

if LensConfig.ENABLED then
    for _, name in { "PlanetSeed.service", "LensStreamRelay.service" } do
        local service = script.Parent:WaitForChild(name) :: Script
        service.Enabled = true
    end
end
