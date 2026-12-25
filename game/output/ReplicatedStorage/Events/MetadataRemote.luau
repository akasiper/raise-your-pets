-- Compiled from Luau: ReplicatedStorage/Events/MetadataRemote.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Simple RemoteEvent fallback for metadata portrait pushes (no Packet dependency).
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local function getMetadataUpdatedRemote(): RemoteEvent
	local events = ReplicatedStorage:FindFirstChild("Events")
	if events == nil then
		events = Instance.new("Folder")
		events.Name = "Events"
		events.Parent = ReplicatedStorage
	end
	local remote = events:FindFirstChild("MetadataUpdated")
	if remote == nil then
		remote = Instance.new("RemoteEvent")
		remote.Name = "MetadataUpdated"
		remote.Parent = events
	end
	return remote :: RemoteEvent
end

return {
	getMetadataUpdatedRemote = getMetadataUpdatedRemote,
}
