package ancient.worlds.shared;

/**
 * Evolution / mutation chaos — Main-service only (Java → Luau).
 *
 * Dual placement (intentional):
 * - Lumina {@code ChaosTheory} (C++ celestial / fluids) stays for physics trajectory
 *   divergence + Lyapunov estimates. Do NOT call Lumina per animal day tick (RTT).
 * - This class owns life-history sensitive dependence: breeding mutation gain,
 *   cold-fur adaptation pressure, and apex metamorphosis gates.
 *
 * Model: logistic map x ← r·x·(1−x) with r in the chaotic window (~3.57..4).
 * Seeded from lineage identity so the same species/generation/breed path is
 * deterministic across clients while remaining highly sensitive to tiny input deltas
 * (the −60 C vs −56 C cascade story).
 */
public class EvolutionChaosTheory {
	/** Classic chaotic logistic parameter (dimensionless). */
	public static final double CHAOTIC_R = 3.9;
	/** Soft chaos flag when finite-time Lyapunov proxy exceeds this (1/iterate). */
	public static final double LYAPUNOV_SOFT_THRESHOLD = 0.2;
	private static final int WARMUP_ITERS = 8;
	private static final int UNIT_SCALE = 10000;

	private double stateX;
	private double r;
	private int iterateCount;
	private double lastLyapunovProxy;
	private boolean chaoticRegime;

	public EvolutionChaosTheory() {
		this.stateX = 0.5;
		this.r = CHAOTIC_R;
		this.iterateCount = 0;
		this.lastLyapunovProxy = 0.0;
		this.chaoticRegime = true;
	}

	public double getStateX() {
		return this.stateX;
	}

	public double getR() {
		return this.r;
	}

	public int getIterateCount() {
		return this.iterateCount;
	}

	public double getLastLyapunovProxy() {
		return this.lastLyapunovProxy;
	}

	public boolean isChaoticRegime() {
		return this.chaoticRegime;
	}

	/**
	 * Deterministic seed from lineage + environment. Tiny env deltas change the orbit.
	 */
	public void seedFromLineage(
		String speciesId,
		int generation,
		int breedCount,
		int biomePressure,
		int temperatureC
	) {
		int hash = hashString(speciesId);
		int mix = hash + (generation * 97) + (breedCount * 13) + biomePressure + temperatureC;
		if (mix < 0) {
			mix = 0 - mix;
		}
		// Keep x in (0,1); avoid 0/1 fixed points.
		double x0 = ((mix % (UNIT_SCALE - 2)) + 1) / (double) UNIT_SCALE;
		this.stateX = x0;
		this.r = clampR(CHAOTIC_R);
		this.iterateCount = 0;
		this.lastLyapunovProxy = 0.0;
		this.chaoticRegime = isChaoticR(this.r);
		warmup();
	}

	/** Advance one logistic step; returns unit value in [0,1]. */
	public double nextUnit() {
		double previous = this.stateX;
		this.stateX = logisticStep(this.r, this.stateX);
		this.iterateCount = this.iterateCount + 1;
		this.lastLyapunovProxy = estimateStepLyapunov(this.r, previous);
		this.chaoticRegime = this.lastLyapunovProxy > LYAPUNOV_SOFT_THRESHOLD;
		return this.stateX;
	}

	/** Integer 0..100 from chaos orbit (mutation / utility jitter). */
	public int nextPercent() {
		double u = this.nextUnit();
		int pct = (int) (u * 100.0);
		return clampInt(pct, 0, 100);
	}

	/**
	 * Extra mutation points from chaotic amplification of biome + gene overlap.
	 * Sensitive dependence: ±1 biomePressure can change gain by several points.
	 */
	public int mutationPressureBoost(int biomePressure, int sharedGenes) {
		int base = sharedGenes + (biomePressure / 10);
		int chaosPct = this.nextPercent();
		// Map chaos into −2..+8 so lineages can spike or stall.
		int delta = (chaosPct / 10) - 2;
		return clampInt(base + delta, 1, 40);
	}

	/**
	 * Whether cold-stress + mutation investment should tip into adapt_cold_fur_mutation.
	 */
	public boolean shouldForceColdFurMutation(int mutationPoints, int coldStress) {
		if (mutationPoints < 45 || coldStress < 20) {
			return false;
		}
		int roll = this.nextPercent();
		// Higher cold stress / mutation → lower threshold (more likely).
		int threshold = 70 - (coldStress / 5) - (mutationPoints / 10);
		return roll >= clampInt(threshold, 25, 85);
	}

	/**
	 * Apex metamorphosis gate jitter — ultimate lineages still need a chaotic latch.
	 */
	public boolean shouldLatchApexMetamorphosis(int generation, int mutationPoints) {
		if (generation < 6 || mutationPoints < 75) {
			return false;
		}
		int roll = this.nextPercent();
		return roll >= 40;
	}

	public static double logisticStep(double rParam, double x) {
		double rr = clampR(rParam);
		double xx = clampUnit(x);
		return rr * xx * (1.0 - xx);
	}

	public static boolean isChaoticR(double rParam) {
		return rParam > 3.57 && rParam <= 4.0;
	}

	/**
	 * Local expansion rate proxy: ln|r − 2·r·x| ≈ Lyapunov contribution per step.
	 */
	public static double estimateStepLyapunov(double rParam, double x) {
		double rr = clampR(rParam);
		double xx = clampUnit(x);
		double deriv = rr - (2.0 * rr * xx);
		if (deriv < 0.0) {
			deriv = 0.0 - deriv;
		}
		if (deriv < 0.000000001) {
			return 0.0;
		}
		return Math.log(deriv);
	}

	/**
	 * Luau-friendly string mix (no charAt — compiler emits colon calls).
	 * Length + generation/biome seeds in {@link #seedFromLineage} keep orbits distinct.
	 */
	public static int hashString(String value) {
		if (value == null || value.equals("")) {
			return 1;
		}
		int len = value.length();
		int h = (len * 7919) + (len * len * 17) + 1;
		if (h < 0) {
			return 0 - h;
		}
		return h;
	}

	private void warmup() {
		int i = 0;
		while (i < WARMUP_ITERS) {
			this.stateX = logisticStep(this.r, this.stateX);
			i = i + 1;
		}
	}

	private static double clampR(double rParam) {
		if (rParam < 3.5) {
			return 3.5;
		}
		if (rParam > 4.0) {
			return 4.0;
		}
		return rParam;
	}

	private static double clampUnit(double x) {
		if (x < 0.0001) {
			return 0.0001;
		}
		if (x > 0.9999) {
			return 0.9999;
		}
		return x;
	}

	private static int clampInt(int value, int min, int max) {
		if (value < min) {
			return min;
		}
		if (value > max) {
			return max;
		}
		return value;
	}
}
