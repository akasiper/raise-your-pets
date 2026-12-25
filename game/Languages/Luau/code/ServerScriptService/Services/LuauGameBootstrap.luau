-- Luau source compiled into ServerScriptService/Services
local LuauGameBootstrap = {}

function LuauGameBootstrap.start(worldName: string)
	print("Luau compiler mapped into ServerScriptService for " .. worldName)
	return "luau-boot:" .. worldName
end

return LuauGameBootstrap
