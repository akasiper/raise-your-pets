-- Compiled from Luau: ServerStorage/Modules/MemoryCache.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- MemoryStoreService cache in front of ProfileStore.
-- Permanent records live in ProfileStore. MemoryStore HashMap TTL max is 45 days
-- (3_888_000 seconds); that is the default cache lifetime for this game.

local MemoryStoreService = game:GetService("MemoryStoreService")

local MemoryCache = {}

-- Roblox MemoryStore expiration maximum: 45 days.
local MAX_TTL = 3888000
local DEFAULT_TTL = MAX_TTL

local maps: { [string]: MemoryStoreHashMap } = {}

local function hashMap(name: string): MemoryStoreHashMap
	local existing = maps[name]
	if existing then
		return existing
	end
	local created = MemoryStoreService:GetHashMap(name)
	maps[name] = created
	return created
end

function MemoryCache.get(mapName: string, key: string): any?
	local ok, value = pcall(function()
		return hashMap(mapName):GetAsync(key)
	end)
	if ok then
		return value
	end
	warn(`[MemoryCache] GetAsync {mapName}/{key} failed: {value}`)
	return nil
end

function MemoryCache.set(mapName: string, key: string, value: any, ttlSeconds: number?): boolean
	local ttl = math.clamp(ttlSeconds or DEFAULT_TTL, 1, MAX_TTL)
	local ok, err = pcall(function()
		hashMap(mapName):SetAsync(key, value, ttl)
	end)
	if not ok then
		warn(`[MemoryCache] SetAsync {mapName}/{key} failed: {err}`)
		return false
	end
	return true
end

function MemoryCache.remove(mapName: string, key: string): boolean
	local ok, err = pcall(function()
		hashMap(mapName):RemoveAsync(key)
	end)
	if not ok then
		warn(`[MemoryCache] RemoveAsync {mapName}/{key} failed: {err}`)
		return false
	end
	return true
end

MemoryCache.MAX_TTL = MAX_TTL
MemoryCache.DEFAULT_TTL = DEFAULT_TTL

return MemoryCache
