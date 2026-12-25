#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
echo "== Java -> Luau =="
bash "$ROOT/Java/compile.sh"
echo "== Luau -> Luau =="
bash "$ROOT/Luau/compile.sh"
echo "Merged into game/output without overwriting sibling language files."
echo "Python is Open Cloud / Discord ops and does not compile into game/output."
