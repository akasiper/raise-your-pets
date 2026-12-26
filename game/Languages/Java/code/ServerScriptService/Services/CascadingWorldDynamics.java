package com.siper_studios.raise_your_pets.server;

/**
 * Cascading World Dynamics — powered by Behavior Trees + Utility Decision Trees.
 *
 * Replaces predictable fixed state machines: animals weigh situational factors
 * (cold stress, storm intensity, hunger, energy, food availability, colony population,
 * temperament, threats, bonding resonance, mutation pressure, player gestures) via
 * BehaviorDecisionTree rather than following rigid state transitions.
 *
 * Sensitive dependence example (canon design story):
 *   -60 C -> shelter utility wins (`seek_cave_shelter` / `huddle_for_warmth`) -> different mate/migration path
 *   -56 C -> hunt/forage utility wins (`pack_hunt` / `kill_and_eat_prey`) -> food + mate -> reproduce -> migrate
 *
 * Architecture lock (intentional async Kafka deferral):
 * - Immediate lightweight tree choices run locally here.
 * - Animal/species/CPU state updates and dual-axis PSA recalcs are NOT live on hot network
 *   buffer pipelines; notable outcomes emit thin facts (`aw.fact.v1`) via FactEmitter ->
 *   Metadata POST /events/ingest -> Kafka -> Behavior Tree + Redis memo -> Open Cloud SiperDecisions.
 */
public class CascadingWorldDynamics {
	private int eventSeq;
	private String lastEventId;
	private String lastEventType;
	private String lastScenarioId;
	private String lastDomain;
	private int cascadeDepth;
	private BehaviorDecisionTree behaviorTree;
	private SpeciesAncestryLedger ancestryLedger;
	private EvolutionChaosTheory evolutionChaos;

	public CascadingWorldDynamics() {
		this.eventSeq = 0;
		this.lastEventId = "";
		this.lastEventType = "";
		this.lastScenarioId = "";
		this.lastDomain = "";
		this.cascadeDepth = 0;
		this.behaviorTree = new BehaviorDecisionTree();
		this.ancestryLedger = null;
		this.evolutionChaos = new EvolutionChaosTheory();
	}

	/** Main-service evolution/mutation chaos (logistic map). Lumina keeps physics chaos. */
	public EvolutionChaosTheory getEvolutionChaos() {
		return this.evolutionChaos;
	}

	/** Bind encyclopedia ancestry ledger (DataStore-backed path dependence). */
	public void bindAncestryLedger(SpeciesAncestryLedger ledger) {
		this.ancestryLedger = ledger;
	}

	public SpeciesAncestryLedger getAncestryLedger() {
		return this.ancestryLedger;
	}

	public String getLastEventId() {
		return this.lastEventId;
	}

	public String getLastEventType() {
		return this.lastEventType;
	}

	public String getLastScenarioId() {
		return this.lastScenarioId;
	}

	public String getLastDomain() {
		return this.lastDomain;
	}

	public int getCascadeDepth() {
		return this.cascadeDepth;
	}

	public BehaviorDecisionTree getBehaviorTree() {
		return this.behaviorTree;
	}

	/**
	 * One simulated day driven by the Behavior Tree + Decision Tree.
	 * Tiny environment deltas shift utility scores across competing options.
	 */
	public String simulateAnimalDay(CascadingAnimal animal, CascadingEnvironment environment) {
		return this.simulateAnimalDayWithContext(animal, environment, 1, 0, 0, 0, 0);
	}

