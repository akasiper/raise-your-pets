-- Compiled from Luau: ServerScriptService/Services/PetProfileService.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Player pet profiles. Permanent storage is ProfileStore; MemoryStore caches the
-- live session snapshot so other servers can read a recent copy.

local Players = game:GetService("Players")
local ServerStorage = game:GetService("ServerStorage")

local ProfileStore = require(ServerStorage:WaitForChild("Modules"):WaitForChild("ProfileStore"))
local MemoryCache = require(ServerStorage:WaitForChild("Modules"):WaitForChild("MemoryCache"))

local STORE_NAME = "RaiseYourPetsPlayers"
local CACHE_MAP = "RaiseYourPetsPlayers"
local TEMPLATE = {
	pets = {},
	activePetId = "",
	speciesDiscovered = {},
	updatedAt = 0,
}

local PlayerStore = ProfileStore.New(STORE_NAME, TEMPLATE)

local PetProfileService = {}

local sessions: { [Player]: any } = {}

local function cacheKey(userId: number): string
	return `player_{userId}`
end

function PetProfileService.get(player: Player)
	local profile = sessions[player]
	if profile then
		return profile.Data
	end
	return MemoryCache.get(CACHE_MAP, cacheKey(player.UserId))
end

function PetProfileService.load(player: Player)
	local profile = PlayerStore:StartSessionAsync(`player_{player.UserId}`, {
		Cancel = function()
			return player.Parent ~= Players
		end,
	})
	if profile == nil then
		player:Kick("Could not load pet profile. Please rejoin.")
		return nil
	end
	profile:AddUserId(player.UserId)
	profile:Reconcile()
	profile.OnSessionEnd:Connect(function()
		sessions[player] = nil
		if player.Parent == Players then
			player:Kick("Pet profile session ended. Please rejoin.")
		end
	end)
	if player.Parent ~= Players then
		profile:EndSession()
		return nil
	end
	sessions[player] = profile
	profile.Data.updatedAt = os.time()
	MemoryCache.set(CACHE_MAP, cacheKey(player.UserId), profile.Data, MemoryCache.MAX_TTL)
	return profile.Data
end

function PetProfileService.release(player: Player)
	local profile = sessions[player]
	if profile then
		profile.Data.updatedAt = os.time()
		MemoryCache.set(CACHE_MAP, cacheKey(player.UserId), profile.Data, MemoryCache.MAX_TTL)
		profile:EndSession()
		sessions[player] = nil
	end
end

function PetProfileService.start()
	for _, player in Players:GetPlayers() do
		task.spawn(PetProfileService.load, player)
	end
	Players.PlayerAdded:Connect(function(player)
		PetProfileService.load(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		PetProfileService.release(player)
	end)
end

return PetProfileService
