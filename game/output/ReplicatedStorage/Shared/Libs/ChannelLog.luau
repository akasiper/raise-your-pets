-- Compiled from Luau: ReplicatedStorage/Shared/Libs/ChannelLog.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

--[[
	ChannelLog — channel-gated soft-debug logging on top of StructuredLog (one JSON object per
	line). Every Main system logs through one channel; Lumina owns the values, Main logs them.

	Level  (ReplicatedStorage attribute AW_LOG_LEVEL, default "calm"):
	  hot / debug        hard debug: every event, dense samples, JSON level "debug", extra fields
	  calm / soft_debug  soft debug (default): events + throttled samples, JSON level "calm"
	  info               quiet: boot/config lines only (channel logs off)
	  warn / error       warnings and errors only (always printed, also outside dev)
	Channels (attribute AW_LOG_CHANNELS, comma list; "" / "*" / "all" = every channel):
	  terrain, physics, render, input, net, server, data, ui   (default: all of them)

	  ReplicatedStorage:SetAttribute("AW_LOG_LEVEL", "hot")
	  ReplicatedStorage:SetAttribute("AW_LOG_CHANNELS", "physics,net")

	Channel / info logs only print in dev (Closed / Open Dev universes, Studio, PlaceId 0).
	Level and channels are cached and refreshed on attribute change: on() / due() are a few
	table reads, so callers can check them every frame and build fields only when they pass.
]]
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = script.Parent.Parent
local slogMod = require(Shared:WaitForChild("Libs"):WaitForChild("StructuredLog"))
local slog = slogMod.default or slogMod.slog or slogMod

local ChannelLog = {}

ChannelLog.CHANNELS = { "terrain", "physics", "render", "input", "net", "server", "data", "ui" }
ChannelLog.DEFAULT_CHANNELS = table.concat(ChannelLog.CHANNELS, ",")
ChannelLog.HINT = "ReplicatedStorage:SetAttribute('AW_LOG_LEVEL','hot'|'calm'|'info'|'warn'); "
    .. "ReplicatedStorage:SetAttribute('AW_LOG_CHANNELS','"
    .. ChannelLog.DEFAULT_CHANNELS
    .. "') ('' or 'all' = every channel)"

-- Default seconds between samples per channel: { calm, hot }. 0 = every frame / change.
local INTERVALS: { [string]: { number } } = {
    terrain = { 1, 0 },
    physics = { 1, 0.1 },
    render = { 5, 1 },
    input = { 2, 0 },
    net = { 5, 1 },
    server = { 30, 5 },
    data = { 10, 2 },
    ui = { 2, 0 },
}

local started = false
local allowed = false
local hot = false
local active = false
local allChannels = true
local channelSet: { [string]: boolean } = {}
local channelsRaw = ChannelLog.DEFAULT_CHANNELS
local lastAt: { [string]: number } = {}
local seq = 0

local function isDevPlace(): boolean
    if RunService:IsStudio() or game.PlaceId == 0 then
        return true
    end
    -- One experience: Raise Your Pets. Channel logs stay on for this place.
    return true
end

local function refresh()
    local level = slog.getLevel()
    hot = level == "hot" or level == "debug"
    active = hot or level == "calm"
    local raw = ReplicatedStorage:GetAttribute("AW_LOG_CHANNELS")
    channelsRaw = if typeof(raw) == "string" then raw else ChannelLog.DEFAULT_CHANNELS
    table.clear(channelSet)
    local lower = string.lower(channelsRaw)
    allChannels = lower == "" or lower == "*"
    for part in string.gmatch(lower, "[^,%s]+") do
        if part == "all" or part == "*" then
            allChannels = true
        end
        channelSet[part] = true
    end
end

local function start(): boolean
    if started then
        return allowed
    end
    started = true
    allowed = isDevPlace()
    if not allowed then
        return false
    end
    if RunService:IsServer() then
        pcall(function()
            if ReplicatedStorage:GetAttribute("AW_LOG_CHANNELS") == nil then
                ReplicatedStorage:SetAttribute("AW_LOG_CHANNELS", ChannelLog.DEFAULT_CHANNELS)
            end
        end)
    end
    refresh()
    ReplicatedStorage:GetAttributeChangedSignal("AW_LOG_LEVEL"):Connect(refresh)
    ReplicatedStorage:GetAttributeChangedSignal("AW_LOG_CHANNELS"):Connect(refresh)
    return true
