-- Compiled from Luau: ReplicatedStorage/Shared/Constants/MetadataEndpoints.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Public Metadata Engine host. Never localhost.
local METADATA_API_BASE = "https://metadata-engine.experiences.siperstudios.com"
local METADATA_LOCAL_BASE = METADATA_API_BASE

local RAISE_YOUR_PETS_HOSTS = table.freeze({
	metadata = "https://metadata-engine.experiences.siperstudios.com",
	luminaEngine = "https://lumina-engine.experiences.siperstudios.com",
})

local METADATA_PATHS = {
	health = "/health",
	ready = "/ready",
	collection = "/api/v1/metadata",
	byId = function(id: string)
		return `/api/v1/metadata/{id}`
	end,
	portrait = "/api/v1/metadata/portrait",
	eventsIngest = "/events/ingest",
	eventsDecision = function(speciesOrClass: string)
		return `/events/decisions/{speciesOrClass}`
	end,
	assetById = function(assetId: string)
		return `/api/assets/{assetId}`
	end,
}

return table.freeze({
	METADATA_API_BASE = METADATA_API_BASE,
	METADATA_LOCAL_BASE = METADATA_LOCAL_BASE,
	RAISE_YOUR_PETS_HOSTS = RAISE_YOUR_PETS_HOSTS,
	METADATA_PATHS = METADATA_PATHS,
	FETCH_INTERVAL_SECONDS = 1,
	REQUEST_TIMEOUT_SECONDS = 8,
	MAX_RETRIES = 3,
})
