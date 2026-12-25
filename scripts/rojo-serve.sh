#!/usr/bin/env bash
# Serve the Raise Your Pets Rojo project.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root/game/output"
exec rojo serve default.project.json --port 34872
