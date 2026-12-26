package com.siper_studios.raise_your_pets.shared;

/**
 * After a Lite-crystal bond, imprint a species innate skill onto a progression layer:
 * Lite Artifact, VR headset Experience cartridge, or rune alchemy.
 *
 * Weak skills (e.g. taunt) are not inherently bad — combo synergy decides value.
 * Ultimate lineages (long breed/mutate free-play) can imprint ultimate skills.
 */
public class BondSkillTransfer {
	private String speciesId;
	private String skillId;
	private String skillName;
	private String skillKind;
	private int power;
	private int rarityWeight;
	private String targetLayer;
	private boolean imprinted;
	private boolean ultimate;
	private int comboTags;

	public BondSkillTransfer(String speciesId, String skillId, String skillName, String skillKind, int power) {
		this.speciesId = speciesId;
		this.skillId = skillId;
		this.skillName = skillName;
		this.skillKind = skillKind;
		this.power = power;
		this.rarityWeight = 1;
		this.targetLayer = "";
		this.imprinted = false;
		this.ultimate = false;
		this.comboTags = 0;
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public String getSkillId() {
		return this.skillId;
	}

	public String getSkillName() {
		return this.skillName;
	}

	public String getSkillKind() {
		return this.skillKind;
	}

	public int getPower() {
		return this.power;
	}

	public int getRarityWeight() {
		return this.rarityWeight;
	}

	public String getTargetLayer() {
		return this.targetLayer;
	}

	public boolean isImprinted() {
		return this.imprinted;
	}

	public boolean isUltimate() {
		return this.ultimate;
	}

	public int getComboTags() {
		return this.comboTags;
	}

	public void markUltimate(boolean value) {
		this.ultimate = value;
		if (value) {
			this.rarityWeight = this.rarityWeight + 5;
			this.power = clamp(this.power + 15, 1, 100);
		}
	}

	/**
	 * Bitmask-style combo tags for synergy scoring (taunt, buff, mobility, etc.).
	 */
	public void setComboTags(int tags) {
		this.comboTags = tags;
	}

	/**
	 * Imprint onto progression layer after successful free-play bond.
	 * layer: "artifact" | "vr" | "alchemy"
	 * bondTier from LiteCrystalBonding deepens imprint power.
	 */
	public boolean imprint(boolean bonded, boolean freePlayBond, String layer, int bondTier) {
		if (!bonded) {
			return false;
		}
		if (!freePlayBond) {
			return false;
		}
		if (!(layer.equals("artifact") || layer.equals("vr") || layer.equals("alchemy"))) {
			return false;
		}
		this.targetLayer = layer;
		this.imprinted = true;
		this.power = clamp(this.power + (bondTier * 3), 1, 100);
		return true;
	}

	/**
	 * Combo score: low raw power skills can still score high with synergy.
	 * Example: taunt (low power) + high synergyBonus → strong team utility.
	 */
	public int comboScore(int synergyBonus, int otherSkillCount) {
		int base = this.power;
		if (base < 25) {
			base = base + synergyBonus + (otherSkillCount * 2);
		} else {
			base = base + (synergyBonus / 2) + otherSkillCount;
		}
		if (this.ultimate) {
			base = base + 10;
		}
		if (this.skillKind.equals("taunt")) {
			base = base + (synergyBonus / 3);
		}
		return clamp(base, 1, 100);
	}

	/**
	 * Chance (0-100) that bonding this species yields a skill imprint this attempt.
	 * Stronger / ultimate lineages are more reliable.
	 */
	public int imprintChance(int bondTier, boolean ultimateLineage) {
		int chance = 35 + (bondTier * 15);
		if (ultimateLineage) {
			chance = chance + 25;
		}
		if (this.skillKind.equals("taunt")) {
			chance = chance + 10;
		}
		return clamp(chance, 5, 95);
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
