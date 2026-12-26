"""
Discord presentation for Species Wanted / PSA grading.

Design (one channel, one webhook — no bot token required):

1) Sticky-style LEADERBOARD embed
   - Edited in place each run (PATCH webhook message) so the channel stays clean
   - Falls back to a new post if no stored message id / edit fails

2) GRADE SHIFT embeds
   - Posted as new messages only when a species grade letter actually changes
   - Keeps a live feed of rating movement without rewriting history

Visual language:
- Dark teal board (#1F6F5B) for the standing leaderboard
- Amber (#C9893A) for upgrades, slate (#6B7280) for downgrades
- Rank medals for top 3; monospace ids; compact habit stats
"""

from __future__ import annotations

import json
import logging
import urllib.error
import urllib.request
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional, Tuple

logger = logging.getLogger(__name__)

BOARD_COLOR = 0x1F6F5B
UPGRADE_COLOR = 0xC9893A
DOWNGRADE_COLOR = 0x6B7280

GRADE_ORDER = ["F", "D", "C", "B", "A", "S", "SS", "SSS", "SSS+"]


def _grade_rank(grade: str) -> int:
    try:
        return GRADE_ORDER.index(grade)
    except ValueError:
        return -1


def _medal(rank: int) -> str:
    if rank == 1:
        return "🥇"
    if rank == 2:
        return "🥈"
    if rank == 3:
        return "🥉"
    return f"`{rank}.`"


def build_leaderboard_embed(report: Dict[str, Any]) -> Dict[str, Any]:
    top = report.get("top_wanted") or []
    lines: List[str] = []
    for i, row in enumerate(top, start=1):
        t_label = row.get("temperament_label") or "Neutral"
        t_code = row.get("temperament_grade") or "N"
        pop = row.get("colony_population", 1)
        lines.append(
            f"{_medal(i)} **`{row['species_id']}`** · **{row['grade']}** `{row['score']}` · "
            f"_{t_label}_ (`{t_code}`)\n"
            f"  breeds `{row.get('breed_events', 0)}` · bonds `{row.get('bond_events', 0)}` · "
            f"colony `{pop}` · sport-kills `{row.get('sport_kills', 0)}`"
        )
    description = "\n\n".join(lines) if lines else "_No species graded yet._"
    if len(description) > 3900:
        description = description[:3900] + "\n…"

    stamped = report.get("generated_at") or datetime.now(timezone.utc).isoformat()
    return {
        "title": "Most Wanted Species",
        "description": description,
        "color": BOARD_COLOR,
        "author": {"name": "Raise Your Pets · Dual-Axis Species PSA"},
        "footer": {
            "text": f"{report.get('graded_count', 0)} graded · mode {report.get('mode', '?')} · board refreshes in place"
        },
        "timestamp": stamped if "T" in str(stamped) else datetime.now(timezone.utc).isoformat(),
        "fields": [
            {
                "name": "Dual-axis PSA",
                "value": (
                    "**Power Grade (`F..SSS+`)**: strength, breeding & colony power-in-numbers, bonds, and evolution. "
                    "**Temperament (`T+ Benevolent` → `M Malevolent`)**: collective weighted average of behavior-tree actions — "
                    "killing to eat stays neutral; uneaten sport kills & attacking players mark a species harmful/malevolent."
                ),
                "inline": False,
            }
        ],
    }


def build_grade_shift_embeds(
    drifts: List[Dict[str, Any]],
    *,
    limit: int = 8,
) -> List[Dict[str, Any]]:
    """One compact embed per grade-letter or temperament change."""
    embeds: List[Dict[str, Any]] = []
    for row in drifts[:limit]:
        before = row.get("previous_grade") or "?"
        after = row.get("grade") or "?"
        t_before = row.get("previous_temperament_label") or "Neutral"
        t_after = row.get("temperament_label") or "Neutral"
        upgraded = _grade_rank(after) >= _grade_rank(before)
        arrow = "↑" if upgraded else "↓"
        color = UPGRADE_COLOR if upgraded else DOWNGRADE_COLOR
        title = f"PSA shift {arrow}  `{row.get('species_id')}`"
        embeds.append(
            {
                "title": title,
                "description": (
                    f"**{before}** → **{after}**  ·  score `{row.get('previous_score', '?')}` → `{row.get('score', '?')}`\n"
                    f"Temperament: _{t_before}_ → **_{t_after}_** (`{row.get('temperament_score', 0)}`)\n"
                    f"breeds `{row.get('breed_events', 0)}` · bonds `{row.get('bond_events', 0)}` · "
                    f"colony `{row.get('colony_population', 1)}`"
                ),
                "color": color,
                "footer": {"text": "Species PSA · behavior-tree & habit driven"},
                "timestamp": datetime.now(timezone.utc).isoformat(),
            }
        )
    return embeds


