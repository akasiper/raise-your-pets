-- Compiled from Luau: ReplicatedStorage/Shared/Libs/StructuredLog.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Structured logging (slog-style) for Roblox Output.
-- Prints one JSON object per line. Level-gated:
--   hot | calm | soft_debug | debug | info | warn | error
--
-- hot / debug     = hard/extreme debug
-- calm / soft_debug = soft debug (default): terrain + sampled physics; payload level = "calm"
-- info            = quieter; callers may suppress physics
--
-- How to change level (pick one):
--   1) Edit DEFAULT_LEVEL below
--   2) In Studio/Play: set Attribute on ReplicatedStorage:
--        ReplicatedStorage:SetAttribute("AW_LOG_LEVEL", "calm")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DEFAULT_SERVICE = "raise-your-pets"
local DEFAULT_LEVEL = "calm"

local LEVEL_RANK = {
    hot = 10,
    debug = 10,
    calm = 15,
    soft_debug = 15, -- alias of calm
    info = 20,
    warn = 30,
    error = 40,
}

local function nowIso()
    return string.format("%d.%.3f", os.time(), os.clock() % 1)
end

local function safeEncode(value)
    local ok, encoded = pcall(function()
        return HttpService:JSONEncode(value)
    end)
    if ok then
        return encoded
    end
    return HttpService:JSONEncode({
        _encodeError = true,
        _type = typeof(value),
        _tostring = tostring(value),
    })
end

local function truncate(str, maxLen)
    if typeof(str) ~= "string" then
        str = tostring(str)
    end
    if #str <= maxLen then
        return str
    end
    return string.sub(str, 1, maxLen) .. "…(truncated)"
end

local function normalizeLevel(raw)
    if typeof(raw) ~= "string" then
        return nil
    end
    local lower = string.lower(raw):gsub("%s+", "_")
    if lower == "soft-debug" or lower == "softdebug" then
        lower = "soft_debug"
    end
    -- soft_debug canonicalizes to calm for config storage
    if lower == "soft_debug" then
        return "calm"
    end
    if LEVEL_RANK[lower] ~= nil then
        return lower
    end
    return nil
end

local function currentLevel()
    local attr = ReplicatedStorage:GetAttribute("AW_LOG_LEVEL")
    local fromAttr = normalizeLevel(attr)
    if fromAttr then
        return fromAttr
    end
    return DEFAULT_LEVEL
end

-- True for hot/debug: full chatter. False for calm (and info+).
local function isHotVerbose()
    local lvl = currentLevel()
    return lvl == "hot" or lvl == "debug"
end

local function shouldEmit(level)
    local want = LEVEL_RANK[level] or LEVEL_RANK.info
    local min = LEVEL_RANK[currentLevel()] or LEVEL_RANK.info
    return want >= min
end

--[[
	slog.debug / .info / .warn / .error({
	  msg = "...",
	  component = "MetadataClient",
	  ...any nested fields...
	})
]]
local function emit(level, fields)
    if not shouldEmit(level) then
        return
    end
    local payload = {
        ts = nowIso(),
        level = level,
        service = DEFAULT_SERVICE,
        gameId = game.GameId,
        placeId = game.PlaceId,
        log_level_cfg = currentLevel(),
    }
    if typeof(fields) == "table" then
        for k, v in fields do
            if payload[k] == nil then
                payload[k] = v
            end
        end
    elseif fields ~= nil then
        payload.msg = tostring(fields)
    end
    local line = safeEncode(payload)
    if level == "error" or level == "warn" then
        warn(line)
    else
        print(line)
    end
end

local slog = {}

function slog.getLevel()
    return currentLevel()
end

function slog.setLevel(level)
    local normalized = normalizeLevel(level)
    if not normalized then
        warn(`[StructuredLog] invalid level {tostring(level)}; use hot|calm|debug|info|warn|error`)
        return false
    end
    ReplicatedStorage:SetAttribute("AW_LOG_LEVEL", normalized)
    emit("info", {
        msg = "log_level_changed",
        component = "StructuredLog",
        event = "config",
        level_set = normalized,
        hint = "hot=hard debug; calm/soft_debug=soft debug (terrain+physics); info=quieter",
    })
    return true
