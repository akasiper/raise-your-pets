package com.siper_studios.raise_your_pets.shared.Utils.Enums;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

public enum MutationsEnum {

    // PHYSICAL - Core body structure and extra limbs
    EXTRA_ARM_PAIR("Extra Arm Pair", EvolutionsCategoryEnum.PHYSICAL, 4, "Grants two additional functional arms"),
    EXTRA_LEG_PAIR("Extra Leg Pair", EvolutionsCategoryEnum.PHYSICAL, 4, "Grants two additional legs, increases stability and speed"),
    TENTACLE_ARMS("Tentacle Arms", EvolutionsCategoryEnum.PHYSICAL, 5, "Replaces arms with flexible, strong tentacles"),
    PREHENSILE_TAIL("Prehensile Tail", EvolutionsCategoryEnum.PHYSICAL, 3, "A strong, dexterous tail capable of grasping"),
    SCORPION_TAIL("Scorpion Tail", EvolutionsCategoryEnum.PHYSICAL, 5, "A venomous, segmented tail with a stinger"),
    ELONGATED_LIMBS("Elongated Limbs", EvolutionsCategoryEnum.PHYSICAL, 4, "Longer arms and legs increase reach"),
    DIGITIGRADE_LEGS("Digitigrade Legs", EvolutionsCategoryEnum.PHYSICAL, 4, "Legs bent like animals, improves speed and agility"),

    // AGILITY - Movement and mobility focused mutations
    WINGS_FEATHERED("Feathered Wings", EvolutionsCategoryEnum.AGILITY, 5, "Large feathered wings allowing sustained flight"),
    WINGS_BAT("Bat Wings", EvolutionsCategoryEnum.AGILITY, 4, "Leathery bat-like wings for agile flight"),
    WINGS_INSECT("Insect Wings", EvolutionsCategoryEnum.AGILITY, 4, "Light insect wings enabling fast, hovering flight"),
    HOOVES("Hooves", EvolutionsCategoryEnum.AGILITY, 3, "Hard hooves replace feet, good for running"),
    WEBBED_HANDS("Webbed Hands", EvolutionsCategoryEnum.AGILITY, 3, "Webbing between fingers improves swimming"),

    // SENSES - Sensory enhancements
    THIRD_EYE("Third Eye", EvolutionsCategoryEnum.SENSES, 3, "An extra eye on the forehead granting enhanced perception"),
    MULTIPLE_EYES("Multiple Eyes", EvolutionsCategoryEnum.SENSES, 4, "Several eyes providing near 360° vision"),
    ECHLOCATION_ORGAN("Echolocation Organ", EvolutionsCategoryEnum.SENSES, 5, "Allows sonar-based navigation and hunting"),
    ANTENNAE("Antennae", EvolutionsCategoryEnum.SENSES, 3, "Sensitive antennae for detecting chemicals and air currents"),

    // BIOLOGY - Fundamental biological / organic changes
    EXTENDED_JAW("Extended Jaw", EvolutionsCategoryEnum.BIOLOGY, 3, "Significantly lengthened jaw for better reach"),
    SPLIT_JAW("Split Jaw", EvolutionsCategoryEnum.BIOLOGY, 4, "Jaw splits apart like a snake for larger bites"),
    MANDIBLES("Mandibles", EvolutionsCategoryEnum.BIOLOGY, 4, "Insect-like mandibles for cutting and crushing"),
    TUSKS("Tusks", EvolutionsCategoryEnum.BIOLOGY, 3, "Large protruding tusks for combat and display"),
    HORNS("Horns", EvolutionsCategoryEnum.BIOLOGY, 3, "Strong horns growing from the head"),
    BIOLUMINESCENCE("Bioluminescence", EvolutionsCategoryEnum.BIOLOGY, 4, "Glowing body parts that can emit light"),
    CAMOUFLAGE_SKIN("Camouflage Skin", EvolutionsCategoryEnum.BIOLOGY, 4, "Skin that can change color to blend with surroundings"),
    TRANSLUCENT_SKIN("Translucent Skin", EvolutionsCategoryEnum.BIOLOGY, 3, "Semi-transparent skin making internal structures visible"),
    SLIMY_COATING("Slimy Coating", EvolutionsCategoryEnum.BIOLOGY, 3, "Constant slippery mucus layer reduces grip and friction"),
    VENOM_GLANDS("Venom Glands", EvolutionsCategoryEnum.BIOLOGY, 5, "Produces and delivers potent venom"),
    ACID_SPIT("Acid Spit", EvolutionsCategoryEnum.BIOLOGY, 5, "Can projectile spit corrosive acid"),
    GILLS("Gills", EvolutionsCategoryEnum.BIOLOGY, 5, "Allows breathing underwater"),
    AMORPHOUS_BODY("Amorphous Body", EvolutionsCategoryEnum.BIOLOGY, 8, "Body can change shape and squeeze through gaps"),
    SEGMENTED_BODY("Segmented Body", EvolutionsCategoryEnum.BIOLOGY, 6, "Body is divided into controllable segments"),
    PARASITIC_TWIN("Parasitic Twin", EvolutionsCategoryEnum.BIOLOGY, 7, "A smaller twin partially fused to the body"),

