#!/usr/bin/env python3
"""
One-off backfill script: copy unexpired `decision_*` entries from legacy
`AWDecisions` DataStore into `SiperDecisions` via Roblox Open Cloud.

Usage:
  python3 scripts/backfill_siper_decisions.py --dry-run
  python3 scripts/backfill_siper_decisions.py [--env raise_your_pets] [--universe-id <id>] [--limit 500] [--overwrite]

Credentials come from environment variables (`GLOBAL_API_KEY` / `ROBLOX_API_KEY` +
universe ID env vars loaded by `opencloud/config.py`). Never prints secret values.
"""

from __future__ import annotations

import argparse
import json
import logging
import sys
import time
from dataclasses import replace
from pathlib import Path
from typing import Any, Dict, Optional

REPO_ROOT = Path(__file__).resolve().parent.parent
PYTHON_ROOT = REPO_ROOT / "game" / "Languages" / "Python"
if str(PYTHON_ROOT) not in sys.path:
    sys.path.insert(0, str(PYTHON_ROOT))

from opencloud.client import OpenCloudClient  # noqa: E402
from opencloud.config import load_config  # noqa: E402

logger = logging.getLogger("backfill_siper_decisions")


def _is_expired(entry: Dict[str, Any], now: float) -> bool:
    expires_at = entry.get("expiresAt")
    return isinstance(expires_at, (int, float)) and expires_at > 0 and now >= expires_at


def _should_skip_existing(existing: Any, incoming: Dict[str, Any], overwrite: bool) -> bool:
    if overwrite or not isinstance(existing, dict) or not existing:
        return False
    prev_issued = existing.get("issuedAt")
    next_issued = incoming.get("issuedAt")
    if isinstance(prev_issued, (int, float)) and isinstance(next_issued, (int, float)):
        return prev_issued >= next_issued
    return True


def backfill(
    client: OpenCloudClient,
    *,
    prefix: str = "decision_",
    limit: int = 500,
    dry_run: bool = False,
    overwrite: bool = False,
) -> Dict[str, Any]:
    now = time.time()
    source_store = client.LEGACY_DECISIONS_STORE
    target_store = client.DECISIONS_STORE
    keys = client.list_datastore_keys(source_store, prefix=prefix, limit=limit)

    summary: Dict[str, Any] = {
        "source_store": source_store,
        "target_store": target_store,
        "universe_id": client.config.universe_id,
        "dry_run": dry_run,
        "scanned": len(keys),
        "copied": 0,
        "skipped_expired": 0,
        "skipped_existing": 0,
        "skipped_invalid": 0,
        "errors": 0,
        "copied_keys": [],
    }

    for key in keys:
        if not key.startswith(prefix):
            summary["skipped_invalid"] += 1
            continue
        try:
            entry = client.get_datastore_entry(source_store, key)
        except Exception as exc:
            logger.warning("Failed reading %s/%s: %s", source_store, key, exc)
            summary["errors"] += 1
            continue

        if not isinstance(entry, dict) or not entry:
            summary["skipped_invalid"] += 1
            continue

        schema = entry.get("schema")
        if schema is not None and schema not in client.VALID_DECISION_SCHEMAS:
            summary["skipped_invalid"] += 1
            continue

        if _is_expired(entry, now):
            summary["skipped_expired"] += 1
            continue

        existing: Optional[Any] = None
        if not overwrite:
            try:
                existing = client.get_datastore_entry(target_store, key)
            except Exception:
                existing = None

        if _should_skip_existing(existing, entry, overwrite):
            summary["skipped_existing"] += 1
            continue

        if dry_run:
            logger.info("[dry-run] Would copy %s -> %s/%s", key, target_store, key)
            summary["copied"] += 1
            summary["copied_keys"].append(key)
            continue

        try:
            client.set_datastore_entry(target_store, key, entry)
            logger.info("Copied %s -> %s/%s", key, target_store, key)
            summary["copied"] += 1
            summary["copied_keys"].append(key)
        except Exception as exc:
            logger.error("Failed writing %s/%s: %s", target_store, key, exc)
            summary["errors"] += 1

    return summary


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Backfill unexpired decision_* entries from AWDecisions into SiperDecisions."
    )
    parser.add_argument("--dry-run", action="store_true", help="Inspect entries without writing to SiperDecisions")
    parser.add_argument("--overwrite", action="store_true", help="Overwrite existing entries in SiperDecisions")
    parser.add_argument("--prefix", default="decision_", help="Key prefix to migrate (default: decision_)")
    parser.add_argument("--limit", type=int, default=500, help="Maximum keys to list from AWDecisions")
    parser.add_argument("--env", default=None, help="Optional experience env selector (see opencloud/config.py)")
    parser.add_argument("--universe-id", type=int, default=None, help="Override Roblox universe ID")
    args = parser.parse_args(argv)

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    cfg = load_config(env_key=args.env)
    if args.universe_id is not None:
        cfg = replace(cfg, universe_id=args.universe_id)

    cfg.require_live()
    client = OpenCloudClient(cfg)
    result = backfill(
        client,
        prefix=args.prefix,
        limit=args.limit,
        dry_run=args.dry_run,
        overwrite=args.overwrite,
    )
    print(json.dumps(result, indent=2))
    return 1 if result["errors"] > 0 else 0


if __name__ == "__main__":
    sys.exit(main())
