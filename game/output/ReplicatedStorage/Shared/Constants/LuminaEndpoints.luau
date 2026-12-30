-- Compiled from Luau: ReplicatedStorage/Shared/Constants/LuminaEndpoints.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Public Lumina Engine host. Raise Your Pets may call Lumina for animal/world
-- events, and for the Lens Renderer while LensConfig.ENABLED is true.
local LUMINA_API_BASE = "https://lumina-engine-prod.siperstudios.com"
local LUMINA_WEB_BASE = LUMINA_API_BASE
local LUMINA_LOCAL_BASE = LUMINA_WEB_BASE

local LUMINA_PATHS = {
	health = "/healthz",
	physicsObject = function(assetId: string)
		return `/api/lumina/physics/objects/{assetId}`
	end,
	physicsCompute = "/api/lumina/physics/compute",
	entitySync = function(entityId: string)
		return `/api/lumina/entities/{entityId}/sync`
	end,
}

return table.freeze({
	LUMINA_API_BASE = LUMINA_API_BASE,
	LUMINA_WEB_BASE = LUMINA_WEB_BASE,
	LUMINA_LOCAL_BASE = LUMINA_LOCAL_BASE,
	LUMINA_PATHS = LUMINA_PATHS,
	LUMINA_REQUEST_TIMEOUT_SECONDS = 8,
	LUMINA_MAX_RETRIES = 3,
})
