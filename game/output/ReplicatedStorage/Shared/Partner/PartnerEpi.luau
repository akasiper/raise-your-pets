-- Compiled from Luau: ReplicatedStorage/Shared/Partner/PartnerEpi.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- Thin helpers around ReplicatedStorage.Shared.Partner.Epi.
-- Raise Your Pets EPI `EPI_SIPER_STUDIOS_RYP_1` (wire value `raise-your-pets`).

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Epi = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Partner"):WaitForChild("Epi"))

local function epiId(): string
	return Epi.current
end

local function withEpiHeader(headers: { [string]: string }): { [string]: string }
	headers[Epi.HEADER] = Epi.current
	return headers
end

local function stampEpiJson(body: string?): string?
	return Epi.stampJson(body)
end

return table.freeze({
	epiId = epiId,
	withEpiHeader = withEpiHeader,
	stampEpiJson = stampEpiJson,
})
