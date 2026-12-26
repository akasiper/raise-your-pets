package com.siper_studios.raise_your_pets.shared;

/**
 * Individual life-history actor for Cascading World Dynamics.
 * Experiences diverge immediately; genes only pass when reproduce succeeds.
 */
public class CascadingAnimal {
	private String animalId;
	private String speciesId;
	private int energy;
	private int hunger;
	private int coldTolerance;
	private String mateId;
	private int offspringCount;
	private String territoryId;
	private int generation;
	private boolean alive;
	private String lastDecision;
	private String lastEvent;

	public CascadingAnimal(String animalId, String speciesId, int energy, int hunger, int coldTolerance, int generation) {
		this.animalId = animalId;
		this.speciesId = speciesId;
		this.energy = energy;
		this.hunger = hunger;
		this.coldTolerance = coldTolerance;
		this.mateId = "";
		this.offspringCount = 0;
		this.territoryId = "";
		this.generation = generation;
		this.alive = true;
		this.lastDecision = "";
		this.lastEvent = "";
	}

	public String getAnimalId() {
		return this.animalId;
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public int getEnergy() {
		return this.energy;
	}

	public int getHunger() {
		return this.hunger;
	}

	public int getColdTolerance() {
		return this.coldTolerance;
	}

	public String getMateId() {
		return this.mateId;
	}

	public int getOffspringCount() {
		return this.offspringCount;
	}

	public String getTerritoryId() {
		return this.territoryId;
	}

	public int getGeneration() {
		return this.generation;
	}

	public boolean isAlive() {
		return this.alive;
	}

	public String getLastDecision() {
		return this.lastDecision;
	}

	public String getLastEvent() {
		return this.lastEvent;
	}

	public void setLastDecision(String decision) {
		this.lastDecision = decision;
	}

	public void setLastEvent(String eventType) {
		this.lastEvent = eventType;
	}

	public void addEnergy(int delta) {
		this.energy = this.energy + delta;
		if (this.energy < 0) {
			this.energy = 0;
		}
		if (this.energy > 100) {
			this.energy = 100;
		}
	}

	public void addHunger(int delta) {
		this.hunger = this.hunger + delta;
		if (this.hunger < 0) {
			this.hunger = 0;
		}
		if (this.hunger > 100) {
			this.hunger = 100;
		}
	}

	public void setMateId(String mateId) {
		this.mateId = mateId;
	}

	public void setTerritoryId(String territoryId) {
		this.territoryId = territoryId;
	}

	public void recordOffspring() {
		this.offspringCount = this.offspringCount + 1;
	}

	public void kill(String reason) {
		this.alive = false;
		this.lastEvent = reason;
	}
}