end

function slog.isHot()
    return isHotVerbose()
end

function slog.isCalm()
    return currentLevel() == "calm"
end

function slog.isSoftDebug()
    return currentLevel() == "calm"
end

-- Soft-debug emit: JSON `level` is "calm" (not "info")
function slog.calm(fields)
    emit("calm", fields)
end

function slog.softDebug(fields)
    emit("calm", fields)
end

function slog.debug(fields)
    emit("debug", fields)
end

function slog.info(fields)
    emit("info", fields)
end

function slog.warn(fields)
    emit("warn", fields)
end

function slog.error(fields)
    emit("error", fields)
end

--- HTTP helper: logs response with RTT. At hot/debug, includes fuller JSON bodies.
function slog.httpResult(component, method, url, startedAt, result, opts)
    opts = opts or {}
    local rttMs = math.floor((os.clock() - startedAt) * 1000 + 0.5)
    local atHot = isHotVerbose()
    local maxBody = if atHot then (opts.maxBodyDebug or 8000) else (opts.maxBody or 400)
    local dataPreview = nil
    if result and result.data ~= nil then
        if atHot or not (result.ok and opts.omitBodyAtInfo) then
            dataPreview = truncate(safeEncode(result.data), maxBody)
        end
    end
    local level = if result and result.ok then (if atHot then "debug" else "info") else "warn"
    -- Successful chatter stays quieter off-hot; failures always warn+.
    if result and result.ok and not atHot then
        level = "info"
    end
    emit(level, {
        msg = "http_response",
        component = component,
        event = "api_call",
        method = method,
        url = url,
        ok = result and result.ok or false,
        statusCode = result and result.statusCode or 0,
        error = result and result.error or nil,
        rtt_ms = rttMs,
        source = opts.source or component,
        data = dataPreview,
        request_body = if atHot and opts.requestBody ~= nil
            then truncate(tostring(opts.requestBody), maxBody)
            else nil,
    })
    return result
end

--- UDP / realtime sampler. At hot/debug: denser samples. At calm/info+: rarer heartbeats.
function slog.makeUdpSampler(component, everyN, minIntervalSec)
    local count = 0
    local lastLogAt = 0
    everyN = everyN or 60
    minIntervalSec = minIntervalSec or 1
    return function(fields)
        count += 1
        local now = os.clock()
        local atHot = isHotVerbose()
        if not atHot and not shouldEmit("info") then
            return false
        end
        local n = if atHot then everyN else everyN * 5
        local interval = if atHot then minIntervalSec else math.max(minIntervalSec * 5, 5)
        local due = (count % n == 0) or (now - lastLogAt >= interval)
        if not due then
            return false
        end
        -- Off-hot: thin heartbeat unless forced.
        if not atHot and not (fields and fields.forceInfo) then
            lastLogAt = now
            emit("info", {
                msg = "udp_frame_heartbeat",
                component = component,
                event = "udp_packet",
                packet_count = count,
                note = "Set AW_LOG_LEVEL=hot for full packet JSON samples",
            })
            return true
        end
        lastLogAt = now
        local payload = {
            msg = "udp_frame_sample",
            component = component,
            event = "udp_packet",
            packet_count = count,
        }
        if typeof(fields) == "table" then
            for k, v in fields do
                payload[k] = v
            end
        end
        emit(if atHot then "debug" else "info", payload)
        return true
    end
end

-- Seed / refresh attribute so Studio Properties shows the knob.
ReplicatedStorage:SetAttribute("AW_LOG_LEVEL", DEFAULT_LEVEL)

emit("calm", {
    msg = "structured_log_ready",
    component = "StructuredLog",
    event = "config",
    level_set = currentLevel(),
    soft_debug = true,
    hint = "AW_LOG_LEVEL: calm/soft_debug (soft) | hot/debug (hard) | info|warn|error",
})

return {
    slog = slog,
    default = slog,
}
