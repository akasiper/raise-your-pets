-- Compiled from Luau: ReplicatedStorage/Shared/Libs/MetadataFactEmitter.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--!strict
--[[
	Thin fact emitter: Main -> Metadata POST /events/ingest (HttpService).
	Main never publishes to Kafka. Metadata owns Kafka fan-out and writes decisions
	back to Open Cloud (SiperDecisions). DecisionReader caches those in MemoryStore.

	Facts are small, past-tense, idempotent (eventId) records. Do NOT call this from
	hot per-tick paths; batch/aggregate first (e.g. daily tick, bond completed).
]]

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Endpoints = require(Shared:WaitForChild("Constants"):WaitForChild("MetadataEndpoints"))
local PartnerEpi = require(Shared:WaitForChild("Partner"):WaitForChild("PartnerEpi"))

local FACT_SCHEMA = "aw.fact.v1"
local FACT_MAX_ATTEMPTS = 2
local METADATA_API_BASE = Endpoints.METADATA_API_BASE
local METADATA_PATHS = Endpoints.METADATA_PATHS
local REQUEST_TIMEOUT_SECONDS = Endpoints.REQUEST_TIMEOUT_SECONDS

export type FactEnvelope = {
    schema: string?,
    topicHint: string,
    type: string,
    eventId: string?,
    at: number?,
    source: string,
    payload: { [string]: any },
}

export type FactEmitResult = {
    ok: boolean,
    statusCode: number,
    eventId: string,
    error: string?,
}

local MetadataFactEmitter = {}
MetadataFactEmitter.__index = MetadataFactEmitter

local function joinUrl(baseUrl: string, pathName: string): string
    local normalizedBase = baseUrl
    if string.sub(normalizedBase, -1) == "/" then
        normalizedBase = string.sub(normalizedBase, 1, -2)
    end
    return `{normalizedBase}{pathName}`
end

function MetadataFactEmitter.new(config: { baseUrl: string?, authToken: string? }?)
    local self = setmetatable({}, MetadataFactEmitter)
    local cfg = config or {}
    self.baseUrl = cfg.baseUrl or METADATA_API_BASE
    self.authToken = cfg.authToken
    return self
end

function MetadataFactEmitter:emitFact(envelope: FactEnvelope): FactEmitResult
    local eventId = envelope.eventId or HttpService:GenerateGUID(false)
    local body = {
        schema = envelope.schema or FACT_SCHEMA,
        topicHint = envelope.topicHint,
        type = envelope.type,
        eventId = eventId,
        at = envelope.at or os.time(),
        source = envelope.source,
        payload = envelope.payload,
        epi = PartnerEpi.epiId(),
    }

    local encodeOk, encoded = pcall(HttpService.JSONEncode, HttpService, body)
    if not encodeOk then
        return { ok = false, statusCode = 0, eventId = eventId, error = tostring(encoded) }
    end

    local headers = PartnerEpi.withEpiHeader({ ["Content-Type"] = "application/json" })
    if typeof(self.authToken) == "string" and self.authToken ~= "" then
        headers.Authorization = `Bearer {self.authToken}`
    end

    local lastError = "request failed"
    local statusCode = 0
    for attempt = 0, FACT_MAX_ATTEMPTS - 1 do
        local ok, response = pcall(function()
            return HttpService:RequestAsync({
                Url = joinUrl(self.baseUrl, METADATA_PATHS.eventsIngest),
                Method = "POST",
                Headers = headers,
                Body = encoded :: string,
            })
        end)
        if not ok then
            lastError = tostring(response)
            task.wait(math.min(2 ^ attempt, REQUEST_TIMEOUT_SECONDS))
            continue
        end
        local http = response :: any
        statusCode = http.StatusCode
        if http.Success then
            return { ok = true, statusCode = statusCode, eventId = eventId }
        end
        lastError = `HTTP {http.StatusCode}: {http.StatusMessage}`
        if http.StatusCode < 500 then
            break
        end
        task.wait(math.min(2 ^ attempt, REQUEST_TIMEOUT_SECONDS))
    end

    return { ok = false, statusCode = statusCode, eventId = eventId, error = lastError }
end

function MetadataFactEmitter:emitFactAsync(
    envelope: FactEnvelope,
    onDone: ((FactEmitResult) -> ())?
)
    task.spawn(function()
        local result = self:emitFact(envelope)
        if not result.ok then
            warn(`[MetadataFactEmitter] {envelope.type} failed: {result.error}`)
        end
        if onDone then
            onDone(result)
        end
    end)
end

MetadataFactEmitter.FACT_SCHEMA = FACT_SCHEMA

return MetadataFactEmitter
