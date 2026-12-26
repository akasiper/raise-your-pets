package com.siper_studios.raise_your_pets.shared;

/**
 * Persistent history node for Cascading World Dynamics.
 * Parent links encode path dependence (butterfly / cascade chains).
 */
public class CascadingWorldEvent {
	private String eventId;
	private String animalId;
	private String eventType;
	private int generation;
	private String parentEventId;
	private String detail;

	public CascadingWorldEvent(String eventId, String animalId, String eventType, int generation, String parentEventId, String detail) {
		this.eventId = eventId;
		this.animalId = animalId;
		this.eventType = eventType;
		this.generation = generation;
		this.parentEventId = parentEventId;
		this.detail = detail;
	}

	public String getEventId() {
		return this.eventId;
	}

	public String getAnimalId() {
		return this.animalId;
	}

	public String getEventType() {
		return this.eventType;
	}

	public int getGeneration() {
		return this.generation;
	}

	public String getParentEventId() {
		return this.parentEventId;
	}

	public String getDetail() {
		return this.detail;
	}
}
