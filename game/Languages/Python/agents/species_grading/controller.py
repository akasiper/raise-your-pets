"""
Species Wanted / Dual-Axis PSA grading agent.

Reads habit & behavior-tree signals from Roblox Open Cloud DataStores
(`SpeciesWanted` + async Metadata writebacks in `SiperDecisions` / legacy `AWDecisions`), recomputes
dynamic dual-axis PSA ratings, persists the leaderboard, and posts Discord embeds:

- Axis 1 (Power / Threat Potential): Letter grade F, D, C, B, A, S, SS, SSS, SSS+
  Driven by breeding & colony power-in-numbers, bonding, hoarding, discovery,
  and weighted-average behavior-tree power signals.
- Axis 2 (Temperament / Alignment): T+ Benevolent, P Peaceful, N Neutral,
  W Wary, H Harmful, M Malevolent
  Driven by the collective weighted average across all 120 behavior-tree
  scenarios (survival kill-to-eat = neutral, uneaten sport kills = malevolent,
  allowing player petting = peaceful, retaliating/attacking players = harmful).

Discord setup: create channel -> create webhook -> set PSA_BOT_WEBHOOK_URL.
Local/dev may still read PSA_BOT_DISCORD_WEBHOOK_URL. Raise Your Pets owns this Discord path.
No second webhook required. No Discord bot token required for this path.
"""

from __future__ import annotations

import logging
import os
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from opencloud.client import OpenCloudClient
from opencloud.config import OpenCloudConfig, PYTHON_ROOT, load_config
from opencloud.profile_store import unwrap_profile, wrap_profile

from .behavior_scenarios import (
    compute_behavior_power_bonus,
    compute_collective_temperament,
    power_grade_label,
)
from .discord_board import (
    build_grade_shift_embeds,
    build_leaderboard_embed,
    post_grade_shifts,
    post_or_edit_leaderboard,
)

logger = logging.getLogger(__name__)

SNAPSHOT_DIR = PYTHON_ROOT / "artifacts"
SPECIES_STORE = "SpeciesWanted"
LEADERBOARD_KEY = "leaderboard_top"
DISCORD_META_KEY = "discord_board_meta"
REPORT_PATH = SNAPSHOT_DIR / "species_wanted_report.json"
MESSAGING_TOPIC = "SpeciesWanted"
KEY_PREFIX = "species_"


@dataclass
class SpeciesStats:
    species_id: str
    breed_events: int = 0
    bond_events: int = 0
    drop_hoard_days: int = 0
    kill_events: int = 0
    trade_events: int = 0
    discovery_scans: int = 0
    # Dual-axis PSA behavioral signals (fed asynchronously via Kafka -> Metadata -> Open Cloud)
    survival_kills: int = 0
    sport_kills: int = 0
    peaceful_interactions: int = 0
    hostile_interactions: int = 0
    colony_population: int = 1
    behavior_events: Dict[str, int] = field(default_factory=dict)
    # Power / Threat axis
    score: int = 40
    grade: str = "D"
    previous_score: int = 40
    previous_grade: str = "D"
    # Temperament / Peacefulness axis (separate rating underneath the letter grade)
    temperament_score: float = 0.0
    temperament_grade: str = "N"
    temperament_label: str = "Neutral"
    previous_temperament_label: str = "Neutral"
    combined_psa: str = "D · Neutral"

    def record_behavior(self, scenario_id: str, count: int = 1) -> None:
        if count <= 0:
            return
        self.behavior_events[scenario_id] = self.behavior_events.get(scenario_id, 0) + int(count)
        if scenario_id == "kill_and_eat_prey":
            self.survival_kills += count
        elif scenario_id in ("kill_for_sport_uneaten", "overkill_surplus_slaughter", "maim_and_abandon"):
            self.sport_kills += count
        elif scenario_id in ("allow_player_pet", "nuzzle_player_hand", "accept_player_treat", "shield_wounded_player", "guide_player_to_resource"):
            self.peaceful_interactions += count
        elif scenario_id in ("retaliate_against_pet", "unprovoked_attack_player", "ambush_sleeping_player", "stalk_player_camp"):
            self.hostile_interactions += count

    def recompute(self) -> None:
        self.previous_score = self.score
        self.previous_grade = self.grade
        self.previous_temperament_label = self.temperament_label

        # Axis 1: Power / Threat Potential (0..100 -> F..SSS+)
        next_score = 40.0
        next_score += self.breed_events * 2
        next_score += self.bond_events
        next_score += self.drop_hoard_days // 3
        next_score += self.discovery_scans // 4
        next_score -= self.kill_events // 5
        if self.trade_events > self.breed_events * 3:
            next_score -= 8
        next_score += compute_behavior_power_bonus(
            self.behavior_events,
            colony_population=self.colony_population,
        )
        self.score = max(0, min(100, int(round(next_score))))
        self.grade = _grade_label(self.score)

        # Axis 2: Temperament / Peacefulness vs Malevolence (collective weighted average)
        t_score, t_code, t_label = compute_collective_temperament(
            self.behavior_events,
            survival_kills=self.survival_kills,
            sport_kills=self.sport_kills,
            peaceful_interactions=self.peaceful_interactions,
            hostile_interactions=self.hostile_interactions,
        )
        self.temperament_score = t_score
        self.temperament_grade = t_code
        self.temperament_label = t_label
        self.combined_psa = f"{self.grade} · {self.temperament_label}"


