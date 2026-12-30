-- Compiled from Luau: StarterPlayer/StarterPlayerScripts/Controllers/LensRenderer.controller.client.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Starts the Lens Renderer for this player when LensConfig.ENABLED is true. Nothing else loads it.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Constants = ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants")
local LensConfig = require(Constants:WaitForChild("LensConfig"))

if LensConfig.ENABLED then
    local ui = Workspace:WaitForChild("UI")
    require(ui:WaitForChild("LensViewport")).startLensViewport()
end
