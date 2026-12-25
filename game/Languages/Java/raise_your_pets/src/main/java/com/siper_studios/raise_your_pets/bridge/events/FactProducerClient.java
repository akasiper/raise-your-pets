package com.siper_studios.raise_your_pets.bridge.events;

import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.WebClient;

import reactor.core.publisher.Mono;

/**
 * Thin fact producer: Main (Spring) -> Metadata {@code POST /events/ingest}.
 *
 * Main never talks to Kafka; Metadata owns Kafka fan-out. Envelope matches schema
 * {@code aw.fact.v1} used by MetadataFactEmitter.ts / FactEmitter.java:
 * schema, topicHint, type, eventId, at (unix seconds), source, payload.
 *
 * Failures are logged and swallowed (returned as {@code false}); emitting facts must never
 * break the caller.
 */
@Component
public class FactProducerClient {

	public static final String SCHEMA = "aw.fact.v1";
	public static final String INGEST_PATH = "/events/ingest";
	public static final String EPI_SIPER_STUDIOS_RYP_1 = "raise-your-pets";
	public static final String EPI_HEADER = "X-Siper-EPI";

	private static final Logger log = LoggerFactory.getLogger(FactProducerClient.class);

	private final WebClient client;
	private final boolean enabled;
	private final Duration timeout;

	public FactProducerClient(
			WebClient.Builder builder,
			@Value("${metadata.base-url:https://metadata-engine.experiences.siperstudios.com}") String baseUrl,
			@Value("${metadata.auth-token:}") String authToken,
			@Value("${metadata.facts.enabled:false}") boolean enabled,
			@Value("${metadata.facts.timeout-ms:3000}") long timeoutMs) {
		WebClient.Builder b = builder.clone()
				.baseUrl(baseUrl)
				.defaultHeader("Accept", MediaType.APPLICATION_JSON_VALUE)
				.defaultHeader(EPI_HEADER, EPI_SIPER_STUDIOS_RYP_1);
		if (authToken != null && !authToken.isBlank()) {
			b = b.defaultHeader("Authorization", "Bearer " + authToken);
		}
		this.client = b.build();
		this.enabled = enabled;
		this.timeout = Duration.ofMillis(timeoutMs);
	}

	/** Build an aw.fact.v1 envelope. eventId is generated when null. */
	public static Map<String, Object> envelope(String topicHint, String type, String eventId, Long atSeconds,
			String source, Map<String, Object> payload) {
		Map<String, Object> body = new LinkedHashMap<>();
		body.put("schema", SCHEMA);
		body.put("topicHint", topicHint);
		body.put("type", type);
		body.put("eventId", eventId != null ? eventId : UUID.randomUUID().toString());
		body.put("at", atSeconds != null ? atSeconds : System.currentTimeMillis() / 1000L);
		body.put("source", source);
		body.put("payload", payload != null ? payload : Map.of());
		body.put("epi", EPI_SIPER_STUDIOS_RYP_1);
		return body;
	}

	/** Reactive emit; completes with true on 2xx, false otherwise (never errors). */
	public Mono<Boolean> emit(Map<String, Object> envelope) {
		if (!enabled) {
			return Mono.just(false);
		}
		return client.post()
				.uri(INGEST_PATH)
				.contentType(MediaType.APPLICATION_JSON)
				.bodyValue(envelope)
				.retrieve()
				.toBodilessEntity()
				.map(r -> r.getStatusCode().is2xxSuccessful())
				.timeout(timeout)
				.onErrorResume(e -> {
					log.warn("fact emit failed (type={}): {}", envelope.get("type"), e.toString());
					return Mono.just(false);
				});
	}

	/** Fire-and-forget convenience for non-reactive callers. */
	public void emitAsync(Map<String, Object> envelope) {
		emit(envelope).subscribe();
	}

	public void emitAsync(String topicHint, String type, String source, Map<String, Object> payload) {
		emitAsync(envelope(topicHint, type, null, null, source, payload));
	}

	/**
	 * Async Behavior-Tree fact emission (ward-cascade / species-pulse) for Kafka processing.
	 * Animal & CPU state calculations are intentionally deferred onto Kafka so real-time
	 * priority traffic keeps dedicated network buffer pipelines.
	 */
	public void emitBehaviorFact(
			String topicHint,
			String eventType,
			String speciesId,
			String scenarioId,
			String signal,
			int populationCount,
			Boolean atePrey) {
		Map<String, Object> payload = new LinkedHashMap<>();
		payload.put("speciesId", speciesId);
		payload.put("scenario", scenarioId);
		payload.put("signal", signal);
		payload.put("populationCount", populationCount);
		payload.put("delta", 1);
		if (atePrey != null) {
			payload.put("atePrey", atePrey);
		}
		emitAsync(topicHint, eventType, "main.spring.behavior-tree", payload);
	}

	/** Async EvolutionTriggered fact emitted onto species-pulse -> Kafka -> Dual-Axis PSA. */
	public void emitEvolutionFact(
			String previousSpecies,
			String evolvedSpecies,
			String mutationName,
			String scenarioId,
			int populationCount) {
		Map<String, Object> payload = new LinkedHashMap<>();
		payload.put("speciesId", evolvedSpecies);
		payload.put("previousSpecies", previousSpecies);
		payload.put("mutation", mutationName);
		payload.put("scenario", scenarioId);
		payload.put("signal", "evolution");
		payload.put("populationCount", populationCount);
		payload.put("delta", 1);
		emitAsync("species-pulse", "EvolutionTriggered", "main.spring.evolution", payload);
	}
}
