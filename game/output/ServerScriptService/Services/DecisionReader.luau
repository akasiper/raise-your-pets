-- Compiled from Luau: ServerScriptService/Services/DecisionReader.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- DecisionReader: Main-side reader for Metadata decisions (siper.decision.v1 / aw.decision.v1).
--
-- Flow: Main emits thin facts -> Metadata POST /events/ingest -> Kafka/agents decide ->
-- Metadata writes decisions through Open Cloud (store `SiperDecisions`, legacy fallback
-- `AWDecisions`) -> this module caches them in MemoryStore and falls back to
-- ProfileStore / Open Cloud DataStore.
--
-- Key shape:   decision_{topic}_{speciesOrClass}      e.g. decision_species-pulse_wolf
--
-- Read-only: this module never writes decisions. Failures are pcall-guarded.

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local MessagingService = game:GetService("MessagingService")
local ServerStorage = game:GetService("ServerStorage")

local MemoryCache = require(ServerStorage:WaitForChild("Modules"):WaitForChild("MemoryCache"))
local ProfileRecords = require(ServerStorage:WaitForChild("Modules"):WaitForChild("ProfileRecords"))

local PRIMARY_STORE_NAME = "SiperDecisions"
local LEGACY_STORE_NAME = "AWDecisions"
local CACHE_MAP = "SiperDecisions"
local PRIMARY_MESSAGING_TOPIC = "SiperDecisions"
local LEGACY_MESSAGING_TOPIC = "AWDecisions"
local KEY_PREFIX = "decision_"
local VALID_SCHEMAS: { [string]: boolean } = {
    ["siper.decision.v1"] = true,
    ["aw.decision.v1"] = true,
}
local DEFAULT_POLL_SECONDS = 60

local DecisionReader = {}

local decisions: { [string]: any } = {}
local watched: { [string]: { topic: string, subject: string } } = {}
local listeners: { (key: string, decision: any) -> () } = {}
local started = false
local pollSeconds = DEFAULT_POLL_SECONDS

local function sanitize(part: string): string
    return (string.gsub(string.lower(tostring(part)), "[^%w%-_]", "_"))
end

function DecisionReader.keyFor(topic: string, speciesOrClass: string): string
    return KEY_PREFIX .. sanitize(topic) .. "_" .. sanitize(speciesOrClass)
end

local function isExpired(decision): boolean
    local expiresAt = decision.expiresAt
    return typeof(expiresAt) == "number" and expiresAt > 0 and os.time() >= expiresAt
end

local function accept(key: string, decision: any)
    if typeof(decision) ~= "table" then
        return
    end
    if decision.schema ~= nil and not VALID_SCHEMAS[decision.schema] then
        return
    end
    local previous = decisions[key]
    if
        previous ~= nil
        and typeof(previous.issuedAt) == "number"
        and typeof(decision.issuedAt) == "number"
    then
        if decision.issuedAt <= previous.issuedAt then
            return
        end
    end
    decisions[key] = decision
    MemoryCache.set(CACHE_MAP, key, decision, MemoryCache.MAX_TTL)
    for _, listener in listeners do
        task.spawn(function()
            local ok, err = pcall(listener, key, decision)
            if not ok then
                warn(`[DecisionReader] listener error for {key}: {err}`)
            end
        end)
    end
end

function DecisionReader.get(topic: string, speciesOrClass: string)
    local key = DecisionReader.keyFor(topic, speciesOrClass)
    local decision = decisions[key] or MemoryCache.get(CACHE_MAP, key)
    if decision == nil or isExpired(decision) then
        return nil
    end
    decisions[key] = decision
    return decision
end

function DecisionReader.getDecision(
    topic: string,
    speciesOrClass: string,
    default: string?
): string?
    local decision = DecisionReader.get(topic, speciesOrClass)
    if decision ~= nil and typeof(decision.decision) == "string" then
        return decision.decision
    end
    return default
end

function DecisionReader.watch(topic: string, speciesOrClass: string): string
    local key = DecisionReader.keyFor(topic, speciesOrClass)
    watched[key] = { topic = topic, subject = speciesOrClass }
    return key
end

function DecisionReader.unwatch(topic: string, speciesOrClass: string)
    watched[DecisionReader.keyFor(topic, speciesOrClass)] = nil
end

function DecisionReader.onDecision(callback: (key: string, decision: any) -> ()): () -> ()
    table.insert(listeners, callback)
    return function()
        local index = table.find(listeners, callback)
        if index then
            table.remove(listeners, index)
        end
    end
end

local function readFromStore(storeName: string, key: string): any?
    -- ProfileStore first (in-experience persistence), then Open Cloud DataStore
    -- writeback that Metadata uses.
    local fromProfile = ProfileRecords.get(storeName, key, {})
    if
        typeof(fromProfile) == "table"
        and (fromProfile.schema ~= nil or fromProfile.decision ~= nil)
    then
        return fromProfile
    end
    local ok, value = pcall(function()
        return DataStoreService:GetDataStore(storeName):GetAsync(key)
    end)
    if not ok then
        warn(`[DecisionReader] DataStore GetAsync {storeName}/{key} failed: {value}`)
        return nil
    end
    return ProfileRecords.unwrap(value)
end

local function readPermanent(key: string): any?
    -- Dual-read Step 1: try SiperDecisions first, fall back to legacy AWDecisions.
    local primary = readFromStore(PRIMARY_STORE_NAME, key)
    if primary ~= nil then
        return primary
    end
    return readFromStore(LEGACY_STORE_NAME, key)
end

function DecisionReader.refreshKey(key: string): boolean
    local cached = MemoryCache.get(CACHE_MAP, key)
    if typeof(cached) == "table" then
        accept(key, cached)
    end
    local value = readPermanent(key)
    if value ~= nil then
        accept(key, value)
    end
    return true
end

function DecisionReader.refreshAll()
    for key in watched do
        DecisionReader.refreshKey(key)
        task.wait(0.2)
    end
end

local function handleMessagingEvent(message)
    local data = message.Data
    if typeof(data) == "string" then
        local decoded, result = pcall(HttpService.JSONDecode, HttpService, data)
        if not decoded then
            return
        end
        data = result
    end
    if typeof(data) ~= "table" then
        return
    end
    local key = data.key
    if
        typeof(key) ~= "string"
        and typeof(data.topic) == "string"
        and typeof(data.subject) == "string"
    then
        key = DecisionReader.keyFor(data.topic, data.subject)
    end
    if typeof(key) == "string" and (watched[key] ~= nil or next(watched) == nil) then
        accept(key, data)
    end
end

local function subscribeTopic(topicName: string)
    local ok, err = pcall(function()
        MessagingService:SubscribeAsync(topicName, handleMessagingEvent)
    end)
    if not ok then
        warn(`[DecisionReader] MessagingService subscribe {topicName} failed (polling only): {err}`)
    end
end

local function subscribeMessaging()
    subscribeTopic(PRIMARY_MESSAGING_TOPIC)
    subscribeTopic(LEGACY_MESSAGING_TOPIC)
end

function DecisionReader.start(options: { pollSeconds: number?, useMessaging: boolean? }?)
    if started then
        return
    end
    started = true
    local opts = options or {}
    pollSeconds = math.max(15, opts.pollSeconds or DEFAULT_POLL_SECONDS)

    if opts.useMessaging then
        task.spawn(subscribeMessaging)
    end

    task.spawn(function()
        while true do
            local ok, err = pcall(DecisionReader.refreshAll)
            if not ok then
                warn(`[DecisionReader] poll failed: {err}`)
            end
            task.wait(pollSeconds)
        end
    end)
end

return DecisionReader
