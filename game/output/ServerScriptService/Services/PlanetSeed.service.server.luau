-- Compiled from Luau: ServerScriptService/Services/PlanetSeed.service.server.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- PlanetSeed — picks a fresh random planet seed when the server starts and publishes it as
-- the Workspace "PlanetSeed" attribute, so every player in this server shares one planet.
-- Range matches LensRenderer.Planet.MAX_SEED (0 .. 2147483647); players can still switch
-- seeds locally from the Planet settings panel.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local log = require(
    ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Libs"):WaitForChild("ChannelLog")
).scope("PlanetSeed")

local MAX_SEED = 2147483647

local preset = workspace:GetAttribute("PlanetSeed")
if preset == nil then
    workspace:SetAttribute("PlanetSeed", Random.new():NextInteger(0, MAX_SEED))
end
log.emit("terrain", "planet_seed", {
    seed = workspace:GetAttribute("PlanetSeed"),
    source = if preset == nil then "random" else "preset",
})
