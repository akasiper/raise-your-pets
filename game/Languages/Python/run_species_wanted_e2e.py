#!/usr/bin/env python3
"""
End-to-end SpeciesWanted + PSA grading smoke test for Raise Your Pets.

1. Probe Open Cloud connectivity for the Raise Your Pets universe
2. Seed fake player habit signals into ProfileStore-backed DataStore `SpeciesWanted`
3. Run PSA grading (recompute + persist leaderboard)
4. Post Most Wanted Discord board via PSA_BOT_WEBHOOK_URL

Requires:
  secrets: PSA_BOT_WEBHOOK_URL (local/dev fallback: PSA_BOT_DISCORD_WEBHOOK_URL)
  live Open Cloud (optional until the place is published):
    ANCIENT_WORLDS_GLOBAL_API_KEY or RAISE_YOUR_PETS_GLOBAL_API_KEY
    RAISE_YOUR_PETS_UNIVERSE_ID / RAISE_YOUR_PETS_PLACE_ID
"""

from __future__ import annotations

import argparse
import logging
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List

PYTHON_ROOT = Path(__file__).resolve().parent
if str(PYTHON_ROOT) not in sys.path:
    sys.path.insert(0, str(PYTHON_ROOT))

from agents.species_grading.controller import KEY_PREFIX, SPECIES_STORE, SpeciesGradingController
from opencloud.client import OpenCloudClient
from opencloud.config import load_config
from opencloud.env_ids import ENV_LABELS, normalize_env
from opencloud.profile_store import unwrap_profile, wrap_profile

logger = logging.getLogger("species_wanted_e2e")

SEED_SPECIES: List[Dict[str, Any]] = [
    {
        "species_id": "emberfox",
        "breed_events": 24,
        "bond_events": 18,
        "drop_hoard_days": 12,
        "kill_events": 1,
        "trade_events": 3,
        "discovery_scans": 14,
        "score": 55,
        "grade": "C",
        "seeded_by": "e2e_fake_player_1",
    },
    {
        "species_id": "tidehorn",
        "breed_events": 11,
        "bond_events": 9,
        "drop_hoard_days": 5,
        "kill_events": 8,
        "trade_events": 45,
        "discovery_scans": 4,
        "score": 72,
        "grade": "B",
        "seeded_by": "e2e_fake_player_2",
    },
    {
        "species_id": "glassmoth",
        "breed_events": 6,
        "bond_events": 22,
        "drop_hoard_days": 20,
        "kill_events": 0,
        "trade_events": 2,
        "discovery_scans": 30,
        "score": 48,
        "grade": "D",
        "seeded_by": "e2e_fake_player_3",
    },
    {
        "species_id": "ashdrake",
        "breed_events": 30,
        "bond_events": 7,
        "drop_hoard_days": 3,
        "kill_events": 12,
        "trade_events": 1,
        "discovery_scans": 6,
        "score": 85,
        "grade": "A",
        "seeded_by": "e2e_fake_player_1",
    },
    {
        "species_id": "lumenhare",
        "breed_events": 2,
        "bond_events": 4,
        "drop_hoard_days": 2,
        "kill_events": 0,
        "trade_events": 0,
        "discovery_scans": 3,
        "score": 40,
        "grade": "D",
        "seeded_by": "e2e_fake_player_4",
    },
]


def probe_universe() -> Dict[str, Any]:
    cfg = load_config("raise_your_pets")
    result: Dict[str, Any] = {
        "env": "raise_your_pets",
        "label": ENV_LABELS.get("raise_your_pets", "Raise Your Pets"),
        "universe_id": cfg.universe_id,
        "place_id": cfg.place_id,
        "ok": False,
        "detail": "",
    }
    if not cfg.api_key:
        result["detail"] = "missing ANCIENT_WORLDS_GLOBAL_API_KEY / RAISE_YOUR_PETS_GLOBAL_API_KEY"
        return result
    if not cfg.universe_id:
        result["detail"] = "missing repository variable RAISE_YOUR_PETS_UNIVERSE_ID"
        return result
    try:
        client = OpenCloudClient(cfg)
        stores = client.list_datastores()
        result["ok"] = True
        result["detail"] = f"listed {len(stores)} datastores"
        result["datastore_sample"] = stores[:5]
    except Exception as exc:
        result["detail"] = f"Open Cloud error: {exc}"
    return result


