package com.siper_studios.raise_your_pets.shared;

/**
 * Snapshot of local environment pressures for Cascading World Dynamics.
 *
 * Lives entirely in raise-your-pets (Java → Luau).
 * No Open Cloud / Metadata / Lumina engine RPC for this path — RTT would
 * break per-animal day ticks.
 *
 * Chaos dual placement: evolution/mutation uses {@link EvolutionChaosTheory} here;
 * Lumina {@code ChaosTheory} (C++) stays for fluids / celestial physics only.
 *
 * temperatureC: Celsius (e.g. -60 vs -56). food/storm: 0-100 scales.
 */
public class CascadingEnvironment {
	private int temperatureC;
	private int foodAvailability;
	private int stormIntensity;
	private String biomeId;

	public CascadingEnvironment(int temperatureC, int foodAvailability, int stormIntensity, String biomeId) {
		this.temperatureC = temperatureC;
		this.foodAvailability = foodAvailability;
		this.stormIntensity = stormIntensity;
		this.biomeId = biomeId;
	}

	public int getTemperatureC() {
		return this.temperatureC;
	}

	public int getFoodAvailability() {
		return this.foodAvailability;
	}

	public int getStormIntensity() {
		return this.stormIntensity;
	}

	public String getBiomeId() {
		return this.biomeId;
	}

	public void setTemperatureC(int value) {
		this.temperatureC = value;
	}

	public void setFoodAvailability(int value) {
		this.foodAvailability = value;
	}

	public void setStormIntensity(int value) {
		this.stormIntensity = value;
	}
}