	/**
	 * Full multi-factor Behavior Tree day evaluation incorporating colony population,
	 * temperament (-100..+100), threat level (0..100), Lite crystal resonance (0..100),
	 * and mutation points (0..100).
	 */
	public String simulateAnimalDayWithContext(
		CascadingAnimal animal,
		CascadingEnvironment environment,
		int colonyPopulation,
		int temperamentScore,
		int threatLevel,
		int bondResonance,
		int mutationPoints
	) {
		if (!animal.isAlive()) {
			return "dead";
		}

		int tempAbs = environment.getTemperatureC();
		if (tempAbs < 0) {
			tempAbs = 0 - tempAbs;
		}
		int coldStress = tempAbs - animal.getColdTolerance();
		if (coldStress < 0) {
			coldStress = 0;
		}

		String scenario = this.behaviorTree.evaluateWorldDay(
			animal.getHunger(),
			animal.getEnergy(),
			coldStress,
			environment.getStormIntensity(),
			environment.getFoodAvailability(),
			colonyPopulation,
			temperamentScore,
			threatLevel,
			bondResonance,
			mutationPoints
		);

		// Life-history chaos (Main): can tip borderline cold stress into fur mutation.
		this.evolutionChaos.seedFromLineage(
			animal.getSpeciesId(),
			this.cascadeDepth + 1,
			colonyPopulation,
			environment.getStormIntensity(),
			environment.getTemperatureC()
		);
		if (this.evolutionChaos.shouldForceColdFurMutation(mutationPoints, coldStress)) {
			scenario = "adapt_cold_fur_mutation";
		}

		this.lastScenarioId = scenario;
		this.lastDomain = this.behaviorTree.getLastDomain();
		animal.setLastDecision(scenario);
		this.cascadeDepth = this.cascadeDepth + 1;

		if (scenario.equals("seek_cave_shelter") || scenario.equals("huddle_for_warmth")) {
			return this.stayInShelter(animal, scenario);
		}
		if (scenario.equals("queen_brood_surge") || scenario.equals("colony_swarm_spawn")) {
			animal.recordOffspring();
			animal.addEnergy(-5);
			this.recordEvent(animal, scenario);
			return scenario;
		}
		if (scenario.equals("herd_circle_defense") || scenario.equals("territorial_charge") || scenario.equals("camouflage_hide")) {
			animal.addEnergy(-4);
			this.recordEvent(animal, scenario);
			return scenario;
		}
		if (scenario.equals("resonate_lite_crystal") || scenario.equals("undergo_apex_metamorphosis") || scenario.equals("adapt_cold_fur_mutation")) {
			animal.addEnergy(6);
			this.recordEvent(animal, scenario);
			return scenario;
		}
		return this.goHuntingOrForaging(animal, environment, scenario);
	}

	/**
	 * Player approach decision (e.g., player tries to pet, feed, greet, or is wounded).
	 * Behavior Tree dynamically selects peaceful vs retaliatory option.
	 */
	public String handlePlayerApproach(
		CascadingAnimal animal,
		String playerAction,
		int temperamentScore,
		int trustScore,
		int aggressionScore
	) {
		if (!animal.isAlive()) {
			return "dead";
		}
		String scenario = this.behaviorTree.evaluatePlayerApproach(
			temperamentScore,
			trustScore,
			aggressionScore,
			playerAction
		);
		this.lastScenarioId = scenario;
		this.lastDomain = "player_interaction";
		animal.setLastDecision(scenario);
		this.cascadeDepth = this.cascadeDepth + 1;
		this.recordEvent(animal, scenario);
		return scenario;
	}

	/**
	 * Predation outcome evaluation: eating prey stays ecologically neutral (0);
	 * killing without eating flags sport killing / surplus slaughter for temperament PSA.
	 */
	public String resolvePredation(
		CascadingAnimal animal,
		boolean atePrey,
		int killCount,
		int colonyPopulation
	) {
		if (!animal.isAlive()) {
			return "dead";
		}
		String scenario = this.behaviorTree.evaluatePredationOutcome(
			atePrey,
			killCount,
			animal.getHunger(),
			colonyPopulation
		);
		this.lastScenarioId = scenario;
		this.lastDomain = "predation";
		animal.setLastDecision(scenario);
		if (atePrey) {
			animal.addHunger(-25);
			animal.addEnergy(10);
		} else {
			animal.addEnergy(-6);
		}
		this.cascadeDepth = this.cascadeDepth + 1;
		this.recordEvent(animal, scenario);
		return scenario;
	}

	private String stayInShelter(CascadingAnimal animal, String scenario) {
		animal.addEnergy(-4);
		animal.addHunger(6);
		String eventType = scenario;
		if (animal.getEnergy() <= 0 || animal.getHunger() >= 100) {
			animal.kill("starved_in_shelter");
			eventType = "starved_in_shelter";
		}
		this.recordEvent(animal, eventType);
		return eventType;
	}

