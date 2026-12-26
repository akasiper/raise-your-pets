"""Unit tests for dual-axis species PSA grading & behavior/decision trees."""

from agents.species_grading.behavior_scenarios import (
    BEHAVIOR_SCENARIOS,
    BTBlackboard,
    SCENARIO_BY_ID,
    evaluate_npc_behavior_tree,
)
from agents.species_grading.controller import SpeciesStats, _from_entry, _grade_label, _synthetic_species


def test_grade_labels():
    assert _grade_label(99) == "SSS+"
    assert _grade_label(96) == "SSS"
    assert _grade_label(94) == "SS"
    assert _grade_label(91) == "S"
    assert _grade_label(82) == "A"
    assert _grade_label(72) == "B"
    assert _grade_label(60) == "C"
    assert _grade_label(42) == "D"
    assert _grade_label(0) == "F"


def test_breed_raises_score_more_than_kills():
    low = SpeciesStats("a", breed_events=1, kill_events=20)
    high = SpeciesStats("b", breed_events=20, kill_events=1)
    low.recompute()
    high.recompute()
    assert high.score > low.score


def test_trade_dump_soft_cap():
    kept = SpeciesStats("kept", breed_events=5, trade_events=2)
    dumped = SpeciesStats("dumped", breed_events=5, trade_events=40)
    kept.recompute()
    dumped.recompute()
    assert kept.score > dumped.score


def test_synthetic_ranking_spread():
    rows = _synthetic_species()
    scores = [r.score for r in rows]
    assert max(scores) > min(scores)
    assert all(0 <= s <= 100 for s in scores)


def test_catalog_has_120_unique_scenarios_across_10_domains():
    assert len(BEHAVIOR_SCENARIOS) >= 120
    assert len(SCENARIO_BY_ID) == len(BEHAVIOR_SCENARIOS)
    domains = {s.domain for s in BEHAVIOR_SCENARIOS}
    assert len(domains) >= 10


def test_kill_to_eat_stays_neutral_vs_kill_for_sport_malevolent():
    hunter = SpeciesStats("frostwolf")
    hunter.record_behavior("kill_and_eat_prey", 10)
    hunter.recompute()
    assert hunter.temperament_label == "Neutral"
    assert hunter.temperament_score == 0.0

    killer = SpeciesStats("blooddrake")
    killer.record_behavior("kill_for_sport_uneaten", 10)
    killer.recompute()
    assert killer.temperament_label in ("Harmful", "Malevolent")
    assert killer.temperament_score < -50.0


def test_player_pet_allowed_vs_retaliation_separates_temperament():
    friendly = SpeciesStats("lumenhare")
    friendly.record_behavior("allow_player_pet", 8)
    friendly.record_behavior("nuzzle_player_hand", 4)
    friendly.recompute()
    assert friendly.temperament_label in ("Peaceful", "Benevolent")
    assert friendly.temperament_score > 30.0

    snappy = SpeciesStats("thornimp")
    snappy.record_behavior("retaliate_against_pet", 6)
    snappy.record_behavior("unprovoked_attack_player", 4)
    snappy.recompute()
    assert snappy.temperament_label in ("Harmful", "Malevolent")
    assert snappy.temperament_score < -50.0


def test_strong_peaceful_vs_weak_harmful_dual_axis():
    guardian = SpeciesStats("celestial_stag", breed_events=20, bond_events=15, colony_population=20)
    guardian.record_behavior("shield_wounded_player", 6)
    guardian.record_behavior("transfer_ultimate_skill", 4)
    guardian.record_behavior("allow_player_pet", 6)
    guardian.recompute()
    assert guardian.grade in ("S", "SS", "SSS", "SSS+")
    assert guardian.temperament_label == "Benevolent"

    pest = SpeciesStats("thornimp", breed_events=0, bond_events=0, colony_population=1)
    pest.record_behavior("retaliate_against_pet", 6)
    pest.record_behavior("kill_for_sport_uneaten", 6)
    pest.recompute()
    assert pest.grade in ("F", "D", "C")
    assert pest.temperament_label in ("Harmful", "Malevolent")


def test_power_in_numbers_colony_breeding_boosts_threat_grade():
    solo = SpeciesStats("mega_ant_solo", breed_events=10, colony_population=1)
    solo.record_behavior("queen_brood_surge", 5)
    solo.recompute()

    swarm = SpeciesStats("mega_ant_swarm", breed_events=10, colony_population=500)
    swarm.record_behavior("queen_brood_surge", 5)
    swarm.recompute()
    assert swarm.score > solo.score


def test_collective_average_balances_good_and_bad_actions():
    mixed = SpeciesStats("mixed_fox")
    mixed.record_behavior("allow_player_pet", 5)       # +20 * 2.5 = +50
    mixed.record_behavior("retaliate_against_pet", 5)  # -26 * 2.5 = -65
    mixed.recompute()
    # Collective average stays near Neutral/Wary rather than snapping to Malevolent
    assert -25.0 < mixed.temperament_score < 10.0


def test_behavior_tree_chooses_dynamically_by_factors():
    peaceful_bb = BTBlackboard(player_action="pet", temperament=50.0, factors={"trust": 0.9, "aggression": 0.05})
    assert evaluate_npc_behavior_tree(peaceful_bb).id == "allow_player_pet"

    hostile_bb = BTBlackboard(player_action="pet", temperament=-40.0, factors={"trust": 0.0, "aggression": 0.9})
    assert evaluate_npc_behavior_tree(hostile_bb).id in ("retaliate_against_pet", "unprovoked_attack_player")

    ate_bb = BTBlackboard(ate_prey=True)
    assert evaluate_npc_behavior_tree(ate_bb).id == "kill_and_eat_prey"

    sport_bb = BTBlackboard(ate_prey=False)
    assert evaluate_npc_behavior_tree(sport_bb).id == "kill_for_sport_uneaten"


def test_from_entry_folds_opencloud_decision_trace():
    decision = {
        "schema": "siper.decision.v1",
        "behavior": {"selectedScenario": "kill_for_sport_uneaten"},
        "actions": [{"kind": "UpdateSpeciesGrade", "params": {"populationCount": 120}}],
    }
    stats = _from_entry("mega_ant", {"breed_events": 12}, decision=decision)
    assert stats.colony_population == 120
    assert stats.behavior_events["kill_for_sport_uneaten"] == 1
    assert stats.sport_kills == 1
