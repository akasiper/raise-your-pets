"""
Raise Your Pets Roblox environment ID names.

Place / universe IDs come from GitHub **repository variables** (`vars.*`).
Preferred names are `GAME_UNIVERSE_ID_1` / `GAME_PLACE_ID_1`, with fallbacks to
`RAISE_YOUR_PETS_UNIVERSE_ID` / `RAISE_YOUR_PETS_PLACE_ID`.
The Open Cloud API key uses GitHub **secret** `GLOBAL_API_KEY`. Fallbacks remain
for `ANCIENT_WORLDS_GLOBAL_API_KEY`, `RAISE_YOUR_PETS_GLOBAL_API_KEY`, and
`ROBLOX_API_KEY` if those env vars exist.

Do not hardcode numeric IDs in source. Resolve from environment only.
"""

from __future__ import annotations

from typing import Dict, Optional, Tuple

# One game: Raise Your Pets. GAME_*_1 is preferred; old names stay as fallbacks.
ENV_ID_VARS: Dict[str, Tuple[str, str]] = {
    "raise_your_pets": (
        "GAME_UNIVERSE_ID_1",
        "GAME_PLACE_ID_1",
    ),
}

UNIVERSE_ID_ENV_ALIASES = (
    "GAME_UNIVERSE_ID_1",
    "RAISE_YOUR_PETS_UNIVERSE_ID",
    "ROBLOX_UNIVERSE_ID",
    "ANCIENT_WORLDS_PROD_UNIVERSE_ID",
    "ANCIENT_WORLDS_CLOSED_DEV_UNIVERSE_ID",
)
PLACE_ID_ENV_ALIASES = (
    "GAME_PLACE_ID_1",
    "RAISE_YOUR_PETS_PLACE_ID",
    "ROBLOX_PLACE_ID",
    "ANCIENT_WORLDS_PROD_PLACE_ID",
    "ANCIENT_WORLDS_CLOSED_DEV_PLACE_ID",
)

ENV_LABELS: Dict[str, str] = {
    "raise_your_pets": "Raise Your Pets",
}

API_KEY_ENV = "GLOBAL_API_KEY"
API_KEY_ENV_ALIASES = (
    "GLOBAL_API_KEY",
    "ANCIENT_WORLDS_GLOBAL_API_KEY",
    "RAISE_YOUR_PETS_GLOBAL_API_KEY",
    "ROBLOX_API_KEY",
)
ACTIVE_ENV_VAR = "RAISE_YOUR_PETS_ENV"

ROJO_PROJECT = {
    "key": "raise_your_pets",
    "name": "Raise Your Pets",
    "file": "default.project.json",
    "servePort": 34872,
}


def normalize_env(name: Optional[str]) -> Optional[str]:
    if not name:
        return "raise_your_pets"
    key = name.strip().lower().replace("-", "_").replace(" ", "_")
    aliases = {
        "raise_your_pets": "raise_your_pets",
        "raiseyourpets": "raise_your_pets",
        "ryp": "raise_your_pets",
        "default": "raise_your_pets",
        "prod": "raise_your_pets",
        "production": "raise_your_pets",
        "closed_dev": "raise_your_pets",
        "open_dev": "raise_your_pets",
        "uat": "raise_your_pets",
    }
    key = aliases.get(key, key)
    return key if key in ENV_ID_VARS else None


def universe_place_var_names(env_key: str) -> Tuple[str, str]:
    if env_key not in ENV_ID_VARS:
        raise KeyError(f"Unknown Raise Your Pets env {env_key!r}; expected one of {list(ENV_ID_VARS)}")
    return ENV_ID_VARS[env_key]
