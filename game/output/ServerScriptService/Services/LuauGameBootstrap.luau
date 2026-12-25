-- Compiled from Luau: ServerScriptService/Services/LuauGameBootstrap.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Luau source compiled into ServerScriptService/Services
local LuauGameBootstrap = {}

function LuauGameBootstrap.start(worldName: string)
	print("Luau compiler mapped into ServerScriptService for " .. worldName)
	return "luau-boot:" .. worldName
end

return LuauGameBootstrap
