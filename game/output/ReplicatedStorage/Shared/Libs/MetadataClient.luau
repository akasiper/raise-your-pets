-- Compiled from Luau: ReplicatedStorage/Shared/Libs/MetadataClient.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
-- HTTP client for the public Metadata Engine. Portrait / catalog reads only.
-- Animal facts go through MetadataFactEmitter; decisions return via DecisionReader.

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Endpoints = require(Shared:WaitForChild("Constants"):WaitForChild("MetadataEndpoints"))
local PartnerEpi = require(Shared:WaitForChild("Partner"):WaitForChild("PartnerEpi"))

local METADATA_API_BASE = Endpoints.METADATA_API_BASE
local METADATA_PATHS = Endpoints.METADATA_PATHS
local MAX_RETRIES = Endpoints.MAX_RETRIES
local REQUEST_TIMEOUT_SECONDS = Endpoints.REQUEST_TIMEOUT_SECONDS

export type MetadataClientResult = {
	ok: boolean,
	statusCode: number,
	data: any?,
	error: string?,
}

local MetadataClient = {}
MetadataClient.__index = MetadataClient

local function joinUrl(baseUrl: string, pathName: string): string
	local normalizedBase = baseUrl
	local normalizedPath = pathName
	if string.sub(normalizedBase, -1) == "/" then
		normalizedBase = string.sub(normalizedBase, 1, -2)
	end
	if string.sub(normalizedPath, 1, 1) ~= "/" then
		normalizedPath = `/{normalizedPath}`
	end
	return `{normalizedBase}{normalizedPath}`
end

function MetadataClient.new(config: { baseUrl: string?, authToken: string? }?)
	local self = setmetatable({}, MetadataClient)
	local cfg = config or {}
	self.baseUrl = cfg.baseUrl or METADATA_API_BASE
	self.authToken = cfg.authToken
	return self
end

function MetadataClient:_headers(hasBody: boolean): { [string]: string }
	local headers: { [string]: string } = {}
	if hasBody then
		headers["Content-Type"] = "application/json"
	end
	if typeof(self.authToken) == "string" and self.authToken ~= "" then
		headers.Authorization = `Bearer {self.authToken}`
	end
	return PartnerEpi.withEpiHeader(headers)
end

function MetadataClient:requestJson(pathName: string, method: string, body: string?): MetadataClientResult
	local lastError = "request failed"
	local statusCode = 0
	for attempt = 0, MAX_RETRIES - 1 do
		local ok, response = pcall(function()
			return HttpService:RequestAsync({
				Url = joinUrl(self.baseUrl, pathName),
				Method = method,
				Headers = self:_headers(body ~= nil),
				Body = if body then PartnerEpi.stampEpiJson(body) else nil,
			})
		end)
		if not ok then
			lastError = tostring(response)
			task.wait(math.min(2 ^ attempt, REQUEST_TIMEOUT_SECONDS))
			continue
		end
		local http = response :: any
		statusCode = http.StatusCode
		if not http.Success then
			lastError = `HTTP {http.StatusCode}: {http.StatusMessage}`
			if http.StatusCode >= 500 then
				task.wait(math.min(2 ^ attempt, REQUEST_TIMEOUT_SECONDS))
				continue
			end
			return { ok = false, statusCode = statusCode, error = lastError }
		end
		local decodeOk, decoded = pcall(HttpService.JSONDecode, HttpService, http.Body)
		if not decodeOk then
			return { ok = false, statusCode = statusCode, error = "invalid JSON from metadata-service" }
		end
		return { ok = true, statusCode = statusCode, data = decoded }
	end
	return { ok = false, statusCode = statusCode, error = lastError }
end

function MetadataClient:fetchPortrait(playerId: number): MetadataClientResult
	local body = HttpService:JSONEncode({ playerId = playerId })
	local result = self:requestJson(METADATA_PATHS.portrait, "POST", body)
	if result.ok and result.data then
		return result
	end
	local fallback = self:requestJson(`{METADATA_PATHS.collection}?playerId={playerId}`, "GET")
	if not fallback.ok or fallback.data == nil then
		return {
			ok = false,
			statusCode = fallback.statusCode,
			error = fallback.error or result.error or "portrait fetch failed",
		}
	end
	return fallback
end

function MetadataClient:getMetadata(id: string): MetadataClientResult
	return self:requestJson(METADATA_PATHS.byId(id), "GET")
end

function MetadataClient:listMetadata(): MetadataClientResult
	return self:requestJson(METADATA_PATHS.collection, "GET")
end

MetadataClient.DEFAULT_FETCH_INTERVAL = Endpoints.FETCH_INTERVAL_SECONDS

return MetadataClient