@dataclass
class SpeciesWantedReport:
    generated_at: str
    mode: str
    universe_id: Optional[int]
    top_wanted: List[Dict[str, Any]] = field(default_factory=list)
    graded_count: int = 0
    notes: List[str] = field(default_factory=list)
    applied_live: bool = False
    discord_posted: bool = False
    drifted: List[str] = field(default_factory=list)
    grade_shifts: List[Dict[str, Any]] = field(default_factory=list)
    discord_board_message_id: Optional[str] = None
    discord_shifts_posted: int = 0

    def to_json(self) -> str:
        import json

        return json.dumps(asdict(self), indent=2)


def _grade_label(score: int) -> str:
    return power_grade_label(score)


def _synthetic_species() -> List[SpeciesStats]:
    samples = [
        # Strong & Benevolent guardian
        SpeciesStats(
            "emberfox",
            breed_events=18,
            bond_events=12,
            drop_hoard_days=9,
            kill_events=2,
            survival_kills=2,
            discovery_scans=8,
            colony_population=12,
            behavior_events={
                "allow_player_pet": 8,
                "shield_wounded_player": 4,
                "resonate_lite_crystal": 5,
                "kill_and_eat_prey": 2,
                "transfer_ultimate_skill": 2,
            },
            score=50,
            grade="C",
        ),
        # Mega-ant swarm: huge power-in-numbers + aggressive/malevolent
        SpeciesStats(
            "mega_ant",
            breed_events=24,
            bond_events=2,
            drop_hoard_days=6,
            kill_events=14,
            sport_kills=9,
            hostile_interactions=6,
            colony_population=450,
            behavior_events={
                "queen_brood_surge": 6,
                "colony_swarm_spawn": 10,
                "swarm_hivemind_mutation": 3,
                "kill_for_sport_uneaten": 9,
                "retaliate_against_pet": 6,
            },
            score=75,
            grade="B",
        ),
        # Ecological hunter: kills to eat (stays Neutral, NOT marked evil)
        SpeciesStats(
            "tidehorn",
            breed_events=10,
            bond_events=8,
            drop_hoard_days=4,
            kill_events=6,
            survival_kills=6,
            trade_events=40,
            colony_population=8,
            behavior_events={"kill_and_eat_prey": 6, "pack_hunt": 4, "patrol_territory_border": 3},
            score=70,
            grade="B",
        ),
        # Peaceful companion
        SpeciesStats(
            "glassmoth",
            breed_events=4,
            bond_events=16,
            drop_hoard_days=15,
            kill_events=1,
            peaceful_interactions=10,
            discovery_scans=20,
            behavior_events={
                "allow_player_pet": 6,
                "nuzzle_player_hand": 4,
                "pollinate_ancient_grove": 5,
                "serenade_moonlight_chorus": 3,
            },
            score=40,
            grade="D",
        ),
        # Weak but harmful creature (proves low letter grade != peaceful)
        SpeciesStats(
            "thornimp",
            breed_events=1,
            bond_events=0,
            drop_hoard_days=1,
            kill_events=4,
            sport_kills=4,
            hostile_interactions=5,
            colony_population=2,
            behavior_events={
                "retaliate_against_pet": 5,
                "destroy_player_gear": 4,
                "kill_for_sport_uneaten": 4,
            },
            score=40,
            grade="D",
        ),
    ]
    for row in samples:
        stored_score = row.score
        stored_grade = row.grade
        row.recompute()
        row.previous_score = stored_score
        row.previous_grade = stored_grade
    return samples


