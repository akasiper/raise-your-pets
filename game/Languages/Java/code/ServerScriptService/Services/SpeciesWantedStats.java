package com.siper_studios.raise_your_pets.server;

/**
 * Dual-Axis Species PSA Grading + Most Wanted ranking.
 *
 * Persisted via Open Cloud DataStore `SpeciesWanted` (fed asynchronously via
 * Kafka -> Metadata Behavior Tree -> Open Cloud, intentionally off live hot buffers).
 *
 * Axis 1 — Power / Threat Potential Letter Grade: F, D, C, B, A, S, SS, SSS, SSS+
 *   Driven by breeding & colony power-in-numbers (e.g., mega-ant swarms), bonding,
 *   hoarding, discovery, and behavior-tree power weights.
 *
 * Axis 2 — Temperament / Peacefulness Rating (separate sub-rating under the letter grade):
 *   T+ Benevolent | P Peaceful | N Neutral | W Wary | H Harmful | M Malevolent
 *   Computed as a collective weighted average across all observed behavioral actions:
 *   - Killing to eat (`recordSurvivalKill`) stays neutral (0 penalty).
 *   - Killing for sport without eating (`recordSportKill`) pulls toward Harmful / Malevolent.
 *   - Allowing player petting (`recordPeacefulInteraction`) lifts toward Peaceful / Benevolent.
 *   - Retaliating / attacking players (`recordHostileInteraction`) pulls toward Harmful / Malevolent.
 */
public class SpeciesWantedStats {
	private String speciesId;
	private int breedEvents;
	private int bondEvents;
	private int dropHoardDays;
	private int killEvents;
	private int survivalKills;
	private int sportKills;
	private int peacefulInteractions;
	private int hostileInteractions;
	private int colonyPopulation;
	private int tradeEvents;
	private int discoveryScans;
	private int behaviorPowerSum;
	private int behaviorEventCount;
	private int temperamentWeightedSum;
	private int temperamentTotalWeight;
	private int score;
	private String grade;
	private int previousScore;
	private int temperamentScore;
	private String temperamentGrade;
	private String temperamentLabel;

