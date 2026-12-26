package com.siper_studios.raise_your_pets.shared;

/**
 * Free-play breeding / mutation investment & colony power-in-numbers on a planet.
 *
 * Why players stay: long breed runs -> evolved ultimate lineage -> bond yields ultimate skill
 * into Artifact / VR / alchemy. Breed counts & colony swarm populations (e.g. mega-ants)
 * feed Dual-Axis SpeciesWanted PSA grading asynchronously via Kafka.
 */
public class SpeciesBreeding {
	private String speciesId;
	private String displayName;
	private int generation;
	private int mutationPoints;
	private int breedCount;
	private int colonyPopulation;
	private int sharedGeneBest;
	private String offspringId;
	private String dominantTrait;
	private boolean ultimateLineage;
	private int ultimateSkillPower;
	private EvolutionChaosTheory evolutionChaos;

	public SpeciesBreeding(String speciesId, String displayName) {
		this.speciesId = speciesId;
		this.displayName = displayName;
		this.generation = 1;
		this.mutationPoints = 0;
		this.breedCount = 0;
		this.colonyPopulation = 1;
		this.sharedGeneBest = 0;
		this.offspringId = "";
		this.dominantTrait = "";
		this.ultimateLineage = false;
		this.ultimateSkillPower = 0;
		this.evolutionChaos = new EvolutionChaosTheory();
	}

	public EvolutionChaosTheory getEvolutionChaos() {
		return this.evolutionChaos;
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public String getDisplayName() {
		return this.displayName;
	}

	public int getGeneration() {
		return this.generation;
	}

	public int getMutationPoints() {
		return this.mutationPoints;
	}

	public int getBreedCount() {
		return this.breedCount;
	}

	public int getColonyPopulation() {
		return this.colonyPopulation;
	}

	public int getSharedGeneBest() {
		return this.sharedGeneBest;
	}

	public String getOffspringId() {
		return this.offspringId;
	}

	public String getDominantTrait() {
		return this.dominantTrait;
	}

	public boolean isUltimateLineage() {
		return this.ultimateLineage;
	}

	public int getUltimateSkillPower() {
		return this.ultimateSkillPower;
	}

	/**
	 * Breed two compatible parents on the current planet.
	 * sharedGenes: overlap count; biomePressure: environmental mutation push (0-100).
	 */
	public boolean breed(String parentAId, String parentBId, int sharedGenes, int biomePressure, String traitHint) {
		if (parentAId.equals("") || parentBId.equals("")) {
			return false;
		}
		if (parentAId.equals(parentBId)) {
			return false;
		}
		if (sharedGenes < 1) {
			return false;
		}
		this.breedCount = this.breedCount + 1;
		this.generation = this.generation + 1;
		this.colonyPopulation = this.colonyPopulation + 1;
		if (sharedGenes > this.sharedGeneBest) {
			this.sharedGeneBest = sharedGenes;
		}
		// Local logistic-map chaos (not Lumina physics). Tiny biomePressure deltas diverge gains.
		this.evolutionChaos.seedFromLineage(
			this.speciesId,
			this.generation,
			this.breedCount,
			biomePressure,
			biomePressure
		);
		int gain = this.evolutionChaos.mutationPressureBoost(biomePressure, sharedGenes);
		this.mutationPoints = this.mutationPoints + gain;
		if (!traitHint.equals("")) {
			this.dominantTrait = traitHint;
		}
		this.offspringId = this.speciesId + "_g" + this.generation + "_" + this.breedCount;
		this.refreshUltimate();
		return true;
	}

	/**
	 * Record a multi-offspring colony spawn (e.g., mega-ant queen brood surge).
	 * Power-in-numbers scales threat potential cleanly on the PSA Power axis.
	 */
	public int recordColonySpawn(int addedMembers) {
		if (addedMembers > 0) {
			this.colonyPopulation = this.colonyPopulation + addedMembers;
			this.breedCount = this.breedCount + 1;
		}
		return this.colonyPopulation;
	}

	/** Threat bonus contributed by colony size (power in numbers). */
	public int colonyThreatBonus() {
		if (this.colonyPopulation >= 500) {
			return 18;
		}
		if (this.colonyPopulation >= 100) {
			return 12;
		}
		if (this.colonyPopulation >= 25) {
			return 7;
		}
		if (this.colonyPopulation >= 8) {
			return 3;
		}
		return 0;
	}

	/** Maps current lineage state to the canonical 120-scenario breeding/evolution ID. */
	public String breedingScenarioHint() {
		if (this.ultimateLineage) {
			return "undergo_apex_metamorphosis";
		}
		if (this.colonyPopulation >= 50) {
			return "queen_brood_surge";
		}
		if (this.colonyPopulation >= 15) {
			return "colony_swarm_spawn";
		}
		return "lay_clutch";
	}

	/**
	 * Ultimate gate: long free-play investment (gens + mutation pressure).
	 */
	public void refreshUltimate() {
		boolean latch = this.evolutionChaos.shouldLatchApexMetamorphosis(
			this.generation,
			this.mutationPoints
		);
		if (latch) {
			this.ultimateLineage = true;
			this.ultimateSkillPower = clamp(80 + (this.mutationPoints / 10), 80, 100);
		} else {
			this.ultimateLineage = false;
			this.ultimateSkillPower = 0;
		}
	}

	/**
	 * Skill power offered when bonding the current offspring / lineage.
	 */
	public int bondSkillPower() {
		if (this.ultimateLineage) {
			return this.ultimateSkillPower;
		}
		return clamp(15 + this.mutationPoints + (this.sharedGeneBest * 2), 15, 70);
	}

	/**
	 * Suggested skill kind for imprint — weaker lineages often yield support skills
	 * (taunt etc.) that still shine in combos.
	 */
	public String suggestedSkillKind() {
		if (this.ultimateLineage) {
			return "ultimate";
		}
		if (this.mutationPoints < 20) {
			return "taunt";
		}
		if (this.mutationPoints < 40) {
			return "buff";
		}
		if (this.mutationPoints < 60) {
			return "mobility";
		}
		return "offense";
	}

	/**
	 * Encyclopedia / UI label for discovery progress.
	 */
	public String encyclopediaLabel() {
		String tier = "common";
		if (this.ultimateLineage) {
			tier = "ultimate";
		} else {
			if (this.generation >= 4) {
				tier = "evolved";
			} else {
				if (this.breedCount >= 3) {
					tier = "studied";
				}
			}
		}
		return this.displayName + " [" + tier + " g" + this.generation + " pop=" + this.colonyPopulation + "]";
	}

	public static int clamp(int value, int min, int max) {
		if (value < min) {
			return min;
		}
		if (value > max) {
			return max;
		}
		return value;
	}
}