def _from_entry(species_id: str, raw: Any, decision: Optional[dict] = None) -> SpeciesStats:
    unwrapped = unwrap_profile(raw)
    data = unwrapped if isinstance(unwrapped, dict) else {}
    stored_score = int(data.get("score") or 40)
    stored_grade = str(data.get("grade") or _grade_label(stored_score))
    raw_behaviors = data.get("behavior_events") or data.get("behaviorEvents") or {}
    behaviors: Dict[str, int] = {}
    if isinstance(raw_behaviors, dict):
        for k, v in raw_behaviors.items():
            try:
                behaviors[str(k)] = int(v)
            except (TypeError, ValueError):
                continue

    stats = SpeciesStats(
        species_id=species_id,
        breed_events=int(data.get("breed_events") or data.get("breedEvents") or 0),
        bond_events=int(data.get("bond_events") or data.get("bondEvents") or 0),
        drop_hoard_days=int(data.get("drop_hoard_days") or data.get("dropHoardDays") or 0),
        kill_events=int(data.get("kill_events") or data.get("killEvents") or 0),
        trade_events=int(data.get("trade_events") or data.get("tradeEvents") or 0),
        discovery_scans=int(data.get("discovery_scans") or data.get("discoveryScans") or 0),
        survival_kills=int(data.get("survival_kills") or data.get("survivalKills") or 0),
        sport_kills=int(data.get("sport_kills") or data.get("sportKills") or 0),
        peaceful_interactions=int(data.get("peaceful_interactions") or data.get("peacefulInteractions") or 0),
        hostile_interactions=int(data.get("hostile_interactions") or data.get("hostileInteractions") or 0),
        colony_population=max(1, int(data.get("colony_population") or data.get("colonyPopulation") or 1)),
        behavior_events=behaviors,
        score=stored_score,
        grade=stored_grade,
        temperament_label=str(data.get("temperament_label") or data.get("temperamentLabel") or "Neutral"),
    )

    # Fold latest async Metadata Behavior-Tree decision from Open Cloud SiperDecisions (fallback AWDecisions) if present.
    if isinstance(decision, dict):
        trace = decision.get("behavior")
        if isinstance(trace, dict) and trace.get("selectedScenario"):
            stats.record_behavior(str(trace["selectedScenario"]), 1)
        for act in decision.get("actions") or []:
            if isinstance(act, dict):
                params = act.get("params") or {}
                if isinstance(params, dict):
                    pop = params.get("populationCount")
                    if isinstance(pop, (int, float)) and int(pop) > stats.colony_population:
                        stats.colony_population = int(pop)

    stats.recompute()
    return stats


def _resolve_webhook(config: OpenCloudConfig) -> Optional[str]:
    return (
        os.getenv("PSA_BOT_WEBHOOK_URL")
        or os.getenv("PSA_BOT_DISCORD_WEBHOOK_URL")
        or config.discord_webhook_url
    )


