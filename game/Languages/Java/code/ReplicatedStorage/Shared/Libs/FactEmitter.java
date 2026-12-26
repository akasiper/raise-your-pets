package com.siper_studios.raise_your_pets.shared;

/**
 * Thin fact envelope builders (schema aw.fact.v1) for the Java -> Luau compiled game code.
 *
 * Async-by-design Kafka architecture:
 * - Animal, species, and CPU behavior-tree state is intentionally NOT live on priority
 *   real-time network buffer pipelines.
 * - Main emits compact past-tense facts via HttpService to Metadata POST /events/ingest
 *   (see MetadataFactEmitter.ts / AWFactEmit bridge). Metadata fans out to Kafka, evaluates
 *   Behavior/Decision Trees + Redis memoization, and writes decisions to Open Cloud
 *   "SiperDecisions"; Main and Python PSA grading consume them asynchronously later.
 *
 * HOT PATH RULE: never call the emitter from a per-frame loop. Emit at meaningful
 * behavior-tree decision boundaries (player interaction, predation outcome, colony surge,
 * day rollover, bond completed). This class only BUILDS envelopes; it performs no I/O.
 */
public class FactEmitter {
	public static final String SCHEMA = "aw.fact.v1";
	public static final String TOPIC_SPECIES_PULSE = "aw.species.pulse";
	public static final String TOPIC_WARD_CASCADE = "ward-cascade";
	public static final String TOPIC_SPECIES_TOPIC = "species-pulse";
	public static final String TOPIC_NEEDS = "aw.needs";

	/** Generic envelope. payloadJson must already be a valid JSON object string. */
	public static String envelope(String topicHint, String type, String eventId, int atSeconds, String source, String payloadJson) {
		return "{\"schema\":\"" + SCHEMA + "\""
			+ ",\"topicHint\":\"" + topicHint + "\""
			+ ",\"type\":\"" + type + "\""
			+ ",\"eventId\":\"" + eventId + "\""
			+ ",\"at\":" + atSeconds
			+ ",\"source\":\"" + source + "\""
			+ ",\"epi\":\"raise-your-pets\""
			+ ",\"payload\":" + payloadJson + "}";
	}

	/**
	 * NeedChanged: an animal need crossed a band (not every tick).
	 * need: "hunger" | "energy" | "cold" | "safety" | "social" | "reproduction"
	 */
	public static String needChanged(String eventId, int atSeconds, String animalId, String speciesId, String need, int value, String band) {
		String payload = "{\"animalId\":\"" + animalId + "\""
			+ ",\"speciesId\":\"" + speciesId + "\""
			+ ",\"need\":\"" + need + "\""
			+ ",\"value\":" + value
			+ ",\"band\":\"" + band + "\"}";
		return envelope(TOPIC_NEEDS, "NeedChanged", eventId, atSeconds, "main.cascading-world", payload);
	}

	/** SpeciesPulse: aggregated per-species delta (bond / breed / kill_survival / kill_sport / swarm_breed ...). */
	public static String speciesPulse(String eventId, int atSeconds, String speciesId, String action, int delta) {
		String payload = "{\"speciesId\":\"" + speciesId + "\""
			+ ",\"action\":\"" + action + "\""
			+ ",\"delta\":" + delta + "}";
		return envelope(TOPIC_SPECIES_PULSE, "SpeciesPulse", eventId, atSeconds, "main.species-wanted", payload);
	}

	/** BehaviorDecision: outcome picked by the NPC Behavior Tree / Decision Tree (queued on Kafka). */
	public static String behaviorDecision(
		String eventId,
		int atSeconds,
		String animalId,
		String speciesId,
		String scenarioId,
		String domain,
		int populationCount,
		int temperamentScore
	) {
		String payload = "{\"wardId\":\"" + animalId + "\""
			+ ",\"speciesId\":\"" + speciesId + "\""
			+ ",\"scenario\":\"" + scenarioId + "\""
			+ ",\"domain\":\"" + domain + "\""
			+ ",\"populationCount\":" + populationCount
			+ ",\"temperament\":" + temperamentScore + "}";
		return envelope(TOPIC_WARD_CASCADE, "BehaviorDecision", eventId, atSeconds, "main.behavior-tree", payload);
	}

	/** PlayerInteraction: player pet / treat / greet / retaliation fact for dual-axis temperament PSA. */
	public static String playerInteraction(
		String eventId,
		int atSeconds,
		String animalId,
		String speciesId,
		String playerAction,
		String scenarioId,
		int temperamentDelta
	) {
		String signal = "pet_allowed";
		if (temperamentDelta < 0) {
			signal = "pet_retaliated";
		}
		String payload = "{\"speciesId\":\"" + speciesId + "\""
			+ ",\"wardId\":\"" + animalId + "\""
			+ ",\"signal\":\"" + signal + "\""
			+ ",\"playerAction\":\"" + playerAction + "\""
			+ ",\"scenario\":\"" + scenarioId + "\""
			+ ",\"delta\":" + temperamentDelta + "}";
		return envelope(TOPIC_SPECIES_TOPIC, "PlayerInteraction", eventId, atSeconds, "main.behavior-tree", payload);
	}

	/** PredationResolved: distinguishes ecological survival kills (atePrey=true) from sport kills (atePrey=false). */
	public static String predationResolved(
		String eventId,
		int atSeconds,
		String animalId,
		String speciesId,
		String scenarioId,
		boolean atePrey,
		int killCount
	) {
		String ateText = "false";
		String signal = "kill_sport";
		if (atePrey) {
			ateText = "true";
			signal = "kill_survival";
		}
		String payload = "{\"speciesId\":\"" + speciesId + "\""
			+ ",\"wardId\":\"" + animalId + "\""
			+ ",\"signal\":\"" + signal + "\""
			+ ",\"scenario\":\"" + scenarioId + "\""
			+ ",\"atePrey\":" + ateText
			+ ",\"delta\":" + killCount + "}";
		return envelope(TOPIC_SPECIES_TOPIC, "PredationResolved", eventId, atSeconds, "main.behavior-tree", payload);
	}

	/** ColonyGrowth: power-in-numbers population update (e.g. mega-ant swarms). */
	public static String colonyGrowth(String eventId, int atSeconds, String speciesId, String scenarioId, int populationCount) {
		String payload = "{\"speciesId\":\"" + speciesId + "\""
			+ ",\"signal\":\"swarm_breed\""
			+ ",\"scenario\":\"" + scenarioId + "\""
			+ ",\"populationCount\":" + populationCount
			+ ",\"delta\":1}";
		return envelope(TOPIC_SPECIES_TOPIC, "ColonyGrowth", eventId, atSeconds, "main.breeding", payload);
	}

	/** Summary of the last cascade event (day rollover / notable event only, not per tick). */
	public static String cascadeEvent(String eventId, int atSeconds, String animalId, String speciesId, String eventType, int cascadeDepth) {
		String payload = "{\"animalId\":\"" + animalId + "\""
			+ ",\"speciesId\":\"" + speciesId + "\""
			+ ",\"eventType\":\"" + eventType + "\""
			+ ",\"cascadeDepth\":" + cascadeDepth + "}";
		return envelope("aw.world.cascade", "CascadeEvent", eventId, atSeconds, "main.cascading-world", payload);
	}
}