    // DEFENSIVE / PHYSICAL durability mutations
    CHITIN_EXOSKELETON("Chitin Exoskeleton", EvolutionsCategoryEnum.PHYSICAL, 6, "Hard insect-like armor plating"),
    ARMORED_PLATES("Armored Plates", EvolutionsCategoryEnum.PHYSICAL, 5, "Bony or keratin plates covering the body"),
    SPIKED_SKIN("Spiked Skin", EvolutionsCategoryEnum.PHYSICAL, 4, "Sharp spikes covering the skin for defense"),
    REINFORCED_BONES("Reinforced Bones", EvolutionsCategoryEnum.PHYSICAL, 5, "Denser, stronger bones resistant to breakage"),
    DOUBLE_HEART("Double Heart", EvolutionsCategoryEnum.PHYSICAL, 4, "Two hearts greatly improve endurance and blood flow"),
    EXPANDED_LUNGS("Expanded Lungs", EvolutionsCategoryEnum.PHYSICAL, 4, "Much larger lung capacity for prolonged activity"),

    // SIZE / FORM changes
    GIANT_GROWTH("Giant Growth", EvolutionsCategoryEnum.PHYSICAL, 6, "Massively increases overall body size and strength"),
    DWARF_SHRINK("Dwarf Shrink", EvolutionsCategoryEnum.PHYSICAL, 5, "Significantly reduces body size while retaining strength"),
    BULKY_MUSCULATURE("Bulky Musculature", EvolutionsCategoryEnum.PHYSICAL, 4, "Extreme muscle growth and body mass"),
    HUNCHBACK_FORM("Hunchback Form", EvolutionsCategoryEnum.PHYSICAL, 3, "Hunched posture with reinforced spine"),

    // MOBILITY / Gripping enhancements
    CLAWS("Claws", EvolutionsCategoryEnum.AGILITY, 3, "Sharp retractable or fixed claws on hands and feet"),
    SUCTION_CUPS("Suction Cups", EvolutionsCategoryEnum.AGILITY, 4, "Suction pads on hands for climbing and gripping"),

    // OFFENSIVE / ENERGY-based
    ELECTRIC_ORGANS("Electric Organs", EvolutionsCategoryEnum.ENERGY, 6, "Generates electric shocks for stun or defense"),
    BONE_SPIKES("Bone Spikes", EvolutionsCategoryEnum.PHYSICAL, 4, "Can project or stab with sharpened bones"),
    RETRACTABLE_BLADES("Retractable Blades", EvolutionsCategoryEnum.PHYSICAL, 5, "Bone or keratin blades that extend from limbs"),

    // EXTREME / REGENERATIVE
    DETACHABLE_LIMBS("Detachable Limbs", EvolutionsCategoryEnum.PHYSICAL, 6, "Can shed and regrow limbs at will"),
    REGENERATIVE_TISSUE("Regenerative Tissue", EvolutionsCategoryEnum.PHYSICAL, 7, "Extremely fast healing and limb regeneration"),
    FLEXIBLE_CARTILAGE_SKELETON("Flexible Cartilage Skeleton", EvolutionsCategoryEnum.PHYSICAL, 6, "Mostly cartilage skeleton allows extreme flexibility");

    private final String displayName;
    private final EvolutionsCategoryEnum category;
    private final int rarity;        // 1-10 (higher = rarer)
    private final String description;

    MutationsEnum(String displayName, EvolutionsCategoryEnum category, int rarity, String description) {
        this.displayName = displayName;
        this.category = category;
        this.rarity = rarity;
        this.description = description;
    }

    public String getDisplayName() { return displayName; }
    public EvolutionsCategoryEnum getCategory() { return category; }
    public int getRarity() { return rarity; }
    public String getDescription() { return description; }
    public static List<MutationsEnum> getAllMutations() { return new ArrayList<>(Arrays.asList(MutationsEnum.values())); }// Basic - returns all mutations
}