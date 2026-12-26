package com.siper_studios.raise_your_pets.shared;

/**
 * Living encyclopedia card for a discovered life form.
 * Core fantasy: explore worlds → catalog species → bond or resolve.
 */
public class SpeciesEncyclopediaEntry {
	private String speciesId;
	private String displayName;
	private String lifeFormKind;
	private String homePlanetId;
	private boolean discovered;
	private boolean bonded;
	private int timesBred;
	private int skillsImprinted;
	private String firstSkillId;
	private String notes;
	private String ancestryRootEventId;
	private String ancestryLatestEventId;
	private String ancestryChainSummary;
	private int ancestryGenerations;

	public SpeciesEncyclopediaEntry(String speciesId, String displayName, String lifeFormKind, String homePlanetId) {
		this.speciesId = speciesId;
		this.displayName = displayName;
		this.lifeFormKind = lifeFormKind;
		this.homePlanetId = homePlanetId;
		this.discovered = false;
		this.bonded = false;
		this.timesBred = 0;
		this.skillsImprinted = 0;
		this.firstSkillId = "";
		this.notes = "";
		this.ancestryRootEventId = "";
		this.ancestryLatestEventId = "";
		this.ancestryChainSummary = "";
		this.ancestryGenerations = 0;
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public String getDisplayName() {
		return this.displayName;
	}

	public String getLifeFormKind() {
		return this.lifeFormKind;
	}

	public String getHomePlanetId() {
		return this.homePlanetId;
	}

	public boolean isDiscovered() {
		return this.discovered;
	}

	public boolean isBonded() {
		return this.bonded;
	}

	public int getTimesBred() {
		return this.timesBred;
	}

	public int getSkillsImprinted() {
		return this.skillsImprinted;
	}

	public String getFirstSkillId() {
		return this.firstSkillId;
	}

	public String getNotes() {
		return this.notes;
	}

	public void markDiscovered() {
		this.discovered = true;
	}

	public void markBonded() {
		this.discovered = true;
		this.bonded = true;
	}

	public void addBreed() {
		this.timesBred = this.timesBred + 1;
		this.discovered = true;
	}

	public void addSkillImprint(String skillId) {
		this.skillsImprinted = this.skillsImprinted + 1;
		if (this.firstSkillId.equals("")) {
			this.firstSkillId = skillId;
		}
	}

	public void setNotes(String text) {
		this.notes = text;
	}

	public String getAncestryRootEventId() {
		return this.ancestryRootEventId;
	}

	public String getAncestryLatestEventId() {
		return this.ancestryLatestEventId;
	}

	public String getAncestryChainSummary() {
		return this.ancestryChainSummary;
	}

	public int getAncestryGenerations() {
		return this.ancestryGenerations;
	}

	/** Attach cascade ancestry from SpeciesAncestryLedger (path dependence). */
	public void applyAncestry(SpeciesAncestryLedger ledger) {
		if (ledger == null) {
			return;
		}
		this.ancestryRootEventId = ledger.getRootEventId();
		this.ancestryLatestEventId = ledger.getLatestEventId();
		this.ancestryChainSummary = ledger.getChainSummary();
		this.ancestryGenerations = ledger.getGenerationsTracked();
		this.discovered = true;
		this.notes = ledger.encyclopediaBlurb();
	}

	/**
	 * Completion weight for encyclopedia % (discovery + bond + breed + skill).
	 */
	public int completionScore() {
		int score = 0;
		if (this.discovered) {
			score = score + 25;
		}
		if (this.bonded) {
			score = score + 35;
		}
		if (this.timesBred > 0) {
			score = score + 20;
		}
		if (this.skillsImprinted > 0) {
			score = score + 20;
		}
		return score;
	}

	/**
	 * Smart civilizations → storyline conflict face; animals → free-play bond face.
	 */
	public boolean isStorylineSpecies() {
		if (this.lifeFormKind.equals("smart")) {
			return true;
		}
		return false;
	}
}
