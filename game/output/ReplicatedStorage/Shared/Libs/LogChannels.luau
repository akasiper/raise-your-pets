-- Compiled from Luau: ReplicatedStorage/Shared/Libs/LogChannels.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Compiled with roblox-ts v3.0.0
--[[
	*
	 * Typed access to Shared/Libs/ChannelLog (Luau) for roblox-ts code.
	 *
	 * Channels: terrain, physics, render, input, net, server, data, ui.
	 * Level: ReplicatedStorage attribute AW_LOG_LEVEL ("hot" | "calm" (default) | "info" | "warn" | "error").
	 * Channels: ReplicatedStorage attribute AW_LOG_CHANNELS (comma list; "" or "all" = every channel).
	 
]]
local function channelLog(component)
	local libs = game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Libs")
	local mod = require(libs:WaitForChild("ChannelLog"))
	return mod.scope(component)
end
return {
	channelLog = channelLog,
}
