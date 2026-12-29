-- Compiled from Luau: ReplicatedStorage/Shared/Constants/ExperienceHosts.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Lumina hosts under the names the shared Lens Renderer files use. The address itself lives in
-- LuminaEndpoints.
local LuminaEndpoints = require(script.Parent:WaitForChild("LuminaEndpoints"))

local function luminaBase(): string
    return LuminaEndpoints.LUMINA_API_BASE
end

local function luminaWsBase(): string
    return (string.gsub(LuminaEndpoints.LUMINA_API_BASE, "^http", "ws"))
end

return table.freeze({
    luminaBase = luminaBase,
    luminaApiBase = luminaBase,
    luminaWsBase = luminaWsBase,
})
