package com.siper_studios.raise_your_pets.shared;

/**
 * Internal Lite crystal — primary usability item (Fortnite pickaxe equivalent).
 *
 * Distinct from external Lite Artifacts (refined from deceased-life residue).
 * Every life form carries one. Used for:
 * - universal greeting (mutual glow emission)
 * - warm wave / signal bonding (Avatar-style neural bond analogue)
 * - channeling power into skills / artifacts / VR / alchemy
 *
 * Canon: Lite (life source), not generic "lights".
 */
public class LiteCrystalBonding {
	private String ownerId;
	private String ownerKind;
	private String partnerId;
	private String partnerKind;
	private int resonance;
	private int emitStrength;
	private int warmth;
	private boolean glowing;
	private boolean bonded;
	private int bondTier;
	private int greetStreak;

	public LiteCrystalBonding(String ownerId, String ownerKind) {
		this.ownerId = ownerId;
		this.ownerKind = ownerKind;
		this.partnerId = "";
		this.partnerKind = "";
		this.resonance = 0;
		this.emitStrength = 25;
		this.warmth = 0;
		this.glowing = false;
		this.bonded = false;
		this.bondTier = 0;
		this.greetStreak = 0;
	}

	public String getOwnerId() {
		return this.ownerId;
	}

	public String getOwnerKind() {
		return this.ownerKind;
	}

	public String getPartnerId() {
		return this.partnerId;
	}

	public String getPartnerKind() {
		return this.partnerKind;
	}

	public int getResonance() {
		return this.resonance;
	}

	public int getEmitStrength() {
		return this.emitStrength;
	}

	public int getWarmth() {
		return this.warmth;
	}

	public boolean isGlowing() {
		return this.glowing;
	}

	public boolean isBonded() {
		return this.bonded;
	}

	public int getBondTier() {
		return this.bondTier;
	}

	public int getGreetStreak() {
		return this.greetStreak;
	}

	/**
	 * Begin emission: body glow + warm wave signal outward.
	 * Universal greeting gesture (replaces handshake / verbal hi).
	 */
	public int emitWarmWave() {
		this.glowing = true;
		this.warmth = clamp(this.warmth + this.emitStrength, 0, 100);
		return this.warmth;
	}

	/**
	 * End emission glow without bonding.
	 */
	public void endEmission() {
		this.glowing = false;
		this.warmth = clamp(this.warmth - 10, 0, 100);
	}

	/**
	 * Mutual greeting: both crystals glow. Target must mirror emission.
	 * Applies to smart civilizations AND animals / lesser creatures.
	 */
	public boolean greet(boolean targetGlowedBack, int targetWarmth) {
		this.emitWarmWave();
		if (!targetGlowedBack) {
			this.greetStreak = 0;
			this.endEmission();
			return false;
		}
		int shared = (this.warmth + targetWarmth) / 2;
		this.resonance = clamp(this.resonance + 5 + (shared / 20), 0, 100);
		this.greetStreak = this.greetStreak + 1;
		this.endEmission();
		return true;
	}

	/**
	 * Sustained bond attempt after mutual emission / greet streak.
	 * partnerKind: "animal" | "lesser" | "smart" | "terraformer"
	 * Smart species use conflict resolution storyline; animals use free-play bonding.
	 */
	public boolean attemptBond(String targetId, String partnerKind, int targetCrystalStrength) {
		if (targetId.equals("")) {
			return false;
		}
		int combined = this.resonance + targetCrystalStrength + (this.greetStreak * 3);
		int need = 40;
		if (partnerKind.equals("smart")) {
			need = 55;
		}
		if (combined < need) {
			return false;
		}
		this.partnerId = targetId;
		this.partnerKind = partnerKind;
		this.bonded = true;
		this.bondTier = 1;
		if (combined >= 70) {
			this.bondTier = 2;
		}
		if (combined >= 90) {
			this.bondTier = 3;
		}
		this.resonance = clamp(this.resonance + 20, 0, 100);
		return true;
	}

	/**
	 * Free-play bonds are for animals / lesser life forms (skill transfer path).
	 * Smart civilizations belong on the storyline conflict face.
	 */
	public boolean isFreePlayBond() {
		if (!this.bonded) {
			return false;
		}
		if (this.partnerKind.equals("animal") || this.partnerKind.equals("lesser")) {
			return true;
		}
		return false;
	}

	/**
	 * Channel internal crystal into an ability (primary item usage).
	 * Returns power delivered; drains warmth / resonance slightly.
	 */
	public int channelPower(int requested) {
		int available = this.emitStrength + (this.resonance / 4) + (this.bondTier * 5);
		int delivered = requested;
		if (delivered > available) {
			delivered = available;
		}
		this.resonance = clamp(this.resonance - 2, 0, 100);
		this.warmth = clamp(this.warmth - 5, 0, 100);
		return delivered;
	}

	public void deepenBond(int sharedMoments) {
		if (!this.bonded) {
			return;
		}
		this.resonance = clamp(this.resonance + sharedMoments, 0, 100);
		if (this.resonance >= 90 && this.bondTier < 3) {
			this.bondTier = 3;
		} else {
			if (this.resonance >= 70 && this.bondTier < 2) {
				this.bondTier = 2;
			}
		}
	}

	public void breakBond() {
		this.partnerId = "";
		this.partnerKind = "";
		this.bonded = false;
		this.bondTier = 0;
		this.greetStreak = 0;
		this.resonance = clamp(this.resonance - 15, 0, 100);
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
