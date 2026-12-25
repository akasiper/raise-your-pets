-- Compiled from Luau: ReplicatedStorage/Shared/Partner/Epi.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- EPI (Experience Partner Identifier): identifies Raise Your Pets on every call to
-- Lumina Engine and Metadata Engine. JSON bodies carry `epi`; binary bodies and
-- WebSocket connects carry the `X-Siper-EPI` header (and `epi=` on WebSocket URLs).
local HttpService = game:GetService("HttpService")

local EPI_SIPER_STUDIOS_RYP_1 = "raise-your-pets"
local HEADER = "X-Siper-EPI"
local FIELD = "epi"

local function stamp(body: { [string]: any }): { [string]: any }
	body[FIELD] = EPI_SIPER_STUDIOS_RYP_1
	return body
end

local function stampJson(body: string?): string?
	if body == nil or string.match(body, "^%s*{") == nil then
		return body
	end
	local ok, decoded = pcall(HttpService.JSONDecode, HttpService, body)
	if not ok or type(decoded) ~= "table" then
		return body
	end
	return HttpService:JSONEncode(stamp(decoded))
end

local function withHeader(headers: { [string]: string }?): { [string]: string }
	local out = headers or {}
	out[HEADER] = EPI_SIPER_STUDIOS_RYP_1
	return out
end

local function withQuery(url: string): string
	local sep = if string.find(url, "?", 1, true) then "&" else "?"
	return url .. sep .. "epi=" .. EPI_SIPER_STUDIOS_RYP_1
end

return table.freeze({
	EPI_SIPER_STUDIOS_RYP_1 = EPI_SIPER_STUDIOS_RYP_1,
	current = EPI_SIPER_STUDIOS_RYP_1,
	HEADER = HEADER,
	FIELD = FIELD,
	stamp = stamp,
	stampJson = stampJson,
	withHeader = withHeader,
	withQuery = withQuery,
})
