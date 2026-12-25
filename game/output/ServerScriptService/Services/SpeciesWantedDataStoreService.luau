-- Compiled from Luau: ServerScriptService/Services/SpeciesWantedDataStoreService.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- SpeciesWanted records for Dual-Axis PSA species grading.
-- Permanent storage: ProfileStore (`SpeciesWanted`). Cache: MemoryStoreService.
-- Python agent `run_species_grading.py` still reads the same store name via Open Cloud
-- and unwraps ProfileStore `Data` when present.
--
-- Async-by-design Kafka deferral:
--   Animal/species behavior facts are emitted via AWFactEmit -> Metadata POST /events/ingest -> Kafka

local ServerStorage = game:GetService("ServerStorage")
local HttpService = game:GetService("HttpService")

local ProfileRecords = require(ServerStorage:WaitForChild("Modules"):WaitForChild("ProfileRecords"))

local STORE_NAME = "SpeciesWanted"
local KEY_PREFIX = "species_"

local log = (function()
	local ok, scope = pcall(function()
		local ReplicatedStorage = game:GetService("ReplicatedStorage")
		return require(ReplicatedStorage.Shared.Libs.ChannelLog).scope("SpeciesWantedStore")
	end)
	if ok then
		return scope
	end
	local noop = function() end
	return {
		emit = noop,
		trace = noop,
		info = noop,
		warn = function(msg, fields)
			warn(`[SpeciesWantedStore] {msg} {fields and fields.error or ""}`)
		end,
	}
end)()

local function emitFact(topicHint: string, eventType: string, payload: { [string]: any })
	pcall(function()
		local bridge = ServerStorage:FindFirstChild("AWFactEmit")
		if bridge == nil or not bridge:IsA("BindableEvent") then
			log.trace("data", "species_fact_skipped", { type = eventType, reason = "AWFactEmit disabled" })
			return
		end
		log.trace("data", "species_fact_emit", { type = eventType, topic_hint = topicHint })
		bridge:Fire({
			topicHint = topicHint,
			type = eventType,
			eventId = HttpService:GenerateGUID(false),
			at = os.time(),
			source = "main.species-wanted",
			payload = payload,
		})
	end)
end

local function emitSpeciesPulse(speciesId: string, action: string, extra: { [string]: any }?)
	local payload: { [string]: any } = {
		speciesId = speciesId,
		action = action,
		signal = action,
		delta = 1,
	}
	if extra ~= nil then
		for k, v in pairs(extra) do
			payload[k] = v
		end
	end
	emitFact("species-pulse", "SpeciesPulse", payload)
end

local SpeciesWantedDataStoreService = {}
SpeciesWantedDataStoreService.__index = SpeciesWantedDataStoreService

local function keyFor(speciesId: string): string
	return KEY_PREFIX .. speciesId
end

local function defaultEntry(speciesId: string)
	return {
		species_id = speciesId,
		breed_events = 0,
		bond_events = 0,
		drop_hoard_days = 0,
		kill_events = 0,
		survival_kills = 0,
		sport_kills = 0,
		peaceful_interactions = 0,
		hostile_interactions = 0,
		colony_population = 1,
		behavior_events = {},
		trade_events = 0,
		discovery_scans = 0,
		score = 40,
		grade = "D",
		temperament_score = 0,
		temperament_grade = "N",
		temperament_label = "Neutral",
		combined_psa = "D · Neutral",
		updated_at = os.time(),
	}
end

function SpeciesWantedDataStoreService.get(speciesId: string)
	local value = ProfileRecords.get(STORE_NAME, keyFor(speciesId), defaultEntry(speciesId))
	if typeof(value) == "table" then
		if typeof(value.behavior_events) ~= "table" then
			value.behavior_events = {}
		end
		log.trace("data", "profile_get", { store = STORE_NAME, species_id = speciesId, found = true })
		return value
	end
	log.trace("data", "profile_get", { store = STORE_NAME, species_id = speciesId, found = false })
	return defaultEntry(speciesId)
end

function SpeciesWantedDataStoreService.save(entry)
	if typeof(entry) ~= "table" or typeof(entry.species_id) ~= "string" then
		return false, "invalid entry"
	end
	entry.updated_at = os.time()
	local ok, err = ProfileRecords.save(STORE_NAME, keyFor(entry.species_id), entry, defaultEntry(entry.species_id))
	if ok then
		log.emit("data", "profile_save", {
			store = STORE_NAME,
			species_id = entry.species_id,
			grade = entry.grade,
			kill_events = entry.kill_events,
			breed_events = entry.breed_events,
			colony_population = entry.colony_population,
		})
		return true, nil
	end
	log.warn("profile_save_failed", { store = STORE_NAME, species_id = entry.species_id, error = tostring(err) })
	return false, err
end

