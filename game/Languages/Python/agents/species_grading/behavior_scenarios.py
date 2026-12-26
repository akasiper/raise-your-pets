"""
Behavior Tree, Decision Tree, and 120-Scenario Behavioral Catalog for Raise Your Pets animals.

Mirrors Metadata Service's Go catalog (`gosdk/service/scenarios.go`) and Java's
`BehaviorDecisionTree.java` so events emitted asynchronously over Kafka,
evaluated by Metadata, and written to Roblox Open Cloud (`SiperDecisions` /
`SpeciesWanted`) share one canonical behavioral vocabulary.

Dual-axis PSA grading:
  1) Power / Threat Potential Letter Grade: F, D, C, B, A, S, SS, SSS, SSS+
     Driven by breeding & colony power-in-numbers, combat/apex feats, evolution,
     bonding, hoarding, and high-power behavioral actions.
  2) Temperament Rating (separate axis beneath the letter grade):
     T+ Benevolent | P Peaceful | N Neutral | W Wary | H Harmful | M Malevolent
     Driven by the collective weighted average across all observed behaviors:
       - Killing to eat (`kill_and_eat_prey`) is ecologically neutral (0).
       - Killing for sport without eating (`kill_for_sport_uneaten`, etc.) strongly penalizes temperament.
       - Allowing a player to pet / helping players raises peacefulness/benevolence.
       - Retaliating against petting / attacking players drags temperament toward Harmful/Malevolent.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Any, Callable, Dict, List, Optional, Tuple


@dataclass(frozen=True)
class BehaviorScenario:
    id: str
    domain: str
    bt_branch: str
    action_kind: str
    power_weight: float
    temperament_delta: float
    colony_factor: float = 1.0
    ate_prey: bool = False
    player_directed: bool = False


# Canonical 120-scenario catalog (10 domains x 12 scenarios).
BEHAVIOR_SCENARIOS: Tuple[BehaviorScenario, ...] = (
    # 1. Sustenance & Foraging (12)
    BehaviorScenario("forage_berries", "sustenance", "Survival", "SeekFood", 1.0, 6.0),
    BehaviorScenario("graze_meadow", "sustenance", "Survival", "SeekFood", 0.5, 8.0),
    BehaviorScenario("drink_river", "sustenance", "Survival", "SeekWater", 0.5, 5.0),
    BehaviorScenario("drink_oasis", "sustenance", "Survival", "SeekWater", 0.5, 6.0),
    BehaviorScenario("scavenge_carrion", "sustenance", "Survival", "SeekFood", 2.0, 0.0, ate_prey=True),
    BehaviorScenario("dig_roots", "sustenance", "Survival", "SeekFood", 1.0, 5.0),
    BehaviorScenario("sip_nectar", "sustenance", "Survival", "SeekFood", 0.5, 10.0),
    BehaviorScenario("filter_feed", "sustenance", "Survival", "SeekFood", 1.0, 8.0),
    BehaviorScenario("crack_shellfish", "sustenance", "Survival", "SeekFood", 2.0, 1.0, ate_prey=True),
    BehaviorScenario("store_winter_cache", "sustenance", "Survival", "CacheFood", 2.5, 4.0),
    BehaviorScenario("steal_cache", "sustenance", "Survival", "StealFood", 2.5, -10.0),
    BehaviorScenario("eat_mineral_lick", "sustenance", "Survival", "SeekFood", 1.5, 5.0),

    # 2. Predation & Hunting — survival vs sport killing (12)
    BehaviorScenario("stalk_prey", "predation", "Predation", "StalkPrey", 4.0, -2.0),
    BehaviorScenario("ambush_prey", "predation", "Predation", "AmbushPrey", 5.0, -3.0),
    BehaviorScenario("chase_prey", "predation", "Predation", "ChasePrey", 4.5, -1.0),
    BehaviorScenario("pack_hunt", "predation", "Predation", "PackHunt", 7.0, 0.0, colony_factor=1.35, ate_prey=True),
    BehaviorScenario("kill_and_eat_prey", "predation", "Predation", "ConsumePrey", 5.0, 0.0, ate_prey=True),
    BehaviorScenario("kill_for_sport_uneaten", "predation", "Predation", "SportKill", 6.5, -32.0, ate_prey=False),
    BehaviorScenario("overkill_surplus_slaughter", "predation", "Predation", "SurplusKill", 8.0, -42.0, ate_prey=False),
    BehaviorScenario("toy_with_wounded_prey", "predation", "Predation", "TormentPrey", 4.0, -35.0, ate_prey=False),
    BehaviorScenario("maim_and_abandon", "predation", "Predation", "MaimPrey", 5.0, -38.0, ate_prey=False),
    BehaviorScenario("hunt_apex_rival", "predation", "Predation", "ChallengeApex", 10.0, -5.0),
    BehaviorScenario("steal_fresh_kill", "predation", "Predation", "StealKill", 4.5, -12.0, ate_prey=True),
    BehaviorScenario("share_kill_with_pack", "predation", "Predation", "ShareKill", 5.0, 12.0, colony_factor=1.2, ate_prey=True),

    # 3. Breeding, Colony & Power-in-Numbers (12)
    BehaviorScenario("courtship_display", "breeding", "Reproduction", "Courtship", 2.0, 8.0),
    BehaviorScenario("pair_bond_mate", "breeding", "Reproduction", "PairBond", 3.0, 12.0),
    BehaviorScenario("build_nest", "breeding", "Reproduction", "BuildNest", 2.5, 7.0),
    BehaviorScenario("lay_clutch", "breeding", "Reproduction", "LayClutch", 4.5, 4.0, colony_factor=1.25),
    BehaviorScenario("guard_eggs", "breeding", "Reproduction", "GuardEggs", 4.0, 2.0),
    BehaviorScenario("nurse_offspring", "breeding", "Reproduction", "NurseOffspring", 3.5, 14.0),
    BehaviorScenario("teach_offspring_hunt", "breeding", "Reproduction", "TeachOffspring", 5.0, 3.0),
    BehaviorScenario("colony_swarm_spawn", "breeding", "Reproduction", "SwarmSpawn", 9.0, -4.0, colony_factor=1.8),
    BehaviorScenario("queen_brood_surge", "breeding", "Reproduction", "BroodSurge", 11.0, -6.0, colony_factor=2.0),
    BehaviorScenario("adopt_orphan_cub", "breeding", "Reproduction", "AdoptOrphan", 3.0, 22.0),
    BehaviorScenario("seasonal_rut_duel", "breeding", "Reproduction", "RutDuel", 6.0, -6.0),
    BehaviorScenario("protect_hatchlings", "breeding", "Reproduction", "ProtectYoung", 5.5, 10.0),

    # 4. Player Interaction — peaceful vs retaliatory / hostile (12)
    BehaviorScenario("allow_player_pet", "player_interaction", "PlayerSocial", "AcceptPet", 1.0, 20.0, player_directed=True),
    BehaviorScenario("nuzzle_player_hand", "player_interaction", "PlayerSocial", "NuzzlePlayer", 1.0, 24.0, player_directed=True),
    BehaviorScenario("accept_player_treat", "player_interaction", "PlayerSocial", "AcceptTreat", 1.0, 16.0, player_directed=True),
    BehaviorScenario("follow_player_curiously", "player_interaction", "PlayerSocial", "FollowPlayer", 1.5, 15.0, player_directed=True),
    BehaviorScenario("guide_player_to_resource", "player_interaction", "PlayerSocial", "GuidePlayer", 3.0, 28.0, player_directed=True),
    BehaviorScenario("shield_wounded_player", "player_interaction", "PlayerSocial", "ShieldPlayer", 7.5, 36.0, player_directed=True),
    BehaviorScenario("retaliate_against_pet", "player_interaction", "PlayerSocial", "RetaliatePlayer", 4.5, -26.0, player_directed=True),
    BehaviorScenario("unprovoked_attack_player", "player_interaction", "PlayerSocial", "AttackPlayer", 7.5, -40.0, player_directed=True),
    BehaviorScenario("ambush_sleeping_player", "player_interaction", "PlayerSocial", "AmbushPlayer", 7.0, -42.0, player_directed=True),
    BehaviorScenario("stalk_player_camp", "player_interaction", "PlayerSocial", "StalkCamp", 4.0, -22.0, player_directed=True),
    BehaviorScenario("destroy_player_gear", "player_interaction", "PlayerSocial", "DestroyGear", 4.0, -24.0, player_directed=True),
    BehaviorScenario("flee_player_peacefully", "player_interaction", "PlayerSocial", "FleePlayer", 0.5, 12.0, player_directed=True),

    # 5. Social, Pack & Inter-Species Dynamics (12)
    BehaviorScenario("groom_packmate", "social", "PackSocial", "GroomAlly", 1.5, 14.0),
    BehaviorScenario("play_wrestle_juveniles", "social", "PackSocial", "PlayWrestle", 2.0, 16.0),
    BehaviorScenario("rally_pack_call", "social", "PackSocial", "RallyPack", 6.5, 0.0, colony_factor=1.5),
    BehaviorScenario("yield_to_elder", "social", "PackSocial", "YieldElder", 1.5, 12.0),
    BehaviorScenario("comfort_stressed_ally", "social", "PackSocial", "ComfortAlly", 2.0, 18.0),
    BehaviorScenario("mutualistic_clean_other_species", "social", "PackSocial", "SymbioticClean", 2.0, 22.0),
    BehaviorScenario("warn_herd_of_predator", "social", "PackSocial", "AlarmCall", 3.5, 18.0),
    BehaviorScenario("dominance_challenge_alpha", "social", "PackSocial", "ChallengeAlpha", 6.5, -8.0),
    BehaviorScenario("expel_rival_from_pack", "social", "PackSocial", "ExpelRival", 4.5, -12.0),
    BehaviorScenario("raid_neighbor_den", "social", "PackSocial", "RaidDen", 6.0, -26.0, colony_factor=1.3),
    BehaviorScenario("cannibalize_weak_kin", "social", "PackSocial", "CannibalizeKin", 5.5, -40.0),
    BehaviorScenario("truce_at_watering_hole", "social", "PackSocial", "WateringTruce", 2.0, 20.0),

    # 6. Defense, Territory & Survival (12)
    BehaviorScenario("patrol_territory_border", "defense", "Defense", "PatrolBorder", 4.0, -2.0),
    BehaviorScenario("scent_mark_boundary", "defense", "Defense", "ScentMark", 2.0, -1.0),
    BehaviorScenario("warning_roar_bluff", "defense", "Defense", "WarningRoar", 4.5, -6.0),
    BehaviorScenario("defend_den_from_raider", "defense", "Defense", "DefendDen", 6.5, 6.0),
    BehaviorScenario("camouflage_hide", "defense", "Defense", "Camouflage", 3.0, 5.0),
    BehaviorScenario("burrow_escape", "defense", "Defense", "BurrowEscape", 2.0, 8.0),
    BehaviorScenario("play_dead_feint", "defense", "Defense", "FeignDeath", 1.5, 8.0),
    BehaviorScenario("herd_circle_defense", "defense", "Defense", "HerdDefense", 7.0, 10.0, colony_factor=1.5),
    BehaviorScenario("territorial_charge", "defense", "Defense", "TerritorialCharge", 6.0, -18.0),
    BehaviorScenario("berserk_cornered_frenzy", "defense", "Defense", "BerserkFrenzy", 8.5, -24.0),
    BehaviorScenario("sacrifice_self_for_offspring", "defense", "Defense", "SacrificeForYoung", 6.0, 26.0),
    BehaviorScenario("evacuate_fire_or_flood", "defense", "Defense", "EvacuateHazard", 3.0, 6.0),

    # 7. Shelter, Migration & Weather Adaptation (12)
    BehaviorScenario("seek_cave_shelter", "shelter_migration", "Migration", "SeekShelter", 2.0, 4.0),
    BehaviorScenario("huddle_for_warmth", "shelter_migration", "Migration", "SeekWarmth", 2.5, 12.0, colony_factor=1.15),
    BehaviorScenario("sunbathe_recover_energy", "shelter_migration", "Migration", "Sunbathe", 1.0, 10.0),
    BehaviorScenario("enter_torpor_hibernation", "shelter_migration", "Migration", "Hibernate", 2.0, 6.0),
    BehaviorScenario("migrate_seasonal_south", "shelter_migration", "Migration", "MigrateSeasonal", 4.5, 4.0, colony_factor=1.25),
    BehaviorScenario("migrate_flee_drought", "shelter_migration", "Migration", "MigrateDrought", 4.0, 3.0),
    BehaviorScenario("cross_frozen_pass", "shelter_migration", "Migration", "CrossFrozenPass", 5.5, 2.0),
    BehaviorScenario("ride_thermal_updraft", "shelter_migration", "Migration", "RideThermal", 4.0, 6.0),
    BehaviorScenario("seek_high_ground_flood", "shelter_migration", "Migration", "SeekHighGround", 2.5, 4.0),
    BehaviorScenario("build_windbreak_burrow", "shelter_migration", "Migration", "BuildBurrow", 3.0, 6.0),
    BehaviorScenario("endure_blizzard_watch", "shelter_migration", "Migration", "EndureBlizzard", 6.0, 4.0),
    BehaviorScenario("claim_ruin_sanctuary", "shelter_migration", "Migration", "ClaimSanctuary", 4.5, 2.0),

    # 8. Bonding, Lite Crystal & Skill Synergy (12)
    BehaviorScenario("resonate_lite_crystal", "bonding", "Bonding", "ResonateCrystal", 6.0, 20.0, player_directed=True),
    BehaviorScenario("emit_warm_greet_glow", "bonding", "Bonding", "EmitGreetGlow", 3.0, 24.0, player_directed=True),
    BehaviorScenario("transfer_support_skill", "bonding", "Bonding", "TransferSkill", 5.5, 22.0, player_directed=True),
    BehaviorScenario("transfer_ultimate_skill", "bonding", "Bonding", "TransferUltimate", 10.0, 28.0, player_directed=True),
    BehaviorScenario("harmonize_with_bond_partner", "bonding", "Bonding", "HarmonizeBond", 6.5, 26.0, player_directed=True),
    BehaviorScenario("meditate_near_rune_stone", "bonding", "Bonding", "MeditateRune", 5.0, 16.0),
    BehaviorScenario("reject_forced_crystal_bond", "bonding", "Bonding", "RejectBond", 4.5, -10.0, player_directed=True),
    BehaviorScenario("corrupt_crystal_drain", "bonding", "Bonding", "CorruptCrystal", 8.0, -32.0),
    BehaviorScenario("purify_blighted_soil", "bonding", "Bonding", "PurifySoil", 6.5, 30.0),
    BehaviorScenario("awaken_ancestral_memory", "bonding", "Bonding", "AwakenMemory", 7.5, 14.0),
    BehaviorScenario("echo_player_emote", "bonding", "Bonding", "EchoEmote", 1.5, 18.0, player_directed=True),
    BehaviorScenario("guard_bonded_artifact", "bonding", "Bonding", "GuardArtifact", 6.0, 20.0, player_directed=True),

    # 9. Evolution, Mutation & Ecological Shift (12)
    BehaviorScenario("adapt_cold_fur_mutation", "evolution", "Evolution", "MutateColdFur", 6.0, 4.0),
    BehaviorScenario("develop_venom_glands", "evolution", "Evolution", "MutateVenom", 8.5, -10.0),
    BehaviorScenario("grow_chitin_armor", "evolution", "Evolution", "MutateChitin", 8.0, 0.0),
    BehaviorScenario("sprout_feathered_wings", "evolution", "Evolution", "MutateWings", 7.5, 6.0),
    BehaviorScenario("awaken_third_eye_psionics", "evolution", "Evolution", "MutatePsionics", 10.0, 4.0),
    BehaviorScenario("evolve_bioluminescent_lure", "evolution", "Evolution", "MutateBiolum", 6.5, -4.0),
    BehaviorScenario("develop_acid_spit", "evolution", "Evolution", "MutateAcidSpit", 8.5, -12.0),
    BehaviorScenario("undergo_apex_metamorphosis", "evolution", "Evolution", "ApexMetamorphosis", 12.0, 0.0),
    BehaviorScenario("swarm_hivemind_mutation", "evolution", "Evolution", "SwarmHivemind", 11.5, -10.0, colony_factor=2.2),
    BehaviorScenario("mutated_rage_frenzy", "evolution", "Evolution", "MutatedFrenzy", 9.0, -34.0),
    BehaviorScenario("symbiotic_flora_bloom", "evolution", "Evolution", "SymbioticBloom", 6.5, 26.0),
    BehaviorScenario("dormant_gene_reversion", "evolution", "Evolution", "GeneReversion", 4.0, 2.0),

    # 10. Mischief, Hoarding & World Disruption (12)
    BehaviorScenario("hoard_shiny_trinkets", "world_impact", "WorldImpact", "HoardTrinkets", 3.0, 2.0),
    BehaviorScenario("collect_rare_herbs", "world_impact", "WorldImpact", "CollectHerbs", 3.0, 10.0),
    BehaviorScenario("drop_gift_for_player", "world_impact", "WorldImpact", "DropPlayerGift", 2.5, 26.0, player_directed=True),
    BehaviorScenario("pollinate_ancient_grove", "world_impact", "WorldImpact", "PollinateGrove", 3.5, 24.0),
    BehaviorScenario("disperse_rare_seeds", "world_impact", "WorldImpact", "DisperseSeeds", 3.0, 20.0),
    BehaviorScenario("collapse_mine_tunnel", "world_impact", "WorldImpact", "CollapseTunnel", 7.5, -28.0),
    BehaviorScenario("poison_watering_hole", "world_impact", "WorldImpact", "PoisonWater", 8.5, -45.0),
    BehaviorScenario("burn_brushland_recklessly", "world_impact", "WorldImpact", "BurnBrushland", 8.0, -36.0),
    BehaviorScenario("sabotage_trade_caravan", "world_impact", "WorldImpact", "SabotageCaravan", 6.5, -28.0, player_directed=True),
    BehaviorScenario("stampede_settlement", "world_impact", "WorldImpact", "Stampede", 9.0, -32.0, colony_factor=1.6),
    BehaviorScenario("mimic_distress_call_trap", "world_impact", "WorldImpact", "DistressTrap", 6.5, -36.0, player_directed=True),
    BehaviorScenario("serenade_moonlight_chorus", "world_impact", "WorldImpact", "MoonlightChorus", 2.5, 22.0),
)

SCENARIO_BY_ID: Dict[str, BehaviorScenario] = {s.id: s for s in BEHAVIOR_SCENARIOS}


# ---------------------------------------------------------------------------
# Behavior Tree + Utility Decision Tree primitives
# ---------------------------------------------------------------------------

@dataclass
class BTBlackboard:
    hunger: float = 0.0
    energy: float = 0.8
    threat: float = 0.0
    temperament: float = 0.0
    population: int = 1
    player_action: str = ""
    ate_prey: Optional[bool] = None
    factors: Dict[str, float] = field(default_factory=dict)
    selected: Optional[BehaviorScenario] = None
    candidate_scores: Dict[str, float] = field(default_factory=dict)


class BTNode:
    def tick(self, bb: BTBlackboard) -> bool:
        raise NotImplementedError


class Selector(BTNode):
    def __init__(self, children: List[BTNode]):
        self.children = children

    def tick(self, bb: BTBlackboard) -> bool:
        return any(c.tick(bb) for c in self.children)


class Sequence(BTNode):
    def __init__(self, children: List[BTNode]):
        self.children = children

    def tick(self, bb: BTBlackboard) -> bool:
        return all(c.tick(bb) for c in self.children)


class Condition(BTNode):
    def __init__(self, check: Callable[[BTBlackboard], bool]):
        self.check = check

    def tick(self, bb: BTBlackboard) -> bool:
        return bool(self.check(bb))


class Action(BTNode):
    def __init__(self, scenario_id: str):
        self.scenario_id = scenario_id

    def tick(self, bb: BTBlackboard) -> bool:
        sc = SCENARIO_BY_ID.get(self.scenario_id)
        if sc is None:
            return False
        bb.selected = sc
        return True


class UtilityDecisionNode(BTNode):
    """Decision-tree node that scores candidate branches from situational factors."""

    def __init__(self, options: List[Tuple[str, Callable[[BTBlackboard], float], BTNode]]):
        self.options = options

    def tick(self, bb: BTBlackboard) -> bool:
        ranked: List[Tuple[float, str, BTNode]] = []
        for name, scorer, node in self.options:
            score = float(scorer(bb))
            bb.candidate_scores[name] = round(score, 3)
            if score > 0:
                ranked.append((score, name, node))
        ranked.sort(key=lambda item: item[0], reverse=True)
        for _, _, node in ranked:
            if node.tick(bb):
                return True
        return False


def evaluate_npc_behavior_tree(bb: BTBlackboard) -> Optional[BehaviorScenario]:
    """Run the NPC Behavior Tree + Decision Tree over situational factors."""
    tree = Selector([
        # Player interaction subtree
        Sequence([
            Condition(lambda b: bool(b.player_action)),
            UtilityDecisionNode([
                ("allow_player_pet", lambda b: 0.5 + b.temperament / 100.0 + b.factors.get("trust", 0.5) if b.player_action in ("pet", "treat", "greet") else 0.0, Action("allow_player_pet")),
                ("shield_wounded_player", lambda b: 1.2 + b.temperament / 100.0 if b.player_action == "wounded" else 0.0, Action("shield_wounded_player")),
                ("retaliate_against_pet", lambda b: 0.4 + b.factors.get("aggression", 0.3) - b.temperament / 100.0 if b.player_action in ("pet", "approach") else 0.0, Action("retaliate_against_pet")),
                ("unprovoked_attack_player", lambda b: 0.6 + b.factors.get("aggression", 0.2) - b.temperament / 80.0 if (b.temperament <= -25 or b.factors.get("aggression", 0.0) >= 0.75) else 0.0, Action("unprovoked_attack_player")),
                ("flee_player_peacefully", lambda b: 0.35 + b.factors.get("fear", 0.4), Action("flee_player_peacefully")),
            ]),
        ]),
        # Predation resolution subtree
        Sequence([
            Condition(lambda b: b.ate_prey is not None),
            UtilityDecisionNode([
                ("kill_and_eat_prey", lambda b: 1.5 if b.ate_prey else 0.0, Action("kill_and_eat_prey")),
                ("overkill_surplus_slaughter", lambda b: 2.0 if (not b.ate_prey and b.factors.get("kill_count", 1) >= 3) else 0.0, Action("overkill_surplus_slaughter")),
                ("kill_for_sport_uneaten", lambda b: 1.6 if not b.ate_prey else 0.0, Action("kill_for_sport_uneaten")),
            ]),
        ]),
        # Needs, colony swarm, defense & ecological utility decision tree
        UtilityDecisionNode([
            ("queen_brood_surge", lambda b: 1.4 if b.population >= 50 else 0.0, Action("queen_brood_surge")),
            ("colony_swarm_spawn", lambda b: 1.0 if b.population >= 15 else 0.0, Action("colony_swarm_spawn")),
            ("pack_hunt", lambda b: b.hunger + 0.4 if (b.hunger >= 0.6 and b.population >= 4) else 0.0, Action("pack_hunt")),
            ("forage_berries", lambda b: b.hunger + 0.1 if b.hunger >= 0.4 else 0.0, Action("forage_berries")),
            ("herd_circle_defense", lambda b: b.threat + 0.3 if (b.threat >= 0.5 and b.population >= 4) else 0.0, Action("herd_circle_defense")),
            ("camouflage_hide", lambda b: b.threat + 0.1 if b.threat >= 0.4 else 0.0, Action("camouflage_hide")),
            ("sunbathe_recover_energy", lambda b: 1.0 - b.energy if b.energy < 0.4 else 0.0, Action("sunbathe_recover_energy")),
            ("graze_meadow", lambda b: 0.25, Action("graze_meadow")),
        ]),
    ])
    tree.tick(bb)
    return bb.selected


# ---------------------------------------------------------------------------
# Collective weighted-average Dual-Axis PSA scorer
# ---------------------------------------------------------------------------

def power_grade_label(score: int) -> str:
    """Full PSA Power / Threat letter grade ladder: F..SSS+."""
    if score >= 98:
        return "SSS+"
    if score >= 96:
        return "SSS"
    if score >= 93:
        return "SS"
    if score >= 90:
        return "S"
    if score >= 80:
        return "A"
    if score >= 70:
        return "B"
    if score >= 55:
        return "C"
    if score >= 40:
        return "D"
    return "F"


def temperament_rating(score: float) -> Tuple[str, str]:
    """Map collective weighted-average temperament (-100..+100) to (code, label)."""
    if score >= 40.0:
        return "T+", "Benevolent"
    if score >= 15.0:
        return "P", "Peaceful"
    if score > -15.0:
        return "N", "Neutral"
    if score > -35.0:
        return "W", "Wary"
    if score > -65.0:
        return "H", "Harmful"
    return "M", "Malevolent"


def compute_collective_temperament(
    behavior_events: Dict[str, int],
    *,
    survival_kills: int = 0,
    sport_kills: int = 0,
    peaceful_interactions: int = 0,
    hostile_interactions: int = 0,
    prior_weight: float = 2.0,
) -> Tuple[float, str, str]:
    """
    Compute the species' temperament as a collective weighted average across all
    observed behavior-tree events (smoothed with a small neutral prior so one
    stray event cannot immediately brand an entire species).

    Each scenario contributes `temperament_delta * count` scaled into -100..+100.
    Killing to eat (`kill_and_eat_prey` / `survival_kills`) has 0 penalty.
    Killing for sport (`kill_for_sport_uneaten` / `sport_kills`) heavily pulls
    toward Harmful / Malevolent.
    """
    weighted_sum = 0.0
    total_weight = prior_weight  # neutral 0.0 prior

    for scenario_id, raw_count in (behavior_events or {}).items():
        count = max(0, int(raw_count))
        if count <= 0:
            continue
        sc = SCENARIO_BY_ID.get(scenario_id)
        if sc is None:
            continue
        # Scale scenario delta (~ -45..+36) onto the -100..+100 temperament axis.
        normalized = max(-100.0, min(100.0, sc.temperament_delta * 2.5))
        weight = float(count) * (1.5 if sc.player_directed else 1.0)
        weighted_sum += normalized * weight
        total_weight += weight

    # Fold explicit summary counters when callers didn't already log them as scenarios.
    if survival_kills > 0 and "kill_and_eat_prey" not in (behavior_events or {}):
        # Ecological survival kills are neutral (0.0) — add weight without negative bias.
        total_weight += float(survival_kills) * 0.5
    if sport_kills > 0 and "kill_for_sport_uneaten" not in (behavior_events or {}):
        w = float(sport_kills) * 1.5
        weighted_sum += -85.0 * w
        total_weight += w
    if peaceful_interactions > 0 and "allow_player_pet" not in (behavior_events or {}):
        w = float(peaceful_interactions) * 1.5
        weighted_sum += 55.0 * w
        total_weight += w
    if hostile_interactions > 0 and "retaliate_against_pet" not in (behavior_events or {}):
        w = float(hostile_interactions) * 1.5
        weighted_sum += -70.0 * w
        total_weight += w

    avg = round(max(-100.0, min(100.0, weighted_sum / total_weight)), 2)
    code, label = temperament_rating(avg)
    return avg, code, label


def compute_behavior_power_bonus(
    behavior_events: Dict[str, int],
    colony_population: int = 1,
) -> float:
    """
    Compute the collective average power/threat contribution from behavior-tree
    scenarios plus colony power-in-numbers (e.g. mega-ant swarms).
    """
    pop = max(1, int(colony_population or 1))
    colony_boost = 0.0
    if pop > 1:
        # Power in numbers: 10 -> +4, 100 -> +9, 1000 -> +15, capped at +24.
        colony_boost = min(24.0, math.log10(pop) * 4.8)

    if not behavior_events:
        return round(colony_boost, 2)

    weighted_power = 0.0
    total_events = 0
    for scenario_id, raw_count in behavior_events.items():
        count = max(0, int(raw_count))
        if count <= 0:
            continue
        sc = SCENARIO_BY_ID.get(scenario_id)
        if sc is None:
            continue
        eff = sc.power_weight
        if pop > 1 and sc.colony_factor > 1.0:
            eff *= 1.0 + math.log10(pop) * 0.35 * (sc.colony_factor - 1.0)
        weighted_power += eff * count
        total_events += count

    if total_events == 0:
        return round(colony_boost, 2)

    avg_power = weighted_power / total_events
    # Volume damping so sustained high-power behavior lifts the species smoothly.
    volume_factor = min(1.0, total_events / 5.0)
    return round(min(45.0, avg_power * 2.4 * volume_factor + colony_boost), 2)
