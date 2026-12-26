package com.siper_studios.raise_your_pets.bridge.events;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.BiConsumer;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.scheduling.annotation.EnableScheduling;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.web.reactive.function.client.WebClient;

/**
 * Scheduled reader for Metadata decisions (schemas {@code siper.decision.v1} / {@code aw.decision.v1}).
 *
 * Two sources (property {@code aw.decisions.source}):
 * <ul>
 *   <li>{@code metadata} (default) - {@code GET {metadata.base-url}/events/decisions/{speciesOrClass}}.
 *       <b>This Metadata endpoint must exist</b> (returns the decision JSON for the subject, 404 when none;
 *       optional {@code ?topic=} query narrows by topic). If Metadata has not shipped it yet, use opencloud.</li>
 *   <li>{@code opencloud} - Roblox Open Cloud DataStore REST, primary store {@code SiperDecisions}
 *       with fallback to legacy {@code AWDecisions}, key {@code decision_{topic}_{speciesOrClass}}
 *       (same pattern as Python opencloud/client.py).
 *       Needs env {@code ROBLOX_API_KEY} and {@code ROBLOX_UNIVERSE_ID}.</li>
 * </ul>
 *
 * Watched pairs come from {@code aw.decisions.watch} as {@code topic:subject,topic:subject}.
 * Disabled unless {@code aw.decisions.enabled=true}. Poll failures are logged and never thrown.
 */
@Component
@EnableScheduling
public class DecisionOpenCloudReader {

	private static final Logger log = LoggerFactory.getLogger(DecisionOpenCloudReader.class);
	private static final String OPEN_CLOUD_BASE = "https://apis.roblox.com";
	public static final String STORE_NAME = "SiperDecisions";
	public static final String LEGACY_STORE_NAME = "AWDecisions";
	public static final String KEY_PREFIX = "decision_";
	private static final Set<String> VALID_SCHEMAS = Set.of("siper.decision.v1", "aw.decision.v1");

	private final boolean enabled;
	private final String source;
	private final String universeId;
	private final List<String[]> watched = new ArrayList<>();
	private final WebClient metadataClient;
	private final WebClient openCloudClient;
	private final Duration timeout;

	private final Map<String, Map<String, Object>> decisions = new ConcurrentHashMap<>();
	private final List<BiConsumer<String, Map<String, Object>>> listeners = new CopyOnWriteArrayList<>();

	public DecisionOpenCloudReader(
			WebClient.Builder builder,
			@Value("${aw.decisions.enabled:false}") boolean enabled,
			@Value("${aw.decisions.source:metadata}") String source,
			@Value("${aw.decisions.watch:}") String watch,
			@Value("${aw.decisions.timeout-ms:5000}") long timeoutMs,
			@Value("${metadata.base-url:https://metadata-engine-prod.siperstudios.com}") String metadataBaseUrl,
			@Value("${metadata.auth-token:}") String metadataToken,
			@Value("${roblox.universe-id:}") String universeId,
			@Value("${roblox.api-key:}") String apiKey) {
		this.enabled = enabled;
		this.source = source == null ? "metadata" : source.trim().toLowerCase();
		this.universeId = universeId;
		this.timeout = Duration.ofMillis(timeoutMs);

		WebClient.Builder mb = builder.clone()
				.baseUrl(metadataBaseUrl)
				.defaultHeader("X-Siper-EPI", "raise-your-pets");
		if (metadataToken != null && !metadataToken.isBlank()) {
			mb = mb.defaultHeader("Authorization", "Bearer " + metadataToken);
		}
		this.metadataClient = mb.build();

		WebClient.Builder ob = builder.clone().baseUrl(OPEN_CLOUD_BASE);
		if (apiKey != null && !apiKey.isBlank()) {
			ob = ob.defaultHeader("x-api-key", apiKey);
		}
		this.openCloudClient = ob.build();

		if (watch != null) {
			for (String pair : watch.split(",")) {
				String[] parts = pair.trim().split(":", 2);
				if (parts.length == 2 && !parts[0].isBlank() && !parts[1].isBlank()) {
					watched.add(new String[] { parts[0].trim(), parts[1].trim() });
				}
			}
		}
	}

