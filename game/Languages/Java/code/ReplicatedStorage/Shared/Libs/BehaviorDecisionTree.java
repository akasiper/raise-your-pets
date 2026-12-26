package com.siper_studios.raise_your_pets.shared;

/**
 * Behavior Tree + Utility Decision Tree for Raise Your Pets animals and species.
 *
 * Replaces predictable fixed state machines: each tick or notable interaction evaluates
 * situational factors (needs, weather, colony numbers, temperament, player action,
 * predation outcome, bond resonance, mutations) and picks the highest-utility branch
 * from the canonical 10-domain / 120-scenario catalog shared with Metadata (Go) and
 * Open Cloud PSA grading (Python).
 *
 * Async-by-design architecture:
 * - Local light evaluation picks immediate scenario choices here.
 * - Cross-species & ecosystem state updates are emitted asynchronously as thin facts
 *   via FactEmitter -> Metadata POST /events/ingest -> Kafka -> Redis memo -> Open Cloud,
 *   intentionally keeping non-live animal/CPU state off priority network buffer pipelines.
 */
public class BehaviorDecisionTree {
	private String lastScenarioId;
	private String lastDomain;
	private String lastBranch;
	private int lastPowerWeight;
	private int lastTemperamentDelta;
	private boolean lastAtePrey;
	private int lastWinningScore;

	public BehaviorDecisionTree() {
		this.lastScenarioId = "graze_meadow";
		this.lastDomain = "sustenance";
		this.lastBranch = "Survival";
		this.lastPowerWeight = 1;
		this.lastTemperamentDelta = 8;
		this.lastAtePrey = false;
		this.lastWinningScore = 10;
	}

	public String getLastScenarioId() {
		return this.lastScenarioId;
	}

	public String getLastDomain() {
		return this.lastDomain;
	}

	public String getLastBranch() {
		return this.lastBranch;
	}

	public int getLastPowerWeight() {
		return this.lastPowerWeight;
	}

	public int getLastTemperamentDelta() {
		return this.lastTemperamentDelta;
	}

	public boolean getLastAtePrey() {
		return this.lastAtePrey;
	}

	public int getLastWinningScore() {
		return this.lastWinningScore;
	}

	private String selectResult(String scenarioId, String domain, String branch, int powerWeight, int temperamentDelta, boolean atePrey, int score) {
		this.lastScenarioId = scenarioId;
		this.lastDomain = domain;
		this.lastBranch = branch;
		this.lastPowerWeight = powerWeight;
		this.lastTemperamentDelta = temperamentDelta;
		this.lastAtePrey = atePrey;
		this.lastWinningScore = score;
		return scenarioId;
	}

