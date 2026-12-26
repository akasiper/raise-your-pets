"""
Ops CLI for the SiperDecisions DataStore (schemas siper.decision.v1 / legacy aw.decision.v1).

Reads SiperDecisions first with fallback to legacy AWDecisions.
Metadata is the normal writer; this mirrors its writeback shape so ops can
inspect or inject a decision. Main reads the same keys via DecisionReader.luau.

  python -m agents.decisions.reader get species-pulse wolf
  python -m agents.decisions.reader set species-pulse wolf boost_spawn --ttl 3600 --param factor=1.5

Needs GLOBAL_API_KEY / ROBLOX_API_KEY + universe id env (see opencloud/config.py).
"""

from __future__ import annotations

import argparse
import json
import sys
from typing import Any, Dict, Optional

from opencloud.client import OpenCloudClient
from opencloud.config import load_config


def get_decision(topic: str, subject: str, client: Optional[OpenCloudClient] = None) -> Optional[dict]:
    client = client or OpenCloudClient(load_config())
    return client.get_decision(topic, subject)


def set_decision(
    topic: str,
    subject: str,
    decision: str,
    *,
    params: Optional[Dict[str, Any]] = None,
    ttl_seconds: Optional[int] = None,
    publish: bool = False,
    client: Optional[OpenCloudClient] = None,
) -> dict:
    client = client or OpenCloudClient(load_config())
    return client.set_decision(
        topic, subject, decision, params=params, ttl_seconds=ttl_seconds, publish=publish
    )


def _parse_params(items: list[str]) -> Dict[str, Any]:
    out: Dict[str, Any] = {}
    for item in items:
        k, _, v = item.partition("=")
        try:
            out[k] = json.loads(v)
        except ValueError:
            out[k] = v
    return out


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Read/write SiperDecisions (fallback: AWDecisions; schemas siper.decision.v1 / aw.decision.v1)"
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    g = sub.add_parser("get")
    g.add_argument("topic")
    g.add_argument("subject")

    s = sub.add_parser("set")
    s.add_argument("topic")
    s.add_argument("subject")
    s.add_argument("decision")
    s.add_argument("--ttl", type=int, default=None, help="seconds until expiresAt")
    s.add_argument("--param", action="append", default=[], help="key=value (JSON value ok)")
    s.add_argument("--publish", action="store_true", help="also publish MessagingService topic SiperDecisions")

    args = parser.parse_args(argv)
    if args.cmd == "get":
        result = get_decision(args.topic, args.subject)
        print(json.dumps(result, indent=2) if result else "null")
        return 0 if result else 1
    result = set_decision(
        args.topic,
        args.subject,
        args.decision,
        params=_parse_params(args.param),
        ttl_seconds=args.ttl,
        publish=args.publish,
    )
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
