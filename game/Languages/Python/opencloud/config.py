"""
Load Open Cloud IDs and API keys from the environment.

GitHub Actions injects:
  - secrets.ANCIENT_WORLDS_GLOBAL_API_KEY (legacy name kept) or RAISE_YOUR_PETS_GLOBAL_API_KEY
  - vars.RAISE_YOUR_PETS_UNIVERSE_ID / RAISE_YOUR_PETS_PLACE_ID

Never hardcode numeric IDs. Local runs can use the same names via `.env`.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple

from .env_ids import (
    ACTIVE_ENV_VAR,
    API_KEY_ENV,
    API_KEY_ENV_ALIASES,
    ENV_ID_VARS,
    normalize_env,
    universe_place_var_names,
)


PYTHON_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = PYTHON_ROOT.parents[2]


def _load_dotenv() -> None:
    env_path = PYTHON_ROOT / ".env"
    if not env_path.is_file():
        return
    try:
        from dotenv import load_dotenv

        load_dotenv(env_path, override=False)
    except ImportError:
        for raw in env_path.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))


def _first_env(*names: str) -> Optional[str]:
    for name in names:
        value = os.getenv(name)
        if value is not None and value.strip() != "":
            return value.strip()
    return None


def _optional_int(*names: str) -> Optional[int]:
    raw = _first_env(*names)
    if raw is None:
        return None
    try:
        return int(raw)
    except ValueError:
        return None


def resolve_active_env() -> Optional[str]:
    return normalize_env(_first_env(ACTIVE_ENV_VAR, "ANCIENT_WORLDS_ENV"))


def resolve_universe_place(env_key: Optional[str] = None) -> Tuple[Optional[int], Optional[int], Optional[str]]:
    key = env_key or resolve_active_env() or "raise_your_pets"
    u_name, p_name = universe_place_var_names(key)
    universe_id = _optional_int(
        u_name,
        "RAISE_YOUR_PETS_UNIVERSE_ID",
        "ROBLOX_UNIVERSE_ID",
        "ANCIENT_WORLDS_PROD_UNIVERSE_ID",
        "ANCIENT_WORLDS_CLOSED_DEV_UNIVERSE_ID",
    )
    place_id = _optional_int(
        p_name,
        "RAISE_YOUR_PETS_PLACE_ID",
        "ROBLOX_PLACE_ID",
        "ANCIENT_WORLDS_PROD_PLACE_ID",
        "ANCIENT_WORLDS_CLOSED_DEV_PLACE_ID",
    )
    return universe_id, place_id, key


@dataclass(frozen=True)
class OpenCloudConfig:
    api_key: Optional[str]
    universe_id: Optional[int]
    place_id: Optional[int]
    vault_id: Optional[str]
    secret_store_id: Optional[str]
    discord_webhook_url: Optional[str]
    alert_channel_id: Optional[int]
    allow_dry_run: bool
    active_env: Optional[str] = None

    @property
    def has_credentials(self) -> bool:
        return bool(self.api_key and self.universe_id)

    def require_live(self) -> None:
        missing = []
        if not self.api_key:
            missing.append(API_KEY_ENV)
        if not self.universe_id:
            missing.append("RAISE_YOUR_PETS_UNIVERSE_ID")
        if missing:
            raise RuntimeError(
                "Open Cloud live mode needs GitHub secret/vars (or matching env names): "
                + ", ".join(missing)
            )


def load_config(env_key: Optional[str] = None) -> OpenCloudConfig:
    _load_dotenv()
    dry = (_first_env("OPENCLOUD_ALLOW_DRY_RUN", "OPENCLOUD_DRY_RUN") or "true").lower()
    universe_id, place_id, active = resolve_universe_place(env_key)
    return OpenCloudConfig(
        api_key=_first_env(*API_KEY_ENV_ALIASES),
        universe_id=universe_id,
        place_id=place_id,
        vault_id=_first_env("ROBLOX_VAULT_ID", "ROBLOX_SECRET_VAULT_ID"),
        secret_store_id=_first_env("ROBLOX_SECRET_STORE_ID", "ROBLOX_VAULT_ID"),
        discord_webhook_url=_first_env(
            "PSA_BOT_DISCORD_WEBHOOK_URL",
            "DISCORD_WEBHOOK_URL",
            "DISCORD_WEBHOOK",
        ),
        alert_channel_id=_optional_int("ALERT_CHANNEL_ID"),
        allow_dry_run=dry in ("1", "true", "yes", "on"),
        active_env=active,
    )