	/**
	 * Player Interaction subtree: evaluates player gestures (pet, treat, greet, wounded,
	 * approach) against species temperament (-100..+100), trust (0..100), and aggression (0..100).
	 * Multiple options compete via utility scores instead of rigid state transitions.
	 */
	public String evaluatePlayerApproach(int temperamentScore, int trustScore, int aggressionScore, String playerAction) {
		int allowPetUtility = 0;
		int nuzzleUtility = 0;
		int shieldUtility = 0;
		int guideUtility = 0;
		int fleeUtility = 35;
		int retaliateUtility = 0;
		int attackUtility = 0;

		if (playerAction.equals("pet") || playerAction.equals("treat") || playerAction.equals("greet")) {
			allowPetUtility = 40 + temperamentScore + trustScore - aggressionScore;
			if (trustScore >= 70 && temperamentScore >= 25) {
				nuzzleUtility = allowPetUtility + 15;
			}
			retaliateUtility = 25 + aggressionScore - temperamentScore - (trustScore / 2);
		}
		if (playerAction.equals("wounded")) {
			shieldUtility = 60 + temperamentScore + trustScore;
		}
		if (playerAction.equals("explore")) {
			guideUtility = 45 + temperamentScore + (trustScore / 2);
		}
		if (temperamentScore <= -25 || aggressionScore >= 75) {
			attackUtility = 40 + aggressionScore - temperamentScore;
		}
		if (trustScore < 30 && aggressionScore < 55) {
			fleeUtility = 50 + (40 - trustScore);
		}

		// Pick highest-utility option across all competing player-interaction actions.
		String best = "flee_player_peacefully";
		String domain = "player_interaction";
		int bestScore = fleeUtility;
		int bestPower = 1;
		int bestTemp = 12;

		if (allowPetUtility > bestScore) {
			best = "allow_player_pet";
			bestScore = allowPetUtility;
			bestPower = 1;
			bestTemp = 20;
		}
		if (nuzzleUtility > bestScore) {
			best = "nuzzle_player_hand";
			bestScore = nuzzleUtility;
			bestPower = 1;
			bestTemp = 24;
		}
		if (shieldUtility > bestScore) {
			best = "shield_wounded_player";
			bestScore = shieldUtility;
			bestPower = 8;
			bestTemp = 36;
		}
		if (guideUtility > bestScore) {
			best = "guide_player_to_resource";
			bestScore = guideUtility;
			bestPower = 3;
			bestTemp = 28;
		}
		if (retaliateUtility > bestScore) {
			best = "retaliate_against_pet";
			bestScore = retaliateUtility;
			bestPower = 5;
			bestTemp = -26;
		}
		if (attackUtility > bestScore) {
			best = "unprovoked_attack_player";
			bestScore = attackUtility;
			bestPower = 8;
			bestTemp = -40;
		}

		return this.selectResult(best, domain, "PlayerSocial", bestPower, bestTemp, false, bestScore);
	}

	/**
	 * Predation Resolution subtree: explicitly separates ecological survival killing
	 * (eating prey -> neutral temperament 0) from killing for sport without eating
	 * (heavy malevolence penalty -> Harmful / Malevolent temperament axis).
	 */
	public String evaluatePredationOutcome(boolean atePrey, int killCount, int hunger, int colonyPopulation) {
		if (atePrey) {
			if (colonyPopulation >= 4 && killCount >= 1) {
				return this.selectResult("share_kill_with_pack", "predation", "Predation", 5, 12, true, 90);
			}
			return this.selectResult("kill_and_eat_prey", "predation", "Predation", 5, 0, true, 85);
		}
		if (killCount >= 3) {
			return this.selectResult("overkill_surplus_slaughter", "predation", "Predation", 8, -42, false, 95);
		}
		if (hunger < 25) {
			return this.selectResult("kill_for_sport_uneaten", "predation", "Predation", 7, -32, false, 90);
		}
		return this.selectResult("maim_and_abandon", "predation", "Predation", 5, -38, false, 80);
	}

