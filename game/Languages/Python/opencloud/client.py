"""
Thin Open Cloud client used by the economy data bridge and market AI.

Uses rblx-open-cloud when installed, and the public REST APIs (universe,
datastores, secrets/vault) as a fallback. Python is an integration here,
not a compiler.
"""

from __future__ import annotations

import json
import logging
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from typing import Any, Dict, Iterable, List, Optional

from .config import OpenCloudConfig

logger = logging.getLogger(__name__)

OPEN_CLOUD_BASE = "https://apis.roblox.com"


@dataclass
class OpenCloudPing:
    ok: bool
    mode: str
    detail: str
    universe_id: Optional[int] = None
    vault_id: Optional[str] = None
    datastore_names: List[str] = field(default_factory=list)


class OpenCloudClient:
    def __init__(self, config: OpenCloudConfig):
        self.config = config
        self._experience = None
        if config.has_credentials:
            self._experience = self._try_sdk_experience()

    @property
    def experience(self):
        return self._experience

    def _headers(self) -> Dict[str, str]:
        headers = {"Accept": "application/json"}
        if self.config.api_key:
            headers["x-api-key"] = self.config.api_key
        return headers

    def _try_sdk_experience(self):
        try:
            import rblxopencloud
        except ImportError:
            logger.info("rblx-open-cloud not installed; using REST only")
            return None
        try:
            return rblxopencloud.Experience(self.config.universe_id, api_key=self.config.api_key)
        except Exception as exc:
            logger.warning("Could not construct rblxopencloud.Experience: %s", exc)
            return None

    def request_json(
        self,
        method: str,
        url: str,
        body: Optional[dict] = None,
        timeout: int = 30,
    ) -> Any:
        data = None
        headers = self._headers()
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as response:
                raw = response.read().decode("utf-8")
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"Open Cloud HTTP {exc.code} for {url}: {detail[:500]}") from exc

    def ping(self) -> OpenCloudPing:
        if not self.config.has_credentials:
            return OpenCloudPing(
                ok=True,
                mode="dry-run",
                detail="No Open Cloud API key / universe id; dry-run probe only",
                universe_id=self.config.universe_id,
                vault_id=self.config.vault_id,
            )

        stores = self.list_datastores()
        vault_ok = None
        if self.config.vault_id or self.config.secret_store_id:
            try:
                vault_ok = self.list_vault_secrets()
            except Exception as exc:
                logger.warning("Vault/secrets store lookup failed: %s", exc)
                vault_ok = []

        return OpenCloudPing(
            ok=True,
            mode="live",
            detail="Authenticated Open Cloud client is live",
            universe_id=self.config.universe_id,
            vault_id=self.config.vault_id or self.config.secret_store_id,
            datastore_names=stores,
        )

    def list_datastores(self) -> List[str]:
        if not self.config.universe_id:
            return []
        if self._experience is not None:
            try:
                listed = []
                for store in self._experience.list_data_stores():
                    name = getattr(store, "name", None) or getattr(store, "id", None) or str(store)
                    listed.append(str(name))
                if listed:
                    return listed
            except Exception as exc:
                logger.info("SDK list_data_stores failed, using REST: %s", exc)

        url = (
            f"{OPEN_CLOUD_BASE}/datastores/v1/universes/{self.config.universe_id}/standard-datastores"
        )
        payload = self.request_json("GET", url)
        datastores = payload.get("datastores") or payload.get("dataStores") or []
        names = []
        for entry in datastores:
            if isinstance(entry, dict):
                names.append(str(entry.get("name") or entry.get("id") or entry))
            else:
                names.append(str(entry))
        return names

    def list_vault_secrets(self) -> List[str]:
        """List secret names from the Roblox secrets store / vault (IDs never returned)."""
        store_id = self.config.secret_store_id or self.config.vault_id
        if not self.config.universe_id or not store_id:
            return []
        encoded = urllib.parse.quote(str(store_id), safe="")
        url = (
            f"{OPEN_CLOUD_BASE}/cloud/v2/universes/{self.config.universe_id}"
            f"/secret-stores/{encoded}/secrets"
        )
        payload = self.request_json("GET", url)
        secrets = payload.get("secrets") or payload.get("secretSecrets") or []
        names = []
        for entry in secrets:
            if isinstance(entry, dict):
                names.append(str(entry.get("id") or entry.get("name") or entry))
            else:
                names.append(str(entry))
        return names

    def list_datastore_keys(self, store_name: str, prefix: str = "", limit: int = 100) -> List[str]:
        if self._experience is not None:
            try:
                store = self._experience.get_data_store(store_name)
                keys = []
                for entry in store.list_keys(prefix=prefix or None):
                    key = getattr(entry, "key", None) or getattr(entry, "id", None) or str(entry)
                    keys.append(str(key))
                    if len(keys) >= limit:
                        break
                return keys
            except Exception as exc:
                logger.info("SDK list_keys failed, using REST: %s", exc)

        out: List[str] = []
        cursor: Optional[str] = None
        while len(out) < limit:
            page_limit = min(100, limit - len(out))
            query: Dict[str, str] = {"limit": str(page_limit)}
            if prefix:
                query["prefix"] = prefix
            if cursor:
                query["cursor"] = cursor
            params = urllib.parse.urlencode(query)
            url = (
                f"{OPEN_CLOUD_BASE}/datastores/v1/universes/{self.config.universe_id}"
                f"/standard-datastores/datastore/entries?datastoreName="
                f"{urllib.parse.quote(store_name)}&{params}"
            )
            payload = self.request_json("GET", url)
            page = payload.get("keys") or payload.get("entries") or []
            if not page:
                break
            for entry in page:
                if isinstance(entry, dict):
                    out.append(str(entry.get("key") or entry.get("id") or entry))
                else:
                    out.append(str(entry))
                if len(out) >= limit:
                    break
            cursor = payload.get("nextPageCursor") or payload.get("nextPageToken")
            if not cursor:
                break
        return out[:limit]

    def get_datastore_entry(self, store_name: str, key: str) -> Any:
        if self._experience is not None:
            try:
                store = self._experience.get_data_store(store_name)
                value = store.get(key)
                if isinstance(value, tuple):
                    return value[0]
                return value
            except Exception as exc:
                logger.info("SDK get failed, using REST: %s", exc)

        url = (
            f"{OPEN_CLOUD_BASE}/datastores/v1/universes/{self.config.universe_id}"
            f"/standard-datastores/datastore/entries/entry?datastoreName="
            f"{urllib.parse.quote(store_name)}&entryKey={urllib.parse.quote(key)}"
        )
        return self.request_json("GET", url)

    def set_datastore_entry(self, store_name: str, key: str, value: Any, *, attempts: int = 5) -> None:
        """Write a DataStore entry via Open Cloud (SDK preferred, REST fallback)."""
        import time

        if self._experience is not None:
            try:
                store = self._experience.get_data_store(store_name)
                setter = getattr(store, "set", None) or getattr(store, "set_entry", None)
                if setter:
                    setter(key, value)
                    return
            except Exception as exc:
                logger.info("SDK set failed, using REST: %s", exc)

        if not self.config.universe_id:
            raise RuntimeError("GAME_UNIVERSE_ID_1 required to write DataStore entries")

        url = (
            f"{OPEN_CLOUD_BASE}/datastores/v1/universes/{self.config.universe_id}"
            f"/standard-datastores/datastore/entries/entry?datastoreName="
            f"{urllib.parse.quote(store_name)}&entryKey={urllib.parse.quote(key)}"
        )
        body = value if isinstance(value, dict) else {"value": value}
        last_exc: Optional[Exception] = None
        for attempt in range(1, max(1, attempts) + 1):
            try:
                self.request_json("POST", url, body=body)
                return
            except Exception as exc:
                last_exc = exc
                # Roblox occasionally returns INTERNAL/500 under burst writes
                if attempt >= attempts:
                    break
                delay = min(8.0, 0.4 * (2 ** (attempt - 1)))
                logger.warning("DataStore set %s/%s attempt %s failed (%s); retry in %.1fs", store_name, key, attempt, exc, delay)
                time.sleep(delay)
        assert last_exc is not None
        raise last_exc

    # ------------------------------------------------------------------
    # SiperDecisions (schemas siper.decision.v1 / legacy aw.decision.v1):
    # Metadata -> Main decisions. Reads SiperDecisions first with fallback to AWDecisions.
    # ------------------------------------------------------------------
    DECISIONS_STORE = "SiperDecisions"
    LEGACY_DECISIONS_STORE = "AWDecisions"
    DECISIONS_TOPIC = "SiperDecisions"
    DECISION_SCHEMA = "siper.decision.v1"
    VALID_DECISION_SCHEMAS = frozenset({"siper.decision.v1", "aw.decision.v1"})

    @staticmethod
    def decision_key(topic: str, species_or_class: str) -> str:
        """`decision_{topic}_{speciesOrClass}` (lowercased; non [a-z0-9-_] -> `_`)."""
        import re

        def clean(part: str) -> str:
            return re.sub(r"[^a-z0-9\-_]", "_", str(part).lower())

        return f"decision_{clean(topic)}_{clean(species_or_class)}"

    def build_decision(
        self,
        topic: str,
        species_or_class: str,
        decision: str,
        *,
        params: Optional[dict] = None,
        ttl_seconds: Optional[int] = None,
        event_id: Optional[str] = None,
    ) -> dict:
        import time

        now = int(time.time())
        payload: Dict[str, Any] = {
            "schema": self.DECISION_SCHEMA,
            "key": self.decision_key(topic, species_or_class),
            "topic": topic,
            "subject": species_or_class,
            "decision": decision,
            "params": params or {},
            "issuedAt": now,
        }
        if ttl_seconds:
            payload["expiresAt"] = now + int(ttl_seconds)
        if event_id:
            payload["eventId"] = event_id
        return payload

    def set_decision(
        self,
        topic: str,
        species_or_class: str,
        decision: str,
        *,
        params: Optional[dict] = None,
        ttl_seconds: Optional[int] = None,
        event_id: Optional[str] = None,
        publish: bool = False,
    ) -> dict:
        """Write a siper.decision.v1 entry to the SiperDecisions DataStore (ops / mirrors Metadata writeback).

        With publish=True also notifies running servers via MessagingService topic SiperDecisions.
        """
        payload = self.build_decision(
            topic, species_or_class, decision, params=params, ttl_seconds=ttl_seconds, event_id=event_id
        )
        self.set_datastore_entry(self.DECISIONS_STORE, payload["key"], payload)
        if publish:
            self.publish_message(self.DECISIONS_TOPIC, payload)
        return payload

    def get_decision(self, topic: str, species_or_class: str) -> Optional[dict]:
        """Read one decision (SiperDecisions primary, AWDecisions legacy fallback); returns None when missing, malformed or expired."""
        import time

        key = self.decision_key(topic, species_or_class)
        value: Optional[dict] = None
        for store_name in (self.DECISIONS_STORE, self.LEGACY_DECISIONS_STORE):
            try:
                candidate = self.get_datastore_entry(store_name, key)
            except Exception as exc:
                logger.info("get_decision %s/%s: %s", store_name, key, exc)
                continue
            if isinstance(candidate, dict) and candidate:
                value = candidate
                break
        if not isinstance(value, dict):
            return None
        schema = value.get("schema")
        if schema is not None and schema not in self.VALID_DECISION_SCHEMAS:
            return None
        expires = value.get("expiresAt")
        if isinstance(expires, (int, float)) and expires > 0 and time.time() >= expires:
            return None
        return value

    def publish_message(self, topic: str, payload: dict) -> None:
        if not self.config.universe_id:
            return
        url = f"{OPEN_CLOUD_BASE}/messaging-service/v1/universes/{self.config.universe_id}/topics/{urllib.parse.quote(topic)}"
        self.request_json("POST", url, body={"message": json.dumps(payload)})

    def fetch_market_records(self, store_name: str = "MarketTransactions", limit: int = 200) -> Iterable[dict]:
        keys = self.list_datastore_keys(store_name, prefix="tx_", limit=limit)
        if not keys:
            keys = self.list_datastore_keys(store_name, prefix="", limit=limit)
        for key in keys:
            try:
                value = self.get_datastore_entry(store_name, key)
            except Exception as exc:
                logger.warning("Skip datastore key %s: %s", key, exc)
                continue
            if isinstance(value, dict):
                yield value
            elif isinstance(value, list):
                for item in value:
                    if isinstance(item, dict):
                        yield item