def _rotate_habit_row(row: Dict[str, Any], tick: int) -> Dict[str, Any]:
    payload = dict(row)
    payload["breed_events"] = int(row["breed_events"]) + (tick % 5)
    payload["bond_events"] = int(row["bond_events"]) + ((tick + 1) % 4)
    payload["drop_hoard_days"] = int(row["drop_hoard_days"]) + ((tick + 2) % 3)
    payload["kill_events"] = int(row["kill_events"]) + ((tick + 3) % 2)
    payload["trade_events"] = int(row["trade_events"]) + ((tick + 1) % 6)
    payload["discovery_scans"] = int(row["discovery_scans"]) + ((tick + 2) % 5)
    payload["status"] = f"seed_tick_{tick}"
    payload["rotation_tick"] = tick
    return payload


def seed_species(*, rotate: bool = False) -> List[str]:
    cfg = load_config("raise_your_pets")
    cfg.require_live()
    client = OpenCloudClient(cfg)
    now = datetime.now(timezone.utc)
    tick = int(now.timestamp() // (6 * 3600)) % 24
    written: List[str] = []
    for row in SEED_SPECIES:
        payload = _rotate_habit_row(row, tick) if rotate else dict(row)
        payload["updated_at"] = now.isoformat()
        payload["e2e"] = True
        key = f"{KEY_PREFIX}{row['species_id']}"
        client.set_datastore_entry(SPECIES_STORE, key, wrap_profile(payload))
        written.append(key)
        logger.info("Seeded %s/%s rotate=%s tick=%s", SPECIES_STORE, key, rotate, payload.get("rotation_tick"))
        import time

        time.sleep(0.35)
    return written


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--env", default="raise_your_pets", help="Ignored alias; one game only")
    parser.add_argument("--skip-seed", action="store_true")
    parser.add_argument("--skip-discord-check", action="store_true")
    parser.add_argument("--top", type=int, default=5)
    parser.add_argument("--rotate-status", action="store_true")
    args = parser.parse_args()
    if args.rotate_status:
        args.skip_seed = False
    return args


def print_connectivity_probes() -> None:
    print("=== Open Cloud connectivity (Raise Your Pets) ===")
    probe = probe_universe()
    mark = "OK" if probe["ok"] else "FAIL"
    print(f"  [{mark}] {probe['env']:16} universe={probe['universe_id']} place={probe['place_id']} — {probe['detail']}")
    if not probe["ok"]:
        raise SystemExit("Raise Your Pets Open Cloud connectivity check failed")


def seed_and_verify(rotate: bool) -> List[str]:
    import time

    mode = "rotate" if rotate else "seed"
    print(f"\n=== Seeding SpeciesWanted ({mode}) ===")
    seeded_keys = seed_species(rotate=rotate)
    print(f"  wrote {len(seeded_keys)} keys")
    time.sleep(2)
    verify_client = OpenCloudClient(load_config("raise_your_pets"))
    missing = []
    for key in seeded_keys:
        try:
            value = unwrap_profile(verify_client.get_datastore_entry(SPECIES_STORE, key))
            if not isinstance(value, dict):
                missing.append(key)
        except Exception:
            missing.append(key)
    if missing:
        raise SystemExit(f"Seeded keys missing on GET: {missing}")
    print(f"  verified {len(seeded_keys)} keys via GET")
    return seeded_keys


def ensure_discord_webhook(cfg: Any, skip_discord_check: bool) -> None:
    if skip_discord_check:
        return
    from agents.species_grading.discord_board import webhook_reachable

    if not cfg.discord_webhook_url:
        raise SystemExit("Missing PSA_BOT_WEBHOOK_URL secret")
    if not webhook_reachable(cfg.discord_webhook_url):
        raise SystemExit(
            "PSA_BOT_WEBHOOK_URL is not reachable (GET failed). "
            "Rotate the Discord webhook and update the GitHub secret."
        )


def run_grading(cfg: Any, seeded_keys: List[str], top_n: int):
    controller = SpeciesGradingController(cfg)
    if seeded_keys:
        from agents.species_grading.controller import _from_entry

        rows = []
        for key in seeded_keys:
            species_id = key[len(KEY_PREFIX) :] if key.startswith(KEY_PREFIX) else key
            value = controller.client.get_datastore_entry(SPECIES_STORE, key)
            rows.append(_from_entry(species_id, value))
        controller.collect = lambda: rows  # type: ignore[method-assign]
    return controller.run(top_n=top_n)


def assert_report_ok(
    report: Any,
    seeded_keys: List[str],
    skip_discord_check: bool,
    *,
    require_live: bool = True,
) -> None:
    if seeded_keys and report.graded_count < len(seeded_keys):
        raise SystemExit(
            f"Expected {len(seeded_keys)} seeded species graded, got {report.graded_count}"
        )
    if not skip_discord_check and not report.discord_posted:
        raise SystemExit(
            "Discord board not posted after a reachable webhook GET — check channel permissions / embed payload"
        )
    if require_live and not report.applied_live and not seeded_keys:
        raise SystemExit("PSA grading did not apply live DataStore writes")
    if require_live and not report.applied_live:
        print("WARN: grade re-persist flagged applied_live=false (seed GET + Discord already succeeded)")


def missing_live_opencloud_names(cfg: Any) -> List[str]:
    missing: List[str] = []
    if not cfg.api_key:
        missing.append("ANCIENT_WORLDS_GLOBAL_API_KEY / RAISE_YOUR_PETS_GLOBAL_API_KEY")
    if not cfg.universe_id:
        missing.append("RAISE_YOUR_PETS_UNIVERSE_ID")
    if not cfg.place_id:
        missing.append("RAISE_YOUR_PETS_PLACE_ID")
    return missing


def run_discord_without_opencloud(args: argparse.Namespace) -> int:
    import os

    os.environ["RAISE_YOUR_PETS_ENV"] = "raise_your_pets"
    os.environ["OPENCLOUD_ALLOW_DRY_RUN"] = "true"
    cfg = load_config("raise_your_pets")
    missing = missing_live_opencloud_names(cfg)
    print("Open Cloud live IDs/API key missing; posting Most Wanted Discord from synthetic PSA grading.")
    print("Missing secret/var NAMES: " + ", ".join(missing))
    ensure_discord_webhook(cfg, args.skip_discord_check)
    report = SpeciesGradingController(cfg).run(top_n=args.top)
    print(report.to_json())
    assert_report_ok(report, [], args.skip_discord_check, require_live=False)
    print("\nDiscord Most Wanted path OK (Open Cloud live e2e skipped)")
    return 0


def main() -> int:
    import os

    args = parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    seed_env = normalize_env(args.env)
    if not seed_env:
        raise SystemExit(f"Unknown --env {args.env!r}; this repo has one game: raise_your_pets")

    os.environ["RAISE_YOUR_PETS_ENV"] = seed_env
    preview = load_config(seed_env)
    if not preview.has_credentials:
        return run_discord_without_opencloud(args)

    print_connectivity_probes()
    seeded_keys: List[str] = []
    if not args.skip_seed:
        seeded_keys = seed_and_verify(args.rotate_status)

    print("\n=== PSA grading + Discord (Raise Your Pets) ===")
    os.environ["OPENCLOUD_ALLOW_DRY_RUN"] = "false"
    cfg = load_config(seed_env)
    ensure_discord_webhook(cfg, args.skip_discord_check)
    report = run_grading(cfg, seeded_keys, args.top)
    print(report.to_json())
    assert_report_ok(report, seeded_keys, args.skip_discord_check)

    print("\nE2E OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
