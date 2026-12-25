-- Compiled from Luau: ServerStorage/Modules/ProfileRecords.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- ProfileStore-backed records for non-player keys (species, decisions, ledgers).
-- Player pets use PetProfileService session locks. Global keys use GetAsync /
-- short StartSessionAsync writes so Open Cloud can still inspect DataStore keys.

local ServerStorage = game:GetService("ServerStorage")

local ProfileStore = require(ServerStorage:WaitForChild("Modules"):WaitForChild("ProfileStore"))
local MemoryCache = require(ServerStorage:WaitForChild("Modules"):WaitForChild("MemoryCache"))

local ProfileRecords = {}

local stores: { [string]: any } = {}

local function storeFor(storeName: string, template: { [string]: any }?)
	local existing = stores[storeName]
	if existing then
		return existing
	end
	local created = ProfileStore.New(storeName, template or {})
	stores[storeName] = created
	return created
end

function ProfileRecords.unwrap(value: any): any
	if typeof(value) == "table" and typeof(value.Data) == "table" and value.MetaData ~= nil then
		return value.Data
	end
	return value
end

function ProfileRecords.get(storeName: string, key: string, template: { [string]: any }?): any?
	local cached = MemoryCache.get(storeName, key)
	if cached ~= nil then
		return cached
	end
	local store = storeFor(storeName, template)
	local ok, profile = pcall(function()
		return store:GetAsync(key)
	end)
	if not ok then
		warn(`[ProfileRecords] GetAsync {storeName}/{key} failed: {profile}`)
		return nil
	end
	if profile == nil then
		return nil
	end
	local data = profile.Data
	if typeof(data) == "table" then
		MemoryCache.set(storeName, key, data)
	end
	return data
end

function ProfileRecords.save(storeName: string, key: string, data: { [string]: any }, template: { [string]: any }?): (boolean, string?)
	local store = storeFor(storeName, template)
	local ok, err = pcall(function()
		local profile = store:StartSessionAsync(key, { Steal = true })
		if profile == nil then
			error("StartSessionAsync returned nil")
		end
		profile.Data = data
		profile:EndSession()
	end)
	if not ok then
		warn(`[ProfileRecords] save {storeName}/{key} failed: {err}`)
		return false, tostring(err)
	end
	MemoryCache.set(storeName, key, data)
	return true, nil
end

return ProfileRecords
