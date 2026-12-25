-- Compiled from Luau: ServerScriptService/Services/MetadataFactEmitter.service.server.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Optional bootstrap: exposes AWFactEmit so Luau services can emit Metadata facts.
-- Enable with ServerScriptService:SetAttribute("AWFactEmitterEnabled", true)

local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MetadataFactEmitter = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Libs"):WaitForChild("MetadataFactEmitter"))
local Endpoints = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Constants"):WaitForChild("MetadataEndpoints"))

local logOk, log = pcall(function()
	return require(ReplicatedStorage.Shared.Libs.ChannelLog).scope("AWFactEmit")
end)
if not logOk then
	log = {
		trace = function() end,
		info = function() end,
		warn = function(msg, fields)
			warn(`[AWFactEmit] {msg} {fields and fields.error or ""}`)
		end,
		due = function()
			return false
		end,
		emit = function() end,
	}
end

-- Default on for Raise Your Pets so species facts still reach Metadata / Discord.
local enabledAttr = ServerScriptService:GetAttribute("AWFactEmitterEnabled")
local enabled = enabledAttr ~= false

if enabled then
	local baseUrl = (ServerScriptService:GetAttribute("AWMetadataBaseUrl") :: string?) or Endpoints.METADATA_API_BASE
	local emitter = MetadataFactEmitter.new({ baseUrl = baseUrl })

	local bindable = Instance.new("BindableEvent")
	bindable.Name = "AWFactEmit"
	bindable.Parent = ServerStorage

	local queued = 0
	local delivered = 0
	local dropped = 0
	bindable.Event:Connect(function(envelope: unknown)
		if typeof(envelope) == "table" then
			queued += 1
			local fact = envelope :: any
			log.trace("data", "fact_queued", { type = fact.type, topic_hint = fact.topicHint })
			emitter:emitFactAsync(fact, function(result)
				if result.ok then
					delivered += 1
				else
					dropped += 1
					log.warn("fact_dropped", { event_id = result.eventId, error = result.error })
				end
			end)
		else
			log.warn("fact_rejected", { reason = "envelope is not a table" })
		end
	end)

	print(`[AWFactEmit] ready -> {baseUrl}`)
	log.info("fact_emitter_boot", { enabled = true, base_url = baseUrl })
else
	log.info("fact_emitter_boot", {
		enabled = false,
		hint = "ServerScriptService:SetAttribute('AWFactEmitterEnabled', true)",
	})
end
