package com.siper_studios.raise_your_pets.server;

/**
 * Storyline face: resolve conflicts between smart civilizations
 * (Librants / Aecians and future species) while traveling planet to planet.
 *
 * Distinct from free-play bonding/breeding of lesser life forms.
 * Supports linear ward acts + random conflict events.
 */
public class ConflictResolutionService {
	private String planetId;
	private String factionA;
	private String factionB;
	private String stance;
	private int tension;
	private int mediationProgress;
	private boolean resolved;
	private boolean randomEvent;
	private String outcome;

	public ConflictResolutionService(String planetId, String factionA, String factionB, boolean randomEvent) {
		this.planetId = planetId;
		this.factionA = factionA;
		this.factionB = factionB;
		this.stance = "neutral";
		this.tension = 50;
		this.mediationProgress = 0;
		this.resolved = false;
		this.randomEvent = randomEvent;
		this.outcome = "";
	}

	public String getPlanetId() {
		return this.planetId;
	}

	public String getFactionA() {
		return this.factionA;
	}

	public String getFactionB() {
		return this.factionB;
	}

	public String getStance() {
		return this.stance;
	}

	public int getTension() {
		return this.tension;
	}

	public int getMediationProgress() {
		return this.mediationProgress;
	}

	public boolean isResolved() {
		return this.resolved;
	}

	public boolean isRandomEvent() {
		return this.randomEvent;
	}

	public String getOutcome() {
		return this.outcome;
	}

	/**
	 * Terraformer alignment: "protect_a" | "protect_b" | "mediate" | "exploit".
	 * protect_a example: shield Librants; protect_b: side with Aecians.
	 */
	public void chooseStance(String nextStance) {
		if (this.resolved) {
			return;
		}
		this.stance = nextStance;
		if (nextStance.equals("mediate")) {
			this.tension = clamp(this.tension - 5, 0, 100);
		} else {
			if (nextStance.equals("exploit")) {
				this.tension = clamp(this.tension + 15, 0, 100);
			} else {
				this.tension = clamp(this.tension + 8, 0, 100);
			}
		}
	}

	/**
	 * Advance mediation / intervention. Returns true when conflict closes.
	 */
	public boolean advance(int effort) {
		if (this.resolved) {
			return true;
		}
		if (this.stance.equals("mediate")) {
			this.mediationProgress = clamp(this.mediationProgress + effort + 5, 0, 100);
			this.tension = clamp(this.tension - (effort / 2), 0, 100);
		} else {
			if (this.stance.equals("exploit")) {
				this.mediationProgress = clamp(this.mediationProgress + (effort / 3), 0, 100);
				this.tension = clamp(this.tension + effort, 0, 100);
			} else {
				this.mediationProgress = clamp(this.mediationProgress + effort, 0, 100);
				this.tension = clamp(this.tension + (effort / 4), 0, 100);
			}
		}
		if (this.mediationProgress >= 100) {
			this.resolved = true;
			this.outcome = this.buildOutcome();
			return true;
		}
		if (this.tension >= 100) {
			this.resolved = true;
			this.outcome = "escalated_war";
			return true;
		}
		return false;
	}

	private String buildOutcome() {
		if (this.stance.equals("mediate")) {
			return "ceasefire";
		}
		if (this.stance.equals("protect_a")) {
			return "faction_a_secured";
		}
		if (this.stance.equals("protect_b")) {
			return "faction_b_secured";
		}
		if (this.stance.equals("exploit")) {
			return "lite_extracted";
		}
		return "stalemate";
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
