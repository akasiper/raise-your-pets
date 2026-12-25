package ancient.worlds.shared;

/**
 * Persistent cascade ancestry for encyclopedia inspect.
 * Walk parentEventId links to reconstruct path-dependent history
 * (mild winter → hunt → mate → migrate → new species pressure).
 *
 * Storage target: Roblox DataStore (not Postgres). Entries are JSON-friendly
 * strings so Open Cloud / Luau can round-trip them.
 */
public class SpeciesAncestryLedger {
	private String speciesId;
	private String rootEventId;
	private String latestEventId;
	private int eventCount;
	private String chainSummary;
	private String originPlanetId;
	private String originTemperatureNote;
	private int generationsTracked;

	public SpeciesAncestryLedger(String speciesId, String originPlanetId) {
		this.speciesId = speciesId;
		this.originPlanetId = originPlanetId;
		this.rootEventId = "";
		this.latestEventId = "";
		this.eventCount = 0;
		this.chainSummary = "";
		this.originTemperatureNote = "";
		this.generationsTracked = 0;
	}

	public String getSpeciesId() {
		return this.speciesId;
	}

	public String getRootEventId() {
		return this.rootEventId;
	}

	public String getLatestEventId() {
		return this.latestEventId;
	}

	public int getEventCount() {
		return this.eventCount;
	}

	public String getChainSummary() {
		return this.chainSummary;
	}

	public String getOriginPlanetId() {
		return this.originPlanetId;
	}

	public String getOriginTemperatureNote() {
		return this.originTemperatureNote;
	}

	public int getGenerationsTracked() {
		return this.generationsTracked;
	}

	public void setOriginTemperatureNote(String note) {
		this.originTemperatureNote = note;
	}

	/**
	 * Append a CascadingWorldEvent into the ledger (path dependence).
	 */
	public void recordEvent(CascadingWorldEvent event) {
		if (event == null) {
			return;
		}
		this.eventCount = this.eventCount + 1;
		this.latestEventId = event.getEventId();
		if (this.rootEventId.equals("")) {
			this.rootEventId = event.getEventId();
		}
		if (event.getGeneration() > this.generationsTracked) {
			this.generationsTracked = event.getGeneration();
		}
		String piece = event.getEventType();
		if (this.chainSummary.equals("")) {
			this.chainSummary = piece;
		} else {
			this.chainSummary = this.chainSummary + " -> " + piece;
		}
	}

	/**
	 * Player-facing ancestry blurb for encyclopedia UI.
	 */
	public String encyclopediaBlurb() {
		String gen = "" + this.generationsTracked;
		String count = "" + this.eventCount;
		String planet = this.originPlanetId;
		String temp = this.originTemperatureNote;
		if (temp.equals("")) {
			temp = "unknown climate seed";
		}
		return "Origin " + planet + " (" + temp + "); " + count + " cascade events; gen " + gen + "; path: " + this.chainSummary;
	}
}