def _webhook_parts(url: str) -> Tuple[str, str]:
    """Return (base_without_query, query_suffix) for PATCH message URLs."""
    if "?" in url:
        base, query = url.split("?", 1)
        return base.rstrip("/"), f"?{query}"
    return url.rstrip("/"), ""


def post_or_edit_leaderboard(
    webhook_url: str,
    embed: Dict[str, Any],
    message_id: Optional[str] = None,
) -> Optional[str]:
    """
    Edit existing board message when message_id is known; otherwise create one.
    Returns the Discord message id to persist for the next refresh.
    """
    payload = {
        "username": "Raise Your Pets",
        "embeds": [embed],
        "allowed_mentions": {"parse": []},
    }
    base, query = _webhook_parts(webhook_url)

    if message_id:
        edit_url = f"{base}/messages/{message_id}{query}"
        if _request_json("PATCH", edit_url, payload) is not None:
            return message_id
        logger.info("Board message edit failed; posting a fresh leaderboard")

    create_url = f"{base}?wait=true" if not query else f"{base}?wait=true&{query.lstrip('?')}"
    # wait=true must be first or appended correctly
    if "?" in webhook_url:
        create_url = webhook_url + ("&wait=true" if "wait=true" not in webhook_url else "")
    else:
        create_url = webhook_url + "?wait=true"

    created = _request_json("POST", create_url, payload)
    if not created:
        return None
    return str(created.get("id") or "") or None


def post_grade_shifts(webhook_url: str, embeds: List[Dict[str, Any]]) -> int:
    """Post grade-shift alerts as new messages (never edit). Returns count posted."""
    if not embeds:
        return 0
    posted = 0
    # Discord allows up to 10 embeds per message; we send 1–3 per message for readability
    chunk_size = 3
    for i in range(0, len(embeds), chunk_size):
        chunk = embeds[i : i + chunk_size]
        payload = {
            "username": "Raise Your Pets",
            "embeds": chunk,
            "allowed_mentions": {"parse": []},
        }
        if _request_json("POST", webhook_url, payload) is not None:
            posted += len(chunk)
    return posted


def _request_json(method: str, url: str, payload: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Content-Type": "application/json",
            # Cloudflare (Discord edge) rejects bare Python-urllib User-Agent with 403/1010
            "User-Agent": "DiscordBot (https://github.com/akasiper/raise-your-pets, 1.0)",
            "Accept": "application/json",
        },
        method=method,
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            raw = response.read().decode("utf-8")
            logger.info("Discord %s succeeded HTTP %s", method, response.status)
            if not raw:
                return {}
            return json.loads(raw)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")
        logger.warning("Discord %s failed HTTP %s: %s", method, exc.code, detail[:300])
        return None
    except urllib.error.URLError as exc:
        logger.warning("Discord %s failed: %s", method, exc)
        return None


def webhook_reachable(webhook_url: str) -> bool:
    """GET webhook metadata — useful for diagnosing dead/rotated URLs."""
    req = urllib.request.Request(
        webhook_url,
        headers={
            "User-Agent": "DiscordBot (https://github.com/akasiper/raise-your-pets, 1.0)",
            "Accept": "application/json",
        },
        method="GET",
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as response:
            ok = 200 <= response.status < 300
            if ok:
                logger.info("Discord GET succeeded HTTP %s", response.status)
            return ok
    except Exception as exc:
        logger.warning("Discord webhook GET failed: %s", exc)
        return False
