-- Compiled from Luau: ServerScriptService/Services/RaiseYourPetsBootstrap.server.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Raise Your Pets server bootstrap: pet profiles, species records, decision reader.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Epi = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Partner"):WaitForChild("Epi"))
local Endpoints = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants"):WaitForChild("MetadataEndpoints"))

local Services = ServerScriptService:WaitForChild("Services")
local PetProfileService = require(Services:WaitForChild("PetProfileService"))
local DecisionReader = require(Services:WaitForChild("DecisionReader"))
local LuauGameBootstrap = require(Services:WaitForChild("LuauGameBootstrap"))

print(`[RaiseYourPets] epi={Epi.current} metadata={Endpoints.METADATA_API_BASE}`)
-- Facts must reach Metadata so PSA / Discord / decisions keep flowing.
if ServerScriptService:GetAttribute("AWFactEmitterEnabled") == nil then
	ServerScriptService:SetAttribute("AWFactEmitterEnabled", true)
end
LuauGameBootstrap.start("RaiseYourPets")
PetProfileService.start()
DecisionReader.start({ pollSeconds = 60, useMessaging = true })