	public SpeciesWantedStats(String speciesId) {
		this.speciesId = speciesId;
		this.breedEvents = 0;
		this.bondEvents = 0;
		this.dropHoardDays = 0;
		this.killEvents = 0;
		this.survivalKills = 0;
		this.sportKills = 0;
		this.peacefulInteractions = 0;
		this.hostileInteractions = 0;
		this.colonyPopulation = 1;
		this.tradeEvents = 0;
		this.discoveryScans = 0;
		this.behaviorPowerSum = 0;
		this.behaviorEventCount = 0;
		// Neutral smoothing prior (weight=2, sum=0) so one stray action never brands a species.
		this.temperamentWeightedSum = 0;
		this.temperamentTotalWeight = 2;
		this.score = 40;
		this.grade = "D";
		this.previousScore = 40;
		this.temperamentScore = 0;
		this.temperamentGrade = "N";
		this.temperamentLabel = "Neutral";
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public int getBreedEvents() {
		return this.breedEvents;
	}

	public int getBondEvents() {
		return this.bondEvents;
	}

	public int getDropHoardDays() {
		return this.dropHoardDays;
	}

	public int getKillEvents() {
		return this.killEvents;
	}

	public int getSurvivalKills() {
		return this.survivalKills;
	}

	public int getSportKills() {
		return this.sportKills;
	}

	public int getPeacefulInteractions() {
		return this.peacefulInteractions;
	}

	public int getHostileInteractions() {
		return this.hostileInteractions;
	}

	public int getColonyPopulation() {
		return this.colonyPopulation;
	}

	public int getTradeEvents() {
		return this.tradeEvents;
	}

	public int getDiscoveryScans() {
		return this.discoveryScans;
	}

	public int getScore() {
		return this.score;
	}

	public String getGrade() {
		return this.grade;
	}

	public int getPreviousScore() {
		return this.previousScore;
	}

	public int getTemperamentScore() {
		return this.temperamentScore;
	}

	public String getTemperamentGrade() {
		return this.temperamentGrade;
	}

	public String getTemperamentLabel() {
		return this.temperamentLabel;
	}

	public void recordBreed() {
		this.breedEvents = this.breedEvents + 1;
		this.recompute();
	}

	public void recordBond() {
		this.bondEvents = this.bondEvents + 1;
		this.recompute();
	}

	public void recordHoardDay(int days) {
		if (days > 0) {
			this.dropHoardDays = this.dropHoardDays + days;
		}
		this.recompute();
	}

	public void recordKill() {
		this.killEvents = this.killEvents + 1;
		this.recompute();
	}

	/** Ecological kill-to-eat: neutral temperament (0), does not mark species evil. */
	public void recordSurvivalKill() {
		this.killEvents = this.killEvents + 1;
		this.survivalKills = this.survivalKills + 1;
		this.recordBehavior(5, 0, 1);
	}

	/** Uneaten kill-for-sport: heavy negative pull on the temperament axis. */
	public void recordSportKill() {
		this.killEvents = this.killEvents + 1;
		this.sportKills = this.sportKills + 1;
		this.recordBehavior(7, -85, 2);
	}

	/** Player allowed to pet / nuzzle / bond peacefully. */
	public void recordPeacefulInteraction() {
		this.peacefulInteractions = this.peacefulInteractions + 1;
		this.recordBehavior(2, 55, 2);
	}

	/** Retaliated against pet / unprovoked attack on player. */
	public void recordHostileInteraction() {
		this.hostileInteractions = this.hostileInteractions + 1;
		this.recordBehavior(6, -75, 2);
	}

	/** Updates colony swarm size (power-in-numbers threat scaling for mega-ants, etc.). */
	public void setColonyPopulation(int population) {
		if (population > 0) {
			this.colonyPopulation = population;
		}
		this.recompute();
	}

	/** Records any of the 120 behavior-tree scenarios into the collective weighted averages. */
	public void recordBehavior(int powerWeight, int normalizedTemperament, int weight) {
		int w = weight;
		if (w < 1) {
			w = 1;
		}
		this.behaviorPowerSum = this.behaviorPowerSum + powerWeight;
		this.behaviorEventCount = this.behaviorEventCount + 1;
		this.temperamentWeightedSum = this.temperamentWeightedSum + (normalizedTemperament * w);
		this.temperamentTotalWeight = this.temperamentTotalWeight + w;
		this.recompute();
	}

	public void recordTrade() {
		this.tradeEvents = this.tradeEvents + 1;
		this.recompute();
	}

	public void recordDiscoveryScan() {
		this.discoveryScans = this.discoveryScans + 1;
		this.recompute();
	}

	private int colonyPowerBonus() {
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

	/**
	 * Recomputes both PSA axes:
	 * 1) Power/Threat score 0..100 -> F..SSS+
	 * 2) Collective weighted-average Temperament -100..+100 -> T+..M
	 */
	public void recompute() {
		this.previousScore = this.score;
		int nextScore = 40;
		nextScore = nextScore + (this.breedEvents * 2);
		nextScore = nextScore + this.bondEvents;
		nextScore = nextScore + (this.dropHoardDays / 3);
		nextScore = nextScore + (this.discoveryScans / 4);
		nextScore = nextScore - (this.killEvents / 5);
		nextScore = nextScore + this.colonyPowerBonus();
		if (this.behaviorEventCount > 0) {
			int avgPower = this.behaviorPowerSum / this.behaviorEventCount;
			nextScore = nextScore + (avgPower * 2);
		}
		if (this.tradeEvents > this.breedEvents * 3) {
			nextScore = nextScore - 8;
		}
		if (nextScore < 0) {
			nextScore = 0;
		}
		if (nextScore > 100) {
			nextScore = 100;
		}
		this.score = nextScore;
		this.grade = gradeForScore(this.score);

		int avgTemp = this.temperamentWeightedSum / this.temperamentTotalWeight;
		if (avgTemp < -100) {
			avgTemp = -100;
		}
		if (avgTemp > 100) {
			avgTemp = 100;
		}
		this.temperamentScore = avgTemp;
		this.refreshTemperamentRating();
	}

	private void refreshTemperamentRating() {
		if (this.temperamentScore >= 40) {
			this.temperamentGrade = "T+";
			this.temperamentLabel = "Benevolent";
			return;
		}
		if (this.temperamentScore >= 15) {
			this.temperamentGrade = "P";
			this.temperamentLabel = "Peaceful";
			return;
		}
		if (this.temperamentScore > -15) {
			this.temperamentGrade = "N";
			this.temperamentLabel = "Neutral";
			return;
		}
		if (this.temperamentScore > -35) {
			this.temperamentGrade = "W";
			this.temperamentLabel = "Wary";
			return;
		}
		if (this.temperamentScore > -65) {
			this.temperamentGrade = "H";
			this.temperamentLabel = "Harmful";
			return;
		}
		this.temperamentGrade = "M";
		this.temperamentLabel = "Malevolent";
	}

	public String gradeLabel() {
		return gradeForScore(this.score);
	}

	public static String gradeForScore(int s) {
		if (s >= 98) {
			return "SSS+";
		}
		if (s >= 96) {
			return "SSS";
		}
		if (s >= 93) {
			return "SS";
		}
		if (s >= 90) {
			return "S";
		}
		if (s >= 80) {
			return "A";
		}
		if (s >= 70) {
			return "B";
		}
		if (s >= 55) {
			return "C";
		}
		if (s >= 40) {
			return "D";
		}
		return "F";
	}

	public String combinedPsaLabel() {
		return this.grade + " - " + this.temperamentLabel;
	}

	/**
	 * True when letter grade drifted since last recompute (for Discord / UI deltas).
	 */
	public boolean gradeDrifted() {
		String prev = gradeForScore(this.previousScore);
		if (prev.equals(this.grade)) {
			return false;
		}
		return true;
	}

	/**
	 * Payload shape for DataStore species_<id> keys.
	 */
	public String debugSummary() {
		return this.speciesId + " " + this.grade + "(" + this.score + ") "
			+ this.temperamentLabel + "(" + this.temperamentGrade + ":" + this.temperamentScore + ")"
			+ " colony=" + this.colonyPopulation
			+ " breeds=" + this.breedEvents
			+ " bonds=" + this.bondEvents
			+ " sportKills=" + this.sportKills;
	}
}
