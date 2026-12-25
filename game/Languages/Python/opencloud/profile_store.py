"""ProfileStore document helpers for Open Cloud DataStore payloads.

In-experience permanent storage uses ProfileStore. Open Cloud still reads and
writes the underlying DataStore keys. Seed / grade paths unwrap `Data` when
the value is a ProfileStore document, and wrap writes so Studio sessions load.
"""

from __future__ import annotations

import time
from typing import Any, Dict


def is_profile_document(value: Any) -> bool:
    return isinstance(value, dict) and isinstance(value.get("Data"), dict) and "MetaData" in value


def unwrap_profile(value: Any) -> Any:
    if is_profile_document(value):
        return value["Data"]
    return value


def wrap_profile(data: Dict[str, Any]) -> Dict[str, Any]:
    now = int(time.time())
    return {
        "Data": data,
        "MetaData": {
            "ProfileCreateTime": now,
            "SessionLoadCount": 0,
            "ActiveSession": None,
            "ForceLoadSession": None,
            "MetaTags": {},
        },
        "RobloxMetaData": {},
        "UserIds": [],
        "GlobalUpdates": {"update_index": 0, "updates": []},
    }