end
ChannelLog.start = start

local function on(channel: string): boolean
    return allowed and active and (allChannels or channelSet[channel] == true)
end
ChannelLog.on = on

function ChannelLog.isHot(): boolean
    return allowed and hot
end

--- True when `channel` is on and `key`'s interval passed (then restarts that key's timer).
--- Intervals default to the channel's { calm, hot } pair.
local function every(channel: string, key: string, now: number, calm: number?, hotGap: number?)
    if not (allowed and active and (allChannels or channelSet[channel] == true)) then
        return false
    end
    local pair = INTERVALS[channel]
    local gap = if hot
        then (hotGap or (if pair then pair[2] else 1))
        else (calm or (if pair then pair[1] else 5))
    local last = lastAt[key]
    if last ~= nil and now - last < gap then
        return false
    end
    lastAt[key] = now
    return true
end
ChannelLog.every = every

local function decorate(f: { [string]: any }, component: string, msg: string)
    f.msg = msg
    f.event = msg
    f.component = component
    return f
end

local function emit(channel: string, component: string, msg: string, fields: { [string]: any }?)
    if not on(channel) then
        return
    end
    local f = decorate(fields or {}, component, msg)
    seq += 1
    f.channel = channel
    f.packet_seq = seq
    f.log_mode = if hot then "hot" else "calm"
    f.soft_debug = not hot
    f.side = if RunService:IsServer() then "server" else "client"
    if hot then
        slog.debug(f)
    else
        slog.calm(f)
    end
end
ChannelLog.emit = emit

--- Hot-only channel line (the firehose); nothing at calm.
local function trace(channel: string, component: string, msg: string, fields: { [string]: any }?)
    if hot then
        emit(channel, component, msg, fields)
    end
end
ChannelLog.trace = trace

--- Info line (boot / config): dev only, not channel-gated, printed at calm/hot/info.
local function info(component: string, msg: string, fields: { [string]: any }?)
    if not allowed then
        return
    end
    slog.info(decorate(fields or {}, component, msg))
end
ChannelLog.info = info

--- Warnings and errors always print (every place, every level up to warn / error).
local function warnLine(component: string, msg: string, fields: { [string]: any }?)
    slog.warn(decorate(fields or {}, component, msg))
end
ChannelLog.warn = warnLine

local function errorLine(component: string, msg: string, fields: { [string]: any }?)
    slog.error(decorate(fields or {}, component, msg))
end
ChannelLog.error = errorLine

local function round(x: number, places: number): number
    local m = 10 ^ places
    return math.floor(x * m + 0.5) / m
end
ChannelLog.round = round

local function vec(v: Vector3): { number }
    return { round(v.X, 2), round(v.Y, 2), round(v.Z, 2) }
end
ChannelLog.vec = vec

local function config(): { level: string, channels: string, hint: string }
    return { level = slog.getLevel(), channels = channelsRaw, hint = ChannelLog.HINT }
end
ChannelLog.config = config

--- Logger bound to one component; every member is dot-called (roblox-ts friendly).
function ChannelLog.scope(component: string)
    start()
    -- Timer keys are built once per (component, key) so per-frame due() calls never concatenate.
    local keys: { [string]: string } = {}
    local function keyFor(key: string): string
        local k = keys[key]
        if k == nil then
            k = component .. ":" .. key
            keys[key] = k
        end
        return k
    end
    return {
        on = on,
        isHot = ChannelLog.isHot,
        due = function(channel: string, now: number): boolean
            return every(channel, keyFor(channel), now)
        end,
        every = function(channel: string, key: string, now: number, calm: number?, hotGap: number?)
            return every(channel, keyFor(key), now, calm, hotGap)
        end,
        emit = function(channel: string, msg: string, fields: { [string]: any }?)
            emit(channel, component, msg, fields)
        end,
        trace = function(channel: string, msg: string, fields: { [string]: any }?)
            trace(channel, component, msg, fields)
        end,
        info = function(msg: string, fields: { [string]: any }?)
            info(component, msg, fields)
        end,
        warn = function(msg: string, fields: { [string]: any }?)
            warnLine(component, msg, fields)
        end,
        error = function(msg: string, fields: { [string]: any }?)
            errorLine(component, msg, fields)
        end,
        round = round,
        vec = vec,
        config = config,
    }
end

return ChannelLog