function SpeciesWantedDataStoreService.increment(speciesId: string, field: string, amount: number)
	local entry = SpeciesWantedDataStoreService.get(speciesId)
	local delta = amount or 1
	if field == "breed_events" then
		entry.breed_events = (entry.breed_events or 0) + delta
	elseif field == "bond_events" then
		entry.bond_events = (entry.bond_events or 0) + delta
	elseif field == "drop_hoard_days" then
		entry.drop_hoard_days = (entry.drop_hoard_days or 0) + delta
	elseif field == "kill_events" then
		entry.kill_events = (entry.kill_events or 0) + delta
	elseif field == "survival_kills" then
		entry.survival_kills = (entry.survival_kills or 0) + delta
		entry.kill_events = (entry.kill_events or 0) + delta
	elseif field == "sport_kills" then
		entry.sport_kills = (entry.sport_kills or 0) + delta
		entry.kill_events = (entry.kill_events or 0) + delta
	elseif field == "peaceful_interactions" then
		entry.peaceful_interactions = (entry.peaceful_interactions or 0) + delta
	elseif field == "hostile_interactions" then
		entry.hostile_interactions = (entry.hostile_interactions or 0) + delta
	elseif field == "trade_events" then
		entry.trade_events = (entry.trade_events or 0) + delta
	elseif field == "discovery_scans" then
		entry.discovery_scans = (entry.discovery_scans or 0) + delta
	else
		log.warn("profile_increment_rejected", { species_id = speciesId, field = field })
		return false, "unknown field"
	end
	return SpeciesWantedDataStoreService.save(entry)
end

function SpeciesWantedDataStoreService.recordBreed(speciesId: string, colonyPopulation: number?)
	local entry = SpeciesWantedDataStoreService.get(speciesId)
	entry.breed_events = (entry.breed_events or 0) + 1
	if colonyPopulation ~= nil and colonyPopulation > (entry.colony_population or 1) then
		entry.colony_population = colonyPopulation
	end
	local ok, err = SpeciesWantedDataStoreService.save(entry)
	if ok then
		emitSpeciesPulse(speciesId, "breed", { populationCount = entry.colony_population or 1 })
	end
	return ok, err
end

function SpeciesWantedDataStoreService.recordBond(speciesId: string)
	local ok, err = SpeciesWantedDataStoreService.increment(speciesId, "bond_events", 1)
	if ok then
		emitSpeciesPulse(speciesId, "bond", nil)
	end
	return ok, err
end

function SpeciesWantedDataStoreService.recordHoardDays(speciesId: string, days: number)
	return SpeciesWantedDataStoreService.increment(speciesId, "drop_hoard_days", days)
end

function SpeciesWantedDataStoreService.recordKill(speciesId: string)
	local ok, err = SpeciesWantedDataStoreService.increment(speciesId, "kill_events", 1)
	if ok then
		emitSpeciesPulse(speciesId, "kill", nil)
	end
	return ok, err
end

function SpeciesWantedDataStoreService.recordPredation(speciesId: string, atePrey: boolean)
	local entry = SpeciesWantedDataStoreService.get(speciesId)
	local scenarioId = if atePrey then "kill_and_eat_prey" else "kill_for_sport_uneaten"
	entry.kill_events = (entry.kill_events or 0) + 1
	if atePrey then
		entry.survival_kills = (entry.survival_kills or 0) + 1
	else
		entry.sport_kills = (entry.sport_kills or 0) + 1
	end
	entry.behavior_events[scenarioId] = (entry.behavior_events[scenarioId] or 0) + 1
	local ok, err = SpeciesWantedDataStoreService.save(entry)
	if ok then
		emitFact("species-pulse", "PredationResolved", {
			speciesId = speciesId,
			signal = if atePrey then "kill_survival" else "kill_sport",
			scenario = scenarioId,
			atePrey = atePrey,
			delta = 1,
		})
	end
	return ok, err
end

function SpeciesWantedDataStoreService.recordPlayerInteraction(speciesId: string, peaceful: boolean, scenarioId: string?)
	local entry = SpeciesWantedDataStoreService.get(speciesId)
	local chosen = scenarioId or (if peaceful then "allow_player_pet" else "retaliate_against_pet")
	if peaceful then
		entry.peaceful_interactions = (entry.peaceful_interactions or 0) + 1
	else
		entry.hostile_interactions = (entry.hostile_interactions or 0) + 1
	end
	entry.behavior_events[chosen] = (entry.behavior_events[chosen] or 0) + 1
	local ok, err = SpeciesWantedDataStoreService.save(entry)
	if ok then
		emitFact("species-pulse", "PlayerInteraction", {
			speciesId = speciesId,
			signal = if peaceful then "pet_allowed" else "pet_retaliated",
			scenario = chosen,
			delta = 1,
		})
	end
	return ok, err
end

function SpeciesWantedDataStoreService.recordBehaviorEvent(speciesId: string, scenarioId: string, colonyPopulation: number?)
	local entry = SpeciesWantedDataStoreService.get(speciesId)
	entry.behavior_events[scenarioId] = (entry.behavior_events[scenarioId] or 0) + 1
	if colonyPopulation ~= nil and colonyPopulation > (entry.colony_population or 1) then
		entry.colony_population = colonyPopulation
	end
	local ok, err = SpeciesWantedDataStoreService.save(entry)
	if ok then
		emitFact("species-pulse", "BehaviorRecorded", {
			speciesId = speciesId,
			signal = "behavior",
			scenario = scenarioId,
			populationCount = entry.colony_population or 1,
			delta = 1,
		})
	end
	return ok, err
end

return SpeciesWantedDataStoreService