class SpeciesGradingController:
    def __init__(self, config: Optional[OpenCloudConfig] = None):
        self.config = config or load_config()
        self.client = OpenCloudClient(self.config)

    def collect(self) -> List[SpeciesStats]:
        if not self.config.has_credentials:
            logger.info("No Open Cloud credentials; using synthetic species wanted data")
            return _synthetic_species()

        keys = self.client.list_datastore_keys(SPECIES_STORE, prefix=KEY_PREFIX, limit=200)
        if not keys:
            keys = self.client.list_datastore_keys(SPECIES_STORE, prefix="", limit=200)

        rows: List[SpeciesStats] = []
        for key in keys:
            if key in (LEADERBOARD_KEY, DISCORD_META_KEY):
                continue
            species_id = key[len(KEY_PREFIX) :] if key.startswith(KEY_PREFIX) else key
            try:
                value = self.client.get_datastore_entry(SPECIES_STORE, key)
            except Exception as exc:
                logger.warning("Skip species key %s: %s", key, exc)
                continue
            decision = self.client.get_decision("species-pulse", species_id)
            rows.append(_from_entry(species_id, value, decision=decision))

        if not rows:
            logger.info("SpeciesWanted store empty; synthetic dry-run sample")
            return _synthetic_species()
        return rows

    def _load_discord_message_id(self) -> Optional[str]:
        if not self.config.has_credentials:
            return os.getenv("DISCORD_BOARD_MESSAGE_ID")
        try:
            meta = self.client.get_datastore_entry(SPECIES_STORE, DISCORD_META_KEY)
            if isinstance(meta, dict):
                mid = meta.get("leaderboard_message_id")
                return str(mid) if mid else None
        except Exception as exc:
            logger.info("No discord board meta yet: %s", exc)
        return os.getenv("DISCORD_BOARD_MESSAGE_ID")

    def _save_discord_message_id(self, message_id: str) -> None:
        if not self.config.has_credentials:
            return
        try:
            self.client.set_datastore_entry(
                SPECIES_STORE,
                DISCORD_META_KEY,
                {
                    "leaderboard_message_id": message_id,
                    "updated_at": datetime.now(timezone.utc).isoformat(),
                },
            )
        except Exception as exc:
            logger.warning("Could not persist discord message id: %s", exc)

    def run(self, top_n: int = 10) -> SpeciesWantedReport:
        rows = self.collect()
        ranked = sorted(rows, key=lambda s: (s.score, s.breed_events, s.bond_events), reverse=True)
        top = ranked[: max(1, top_n)]

        shifts = [
            asdict(s)
            for s in ranked
            if s.previous_grade != s.grade or s.previous_temperament_label != s.temperament_label
        ]
        drifted = [s["species_id"] for s in shifts]

        mode = "live" if self.config.has_credentials else "dry-run"
        report = SpeciesWantedReport(
            generated_at=datetime.now(timezone.utc).isoformat(),
            mode=mode,
            universe_id=self.config.universe_id,
            top_wanted=[asdict(s) for s in top],
            graded_count=len(rows),
            drifted=drifted,
            grade_shifts=shifts,
        )

        if mode == "live":
            try:
                self._persist(report, ranked)
                report.applied_live = True
                report.notes.append(f"Wrote {len(ranked)} species dual-axis PSA grades + leaderboard to {SPECIES_STORE}")
            except Exception as exc:
                logger.warning("Live species persist failed: %s", exc)
                report.notes.append(f"live persist failed: {exc}")

        self._maybe_discord(report)
        SNAPSHOT_DIR.mkdir(parents=True, exist_ok=True)
        REPORT_PATH.write_text(report.to_json() + "\n", encoding="utf-8")
        logger.info(
            "Wrote species wanted report %s (graded=%s, top=%s, shifts=%s)",
            REPORT_PATH,
            report.graded_count,
            len(report.top_wanted),
            len(report.grade_shifts),
        )
        return report

    def _persist(self, report: SpeciesWantedReport, ranked: List[SpeciesStats]) -> None:
        for stats in ranked:
            key = f"{KEY_PREFIX}{stats.species_id}"
            payload = {
                "species_id": stats.species_id,
                "breed_events": stats.breed_events,
                "bond_events": stats.bond_events,
                "drop_hoard_days": stats.drop_hoard_days,
                "kill_events": stats.kill_events,
                "trade_events": stats.trade_events,
                "discovery_scans": stats.discovery_scans,
                "survival_kills": stats.survival_kills,
                "sport_kills": stats.sport_kills,
                "peaceful_interactions": stats.peaceful_interactions,
                "hostile_interactions": stats.hostile_interactions,
                "colony_population": stats.colony_population,
                "behavior_events": stats.behavior_events,
                "score": stats.score,
                "grade": stats.grade,
                "temperament_score": stats.temperament_score,
                "temperament_grade": stats.temperament_grade,
                "temperament_label": stats.temperament_label,
                "combined_psa": stats.combined_psa,
                "updated_at": report.generated_at,
            }
            self.client.set_datastore_entry(SPECIES_STORE, key, wrap_profile(payload))

        board = {
            "updated_at": report.generated_at,
            "top_wanted": report.top_wanted,
            "graded_count": report.graded_count,
            "drifted": report.drifted,
        }
        self.client.set_datastore_entry(SPECIES_STORE, LEADERBOARD_KEY, board)
        try:
            self.client.publish_message(MESSAGING_TOPIC, board)
        except Exception as exc:
            logger.warning("SpeciesWanted messaging publish skipped: %s", exc)

    def _maybe_discord(self, report: SpeciesWantedReport) -> None:
        url = _resolve_webhook(self.config)
        if not url:
            report.notes.append(
                "No PSA_BOT_WEBHOOK_URL set — create one channel webhook and add that secret to kick this off"
            )
            report.discord_posted = False
            return

        board_embed = build_leaderboard_embed(asdict(report))
        existing_id = self._load_discord_message_id()
        message_id = post_or_edit_leaderboard(url, board_embed, existing_id)
        if message_id:
            report.discord_board_message_id = message_id
            report.discord_posted = True
            self._save_discord_message_id(message_id)
            report.notes.append(
                f"Discord leaderboard {'updated' if existing_id and existing_id == message_id else 'posted'} (message `{message_id}`)"
            )
        else:
            report.notes.append("Discord leaderboard post/edit failed")

        shift_embeds = build_grade_shift_embeds(report.grade_shifts)
        if shift_embeds:
            posted = post_grade_shifts(url, shift_embeds)
            report.discord_shifts_posted = posted
            report.notes.append(f"Discord grade-shift alerts posted: {posted}")
        else:
            report.notes.append("No grade/temperament shifts this run — no shift alerts")


def run(top_n: int = 10) -> SpeciesWantedReport:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    report = SpeciesGradingController().run(top_n=top_n)
    print(report.to_json())
    return report
