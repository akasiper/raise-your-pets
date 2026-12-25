package com.siper_studios.raise_your_pets.client.StarterPlayerScripts.Systems.MutationSystem;

import java.util.ArrayList;
import java.util.List;
import java.util.logging.Logger;
import java.util.stream.Collectors;

import com.siper_studios.raise_your_pets.server.ServerScriptService.Services.TimeService;
import com.siper_studios.raise_your_pets.shared.Utils.Enums.BiomeEnums;
import com.siper_studios.raise_your_pets.shared.Utils.Enums.MutationsEnum;


public class CreatureMutation {
  private String mutation;
  private Integer creatureId;
  private static final Logger log = Logger.getLogger(CreatureMutation.class.getName());

  public CreatureMutation(String mutation, Integer creatureId) {
    this.mutation = mutation;
    this.creatureId = creatureId;
    System.out.println("Creating CreatureMutation...");
  }

  public void Set_MutationString(String mutation) {
    this.mutation = mutation;
  }

  public String Get_MutationString() {
    return this.mutation;
  }

  // Also Add and reference the BIOME Enum here also because we need to make sure 

  /*
   *
   * @return
  */
  public List<String> getBiomeDeterministicMutation(
    String Creature,
    BiomeEnums currentBiome
  ) {
    log.info("make this output a stream/list of mutations based on which biome the creature is in");
    
    // Mutations
    MutationsEnum boneSpikesMutation = MutationsEnum.BONE_SPIKES;
    MutationsEnum camouflageSkinMutation = MutationsEnum.CAMOUFLAGE_SKIN;
    MutationsEnum acidSpitMutation = MutationsEnum.ACID_SPIT;
    MutationsEnum hornsMutation = MutationsEnum.HORNS;
    MutationsEnum bioluminescenceMutation = MutationsEnum.BIOLUMINESCENCE;
    // Biomes
    BiomeEnums desertBiome = BiomeEnums.DESERT;
    BiomeEnums forestBiome = BiomeEnums.FOREST;

    List<String> biomeMutations = new ArrayList<>();

    if (currentBiome == desertBiome) {
      biomeMutations.add(boneSpikesMutation.toString());
      biomeMutations.add(acidSpitMutation.toString());
      biomeMutations.add(hornsMutation.toString());

      biomeMutations.stream().collect(Collectors.toList()); 
    }
    // continue with all the other biomes
    else if (currentBiome == forestBiome) {
      biomeMutations.add(camouflageSkinMutation.toString());
      biomeMutations.add(bioluminescenceMutation.toString());
    }

    return biomeMutations;
  }

  public List<String> getTimeDeterministicMutation(
    String Creature,
    List<String> mutationTypeSpecifierA
  ) {
    log.info("make this output a stream/list of mutations based on how much time the creature has spent in the game");
    TimeService tS = new TimeService();
    List<String> timeMutations = new ArrayList<>();

    // This takes a string variable called Creature and splits it into an array of strings using comma as the delimiter to be able to be used in a for loop.
    for (int i = 0; i < Creature.split(",").length; i++) {
      // will execute a time based mutation every two weeks in game time
      boolean timeExpression = tS.getElapsedMillis() >= 1209600;

      if (timeExpression) {
        // here you are providing a list of different mutations that are implemented over time
        List<MutationsEnum> allMutations = MutationsEnum.getAllMutations();
        if (i < allMutations.size()) {
          timeMutations.add(allMutations.get(i).toString());
        } else {
          timeMutations.add(allMutations.get(Math.floorMod(i, allMutations.size())).toString());
        }

        timeMutations.add(mutationTypeSpecifierA.get(Math.floorMod(i, mutationTypeSpecifierA.size())));
        timeMutations = timeMutations.stream().distinct().collect(Collectors.toList());

        // Reset or track last execution time to avoid infinite loop
        tS.reset();
      }
    }
    return timeMutations;
  }

  public static List<String> computeMutations(
    String creatureID,
    String currentBiome
  ) {
    
    CreatureMutation cMut = new CreatureMutation("", 0);
    
    List<String> bMut = cMut.getBiomeDeterministicMutation(
      creatureID,
      BiomeEnums.valueOf(currentBiome)
    );

    List<String> tMut = cMut.getTimeDeterministicMutation(
      creatureID,
      bMut
    );
    
    // Combine both mutation lists
    List<String> allMutations = new ArrayList<>();
    allMutations.addAll(bMut);
    allMutations.addAll(tMut);
    
    return allMutations;
  }

  /**
   * Behavior-Tree-driven mutation selection: maps the creature's dominant behavior
   * domain, scenario ID (from the canonical 120-scenario catalog), and colony size
   * to an adaptive MutationsEnum trait.
   */
  public static MutationsEnum selectBehavioralMutation(
    String behaviorDomain,
    String scenarioId,
    int populationCount
  ) {
    String scenario = scenarioId == null ? "" : scenarioId;
    String domain = behaviorDomain == null ? "" : behaviorDomain;

    if (scenario.equals("swarm_hivemind_mutation") || populationCount >= 50) {
      return MutationsEnum.CHITIN_EXOSKELETON;
    }
    if (scenario.equals("develop_venom_glands")) {
      return MutationsEnum.VENOM_GLANDS;
    }
    if (scenario.equals("develop_acid_spit")) {
      return MutationsEnum.ACID_SPIT;
    }
    if (scenario.equals("sprout_feathered_wings")) {
      return MutationsEnum.WINGS_FEATHERED;
    }
    if (scenario.equals("awaken_third_eye_psionics")) {
      return MutationsEnum.THIRD_EYE;
    }
    if (scenario.equals("evolve_bioluminescent_lure")) {
      return MutationsEnum.BIOLUMINESCENCE;
    }
    if (scenario.equals("grow_chitin_armor")) {
      return MutationsEnum.CHITIN_EXOSKELETON;
    }
    if (scenario.equals("undergo_apex_metamorphosis")) {
      return MutationsEnum.GIANT_GROWTH;
    }

    return switch (domain) {
      case "predation" -> MutationsEnum.VENOM_GLANDS;
      case "defense" -> MutationsEnum.ARMORED_PLATES;
      case "breeding" -> MutationsEnum.CHITIN_EXOSKELETON;
      case "bonding" -> MutationsEnum.BIOLUMINESCENCE;
      case "shelter_migration" -> MutationsEnum.WINGS_FEATHERED;
      default -> MutationsEnum.THIRD_EYE;
    };
  }
}