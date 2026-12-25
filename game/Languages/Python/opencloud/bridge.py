"""
Open Cloud probe for Raise Your Pets.

Lists datastores (or returns a dry-run snapshot). Species PSA grading lives in
agents.species_grading; this bridge is the connectivity / inventory step.
"""

from __future__ import annotations

import json
import logging
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import List, Optional

from .client import OpenCloudClient
from .config import OpenCloudConfig, load_config

logger = logging.getLogger(__name__)

SNAPSHOT_DIR = Path(__file__).resolve().parent.parent / "artifacts"


@dataclass
class OpenCloudSnapshot:
    generated_at: str
    mode: str
    universe_id: Optional[int]
    datastore_names: List[str] = field(default_factory=list)
    notes: List[str] = field(default_factory=list)

    def to_json(self) -> str:
        return json.dumps(asdict(self), indent=2)


def run(config: Optional[OpenCloudConfig] = None) -> OpenCloudSnapshot:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    cfg = config or load_config()
    client = OpenCloudClient(cfg)
    ping = client.ping()
    snapshot = OpenCloudSnapshot(
        generated_at=datetime.now(timezone.utc).isoformat(),
        mode=ping.mode,
        universe_id=ping.universe_id,
        datastore_names=list(ping.datastore_names),
        notes=[ping.detail],
    )
    SNAPSHOT_DIR.mkdir(parents=True, exist_ok=True)
    out = SNAPSHOT_DIR / "opencloud_snapshot.json"
    out.write_text(snapshot.to_json() + "\n", encoding="utf-8")
    logger.info("Wrote %s mode=%s stores=%s", out, snapshot.mode, len(snapshot.datastore_names))
    print(snapshot.to_json())
    return snapshot
