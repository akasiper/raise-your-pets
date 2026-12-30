-- Compiled from Luau: ReplicatedStorage/Shared/Constants/Environment.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- The shared LensViewport asks this module whether it may run here. The Playground answers by
-- Roblox universe; Raise Your Pets is one experience and answers with its switch, LensConfig.
local LensConfig = require(script.Parent:WaitForChild("LensConfig"))

local Environment = {}

function Environment.IsDevClose(_self: any): boolean
    return LensConfig.ENABLED
end

function Environment.IsDevOpen(_self: any): boolean
    return LensConfig.ENABLED
end

return table.freeze({ default = Environment })
