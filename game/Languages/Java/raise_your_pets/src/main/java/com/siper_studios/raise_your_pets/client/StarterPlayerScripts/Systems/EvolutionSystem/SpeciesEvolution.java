package com.siper_studios.raise_your_pets.client.StarterPlayerScripts.Systems.EvolutionSystem;

import java.util.EnumMap;
import java.util.Map;

import com.siper_studios.raise_your_pets.bridge.events.FactProducerClient;
import com.siper_studios.raise_your_pets.client.StarterPlayerScripts.Systems.MutationSystem.CreatureMutation;
import com.siper_studios.raise_your_pets.shared.Utils.Enums.MutationsEnum;

/**
 * Species Evolution driven by accumulated mutations and Behavior-Tree domain pressure.
 *
 * Evolution decisions are persisted asynchronously via FactProducerClient -> Metadata
 * POST /events/ingest -> Kafka so non-live evolutionary calculations never contend with
 * real-time network buffer pipelines.
 */
public class SpeciesEvolution {

    private String currentEvolution;
    private String currentSpecies;
    private final Map<MutationsEnum, Integer> mutationCounts = new EnumMap<>(MutationsEnum.class);
    private MutationsEnum lastDominantMutation = MutationsEnum.CHITIN_EXOSKELETON;

    public SpeciesEvolution(String evolution, String species) {
        this.currentEvolution = evolution;
        this.currentSpecies = species;
        System.out.println("Creating SpeciesEvolution for: " + species);
    }

    public void setEvolution(String evolution) {
        this.currentEvolution = evolution;
    }

    public String getEvolution() {
        return currentEvolution;
    }

    public String getCurrentSpecies() {
        return currentSpecies;
    }

    public MutationsEnum getLastDominantMutation() {
        return lastDominantMutation;
    }

    /** Record a mutation observed on an individual of this species. */
    public void recordMutation(MutationsEnum mutation) {
        if (mutation == null) {
            return;
        }
        mutationCounts.merge(mutation, 1, Integer::sum);
    }

    /**
     * Checks if the species can evolve and applies the evolution if requirements are met.
     *
     * @param metConditions  Whether the main evolution conditions are satisfied
     * @param totalMutations Total mutation points accumulated by creatures of this species
     * @return The new species name if evolution occurred, otherwise null
     */
    public String attemptEvolution(boolean metConditions, float totalMutations) {
        if (metConditions) {
            final float CONDITION_THRESHOLD = 75.0f;
            if (totalMutations >= CONDITION_THRESHOLD) {
                return applyEvolution(null, null, 1, null);
            } else {
                System.out.println(currentSpecies + " has insufficient mutations ("
                    + totalMutations + "/" + CONDITION_THRESHOLD + ")");
                return null;
            }
        } else {
            System.out.println("Evolution conditions not met for " + currentSpecies);
            return null;
        }
    }

    /**
     * Behavior-Tree-driven evolution: uses dominant behavioral domain & scenario
     * (plus colony population for power-in-numbers swarm lines) to pick the mutation
     * and optionally emit an async Kafka fact via FactProducerClient.
     */
    public String attemptBehavioralEvolution(
        boolean metConditions,
        float totalMutations,
        String behaviorDomain,
        String scenarioId,
        int populationCount,
        FactProducerClient factProducer
    ) {
        if (!metConditions || totalMutations < 75.0f) {
            return null;
        }
        MutationsEnum behavioralChoice = CreatureMutation.selectBehavioralMutation(
            behaviorDomain,
            scenarioId,
            populationCount
        );
        recordMutation(behavioralChoice);
        return applyEvolution(behavioralChoice, scenarioId, populationCount, factProducer);
    }

    private String applyEvolution(
        MutationsEnum preferredMutation,
        String scenarioId,
        int populationCount,
        FactProducerClient factProducer
    ) {
        MutationsEnum dominantMutation = preferredMutation != null
            ? preferredMutation
            : determineDominantMutation();
        this.lastDominantMutation = dominantMutation;

        String previousSpecies = this.currentSpecies;
        String newSpeciesName = generateNewSpeciesName(dominantMutation);

        System.out.println("=== EVOLUTION OCCURRED ===");
        System.out.println(previousSpecies + " evolved into " + newSpeciesName
            + " via " + dominantMutation);

        this.currentSpecies = newSpeciesName;
        this.currentEvolution = "Evolved";
        applyMutationEffects(dominantMutation);

        if (factProducer != null) {
            String resolvedScenario = (scenarioId != null && !scenarioId.isBlank())
                ? scenarioId
                : "undergo_apex_metamorphosis";
            factProducer.emitEvolutionFact(
                previousSpecies,
                newSpeciesName,
                dominantMutation.name(),
                resolvedScenario,
                populationCount
            );
        }

        return newSpeciesName;
    }

    /**
     * Determines the most frequently accumulated mutation for this species,
     * falling back to rarity-weighted default rather than returning null.
     */
    private MutationsEnum determineDominantMutation() {
        MutationsEnum winner = null;
        int bestCount = -1;
        for (Map.Entry<MutationsEnum, Integer> entry : mutationCounts.entrySet()) {
            if (entry.getValue() > bestCount) {
                bestCount = entry.getValue();
                winner = entry.getKey();
            }
        }
        return winner != null ? winner : MutationsEnum.CHITIN_EXOSKELETON;
    }

    private String generateNewSpeciesName(MutationsEnum mutation) {
        if (mutation == null) {
            return currentSpecies + " Evolus";
        }
        return switch (mutation) {
            case WINGS_FEATHERED -> currentSpecies + " Swiftclaw";
            case ARMORED_PLATES -> currentSpecies + " Ironhide";
            case THIRD_EYE -> currentSpecies + " Mindweaver";
            case CHITIN_EXOSKELETON -> currentSpecies + " Shellguard";
            case VENOM_GLANDS -> currentSpecies + " Venomfang";
            case ACID_SPIT -> currentSpecies + " Corrosor";
            case BIOLUMINESCENCE -> currentSpecies + " Lumina";
            case GIANT_GROWTH -> currentSpecies + " Titanus";
            default -> currentSpecies + " Evolus";
        };
    }

    private void applyMutationEffects(MutationsEnum mutation) {
        System.out.println("Applied " + mutation + " effects to new species.");
    }
}