	private String goHuntingOrForaging(CascadingAnimal animal, CascadingEnvironment environment, String scenario) {
		int foodRoll = environment.getFoodAvailability();
		if (foodRoll >= 40) {
			animal.addEnergy(12);
			animal.addHunger(-20);
			this.recordEvent(animal, scenario);
		} else {
			animal.addEnergy(-6);
			animal.addHunger(8);
			this.recordEvent(animal, "found_nothing");
		}

		if (environment.getStormIntensity() >= 8 && animal.getEnergy() < 40) {
			animal.kill("predator_or_exposure");
			this.recordEvent(animal, "injury_or_death");
			return "injury_or_death";
		}

		if (animal.getHunger() < 55 && animal.getMateId().equals("")) {
			animal.setMateId(animal.getSpeciesId() + "_mate_" + animal.getGeneration());
			this.recordEvent(animal, "found_mate");
		}

		if (!animal.getMateId().equals("") && animal.getEnergy() >= 35) {
			animal.recordOffspring();
			this.recordEvent(animal, "reproduced");
		}

		if (animal.getOffspringCount() > 0 && environment.getFoodAvailability() < 35) {
			animal.setTerritoryId(environment.getBiomeId() + "_migrated_" + animal.getGeneration());
			this.recordEvent(animal, "migrated");
			return "migrated";
		}

		return animal.getLastEvent();
	}

	/**
	 * Async thin-fact hook: emits notable cascade events to Metadata -> Kafka without
	 * occupying real-time gameplay network buffers.
	 */
	public String emitThinFact(CascadingAnimal animal, int atSeconds) {
		if (this.lastEventId.equals("")) {
			return "";
		}
		return FactEmitter.cascadeEvent(this.lastEventId, atSeconds, animal.getAnimalId(), animal.getSpeciesId(), this.lastEventType, this.cascadeDepth);
	}

	/** Async Behavior Tree decision fact for Kafka ingestion. */
	public String emitBehaviorFact(CascadingAnimal animal, int atSeconds, int colonyPopulation, int temperamentScore) {
		if (this.lastEventId.equals("") || this.lastScenarioId.equals("")) {
			return "";
		}
		return FactEmitter.behaviorDecision(
			this.lastEventId,
			atSeconds,
			animal.getAnimalId(),
			animal.getSpeciesId(),
			this.lastScenarioId,
			this.lastDomain,
			colonyPopulation,
			temperamentScore
		);
	}

	/** Async Player Interaction fact for Kafka -> dual-axis PSA temperament grading. */
	public String emitPlayerInteractionFact(CascadingAnimal animal, int atSeconds, String playerAction) {
		if (this.lastEventId.equals("") || this.lastScenarioId.equals("")) {
			return "";
		}
		return FactEmitter.playerInteraction(
			this.lastEventId,
			atSeconds,
			animal.getAnimalId(),
			animal.getSpeciesId(),
			playerAction,
			this.lastScenarioId,
			this.behaviorTree.getLastTemperamentDelta()
		);
	}

	/** Async Predation fact for Kafka -> distinguishes kill-to-eat vs kill-for-sport. */
	public String emitPredationFact(CascadingAnimal animal, int atSeconds, int killCount) {
		if (this.lastEventId.equals("") || this.lastScenarioId.equals("")) {
			return "";
		}
		return FactEmitter.predationResolved(
			this.lastEventId,
			atSeconds,
			animal.getAnimalId(),
			animal.getSpeciesId(),
			this.lastScenarioId,
			this.behaviorTree.getLastAtePrey(),
			killCount
		);
	}

	private void recordEvent(CascadingAnimal animal, String eventType) {
		this.eventSeq = this.eventSeq + 1;
		String parent = this.lastEventId;
		this.lastEventId = animal.getAnimalId() + "_e" + this.eventSeq;
		this.lastEventType = eventType;
		if (parent.equals("")) {
			animal.setLastEvent(eventType);
		} else {
			animal.setLastEvent(eventType + "<-" + parent);
		}
		CascadingWorldEvent node = new CascadingWorldEvent(
			this.lastEventId,
			animal.getAnimalId(),
			eventType,
			animal.getGeneration(),
			parent,
			animal.getLastDecision()
		);
		if (this.ancestryLedger != null) {
			this.ancestryLedger.recordEvent(node);
		}
	}

	/**
	 * Mechanism B: only inherited coldTolerance + generation advance.
	 * Experiences do not copy; survival/reproduction gates what continues.
	 */
	public CascadingAnimal spawnOffspring(CascadingAnimal parent, int inheritedColdTolerance) {
		if (!parent.isAlive()) {
			return null;
		}
		if (parent.getOffspringCount() < 1) {
			return null;
		}
		String childId = parent.getAnimalId() + "_g" + (parent.getGeneration() + 1);
		CascadingAnimal child = new CascadingAnimal(
			childId,
			parent.getSpeciesId(),
			55,
			20,
			inheritedColdTolerance,
			parent.getGeneration() + 1
		);
		child.setTerritoryId(parent.getTerritoryId());
		this.recordEvent(child, "born");
		return child;
	}
}