	/**
	 * World-Day Behavior Tree + Utility Decision Tree:
	 * Weighs Shelter/Migration, Defense, Colony Swarm Breeding, Sustenance, Predation,
	 * Bonding, Evolution, and World Impact dynamically from situational factors.
	 */
	public String evaluateWorldDay(
		int hunger,
		int energy,
		int coldStress,
		int stormIntensity,
		int foodAvailability,
		int colonyPopulation,
		int temperamentScore,
		int threatLevel,
		int bondResonance,
		int mutationPoints
	) {
		int shelterUtility = (coldStress * 2) + (stormIntensity * 6);
		if (energy < 25) {
			shelterUtility = shelterUtility + 35;
		}

		int huntUtility = hunger + (foodAvailability / 2) - (coldStress / 2) - (stormIntensity * 3);
		int forageUtility = (hunger / 2) + foodAvailability - (stormIntensity * 2);
		int swarmUtility = 0;
		if (colonyPopulation >= 50) {
			swarmUtility = 75 + (colonyPopulation / 20);
		} else {
			if (colonyPopulation >= 15) {
				swarmUtility = 55 + (colonyPopulation / 5);
			}
		}

		int defenseUtility = threatLevel * 2;
		if (colonyPopulation >= 6 && threatLevel >= 30) {
			defenseUtility = defenseUtility + 25;
		}

		int evolutionUtility = 0;
		if (mutationPoints >= 75) {
			evolutionUtility = 85;
		} else {
			if (mutationPoints >= 45 && coldStress >= 20) {
				evolutionUtility = 65;
			}
		}

		int bondingUtility = 0;
		if (bondResonance >= 50 && temperamentScore >= 10) {
			bondingUtility = 60 + (bondResonance / 3);
		}

		// Select winning branch by highest utility score
		String bestScenario = "graze_meadow";
		String bestDomain = "sustenance";
		String bestBranch = "Survival";
		int bestScore = 20;
		int bestPower = 1;
		int bestTemp = 8;
		boolean bestAte = false;

		if (shelterUtility > bestScore) {
			if (colonyPopulation >= 4 && coldStress >= 15) {
				bestScenario = "huddle_for_warmth";
				bestTemp = 12;
				bestPower = 3;
			} else {
				bestScenario = "seek_cave_shelter";
				bestTemp = 4;
				bestPower = 2;
			}
			bestDomain = "shelter_migration";
			bestBranch = "Migration";
			bestScore = shelterUtility;
			bestAte = false;
		}

		if (forageUtility > bestScore) {
			bestScenario = "forage_berries";
			bestDomain = "sustenance";
			bestBranch = "Survival";
			bestScore = forageUtility;
			bestPower = 1;
			bestTemp = 6;
			bestAte = false;
		}

		if (huntUtility > bestScore) {
			if (colonyPopulation >= 4) {
				bestScenario = "pack_hunt";
				bestPower = 7;
				bestTemp = 0;
				bestAte = true;
			} else {
				bestScenario = "kill_and_eat_prey";
				bestPower = 5;
				bestTemp = 0;
				bestAte = true;
			}
			bestDomain = "predation";
			bestBranch = "Predation";
			bestScore = huntUtility;
		}

		if (defenseUtility > bestScore) {
			if (colonyPopulation >= 6) {
				bestScenario = "herd_circle_defense";
				bestPower = 7;
				bestTemp = 10;
			} else {
				if (temperamentScore <= -20) {
					bestScenario = "territorial_charge";
					bestPower = 6;
					bestTemp = -18;
				} else {
					bestScenario = "camouflage_hide";
					bestPower = 3;
					bestTemp = 5;
				}
			}
			bestDomain = "defense";
			bestBranch = "Defense";
			bestScore = defenseUtility;
			bestAte = false;
		}

		if (swarmUtility > bestScore) {
			if (colonyPopulation >= 50) {
				bestScenario = "queen_brood_surge";
				bestPower = 11;
				bestTemp = -6;
			} else {
				bestScenario = "colony_swarm_spawn";
				bestPower = 9;
				bestTemp = -4;
			}
			bestDomain = "breeding";
			bestBranch = "Reproduction";
			bestScore = swarmUtility;
			bestAte = false;
		}

		if (bondingUtility > bestScore) {
			bestScenario = "resonate_lite_crystal";
			bestDomain = "bonding";
			bestBranch = "Bonding";
			bestScore = bondingUtility;
			bestPower = 6;
			bestTemp = 20;
			bestAte = false;
		}

		if (evolutionUtility > bestScore) {
			if (mutationPoints >= 75) {
				bestScenario = "undergo_apex_metamorphosis";
				bestPower = 12;
				bestTemp = 0;
			} else {
				bestScenario = "adapt_cold_fur_mutation";
				bestPower = 6;
				bestTemp = 4;
			}
			bestDomain = "evolution";
			bestBranch = "Evolution";
			bestScore = evolutionUtility;
			bestAte = false;
		}

		return this.selectResult(bestScenario, bestDomain, bestBranch, bestPower, bestTemp, bestAte, bestScore);
	}

	public static boolean isSurvivalKill(String scenarioId) {
		if (scenarioId.equals("kill_and_eat_prey") || scenarioId.equals("pack_hunt") || scenarioId.equals("share_kill_with_pack")) {
			return true;
		}
		return false;
	}

	public static boolean isSportKill(String scenarioId) {
		if (scenarioId.equals("kill_for_sport_uneaten") || scenarioId.equals("overkill_surplus_slaughter") || scenarioId.equals("maim_and_abandon") || scenarioId.equals("toy_with_wounded_prey")) {
			return true;
		}
		return false;
	}
}