	public static String keyFor(String topic, String speciesOrClass) {
		return KEY_PREFIX + sanitize(topic) + "_" + sanitize(speciesOrClass);
	}

	/** Mirrors DecisionReader.luau / Python helper key sanitising. */
	private static String sanitize(String part) {
		return part.toLowerCase().replaceAll("[^a-z0-9\\-_]", "_");
	}

	public Optional<Map<String, Object>> get(String topic, String speciesOrClass) {
		Map<String, Object> d = decisions.get(keyFor(topic, speciesOrClass));
		if (d == null || isExpired(d)) {
			return Optional.empty();
		}
		return Optional.of(d);
	}

	public void onDecision(BiConsumer<String, Map<String, Object>> listener) {
		listeners.add(listener);
	}

	private static boolean isExpired(Map<String, Object> d) {
		Object exp = d.get("expiresAt");
		return exp instanceof Number n && n.longValue() > 0 && System.currentTimeMillis() / 1000L >= n.longValue();
	}

	@Scheduled(fixedDelayString = "${aw.decisions.poll-ms:60000}", initialDelayString = "${aw.decisions.initial-delay-ms:10000}")
	public void poll() {
		if (!enabled) {
			return;
		}
		for (String[] pair : watched) {
			try {
				refresh(pair[0], pair[1]);
			} catch (Exception e) {
				log.warn("decision poll failed for {}:{} - {}", pair[0], pair[1], e.toString());
			}
		}
	}

	@SuppressWarnings("unchecked")
	private Map<String, Object> fetchOpenCloudEntry(String storeName, String key) {
		return openCloudClient.get()
				.uri("/datastores/v1/universes/{u}/standard-datastores/datastore/entries/entry?datastoreName={s}&entryKey={k}",
						universeId, storeName, key)
				.accept(MediaType.APPLICATION_JSON)
				.retrieve()
				.bodyToMono(Map.class)
				.timeout(timeout)
				.onErrorResume(e -> reactor.core.publisher.Mono.empty())
				.map(m -> (Map<String, Object>) m)
				.block(timeout.plusSeconds(1));
	}

	@SuppressWarnings("unchecked")
	private void refresh(String topic, String subject) {
		String key = keyFor(topic, subject);
		Map<String, Object> value;
		if ("opencloud".equals(source)) {
			if (universeId == null || universeId.isBlank()) {
				log.warn("aw.decisions.source=opencloud requires roblox.universe-id / ROBLOX_UNIVERSE_ID");
				return;
			}
			value = fetchOpenCloudEntry(STORE_NAME, key);
			if (value == null || value.isEmpty()) {
				value = fetchOpenCloudEntry(LEGACY_STORE_NAME, key);
			}
		} else {
			// Requires Metadata: GET /events/decisions/{speciesOrClass}?topic={topic}
			value = metadataClient.get()
					.uri("/events/decisions/{subject}?topic={topic}", subject, topic)
					.accept(MediaType.APPLICATION_JSON)
					.retrieve()
					.bodyToMono(Map.class)
					.timeout(timeout)
					.onErrorResume(e -> reactor.core.publisher.Mono.empty())
					.map(m -> (Map<String, Object>) m)
					.block(timeout.plusSeconds(1));
		}
		if (value == null) {
			return;
		}
		Object schema = value.get("schema");
		if (schema != null && !VALID_SCHEMAS.contains(schema)) {
			return;
		}
		Map<String, Object> previous = decisions.get(key);
		if (previous != null && previous.get("issuedAt") instanceof Number p && value.get("issuedAt") instanceof Number n
				&& n.longValue() <= p.longValue()) {
			return; // stale / unchanged
		}
		decisions.put(key, value);
		for (BiConsumer<String, Map<String, Object>> l : listeners) {
			try {
				l.accept(key, value);
			} catch (Exception e) {
				log.warn("decision listener failed for {}: {}", key, e.toString());
			}
		}
	}
}
