#!/usr/bin/env bash
# Copies the Lens Renderer from the Experiences Playground repository, unchanged.
#
#   scripts/sync-lens-renderer.sh <playground checkout> [ref]           copy, then compile
#   scripts/sync-lens-renderer.sh --check <playground checkout> [ref]   only report differences
#
# Reads the files from the commit `ref` (default: origin/develop), never from the checkout's
# working files, and writes nothing in that checkout. The copied commit is recorded in
# scripts/lens-renderer.commit.
#
# Never edit the copied files here: change them in the Playground and run this again. What differs
# between the games lives in files this script does not touch (see AGENTS.md, Lens Renderer).
set -euo pipefail
export COPYFILE_DISABLE=1

check=0
if [ "${1:-}" = "--check" ]; then
  check=1
  shift
fi
if [ $# -lt 1 ]; then
  echo "usage: scripts/sync-lens-renderer.sh [--check] <playground checkout> [ref]" >&2
  exit 2
fi
source_repo="$1"
ref="${2:-origin/develop}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

luau="game/Languages/Luau"
shared="$luau/code/ReplicatedStorage/Shared"
services="$luau/code/ServerScriptService/Services"
# Path in the Playground -> path here. Folders are copied whole, so files that are added or removed
# there are added or removed here. The Playground writes some modules in TypeScript; this repository
# takes their compiled Luau and the roblox-ts runtime they need.
files=(
  "$shared/LensPredict|$shared/LensPredict"
  "$shared/LensStream|$shared/LensStream"
  "$shared/LensRenderer|$shared/LensRenderer"
  "$shared/LensHud|$shared/LensHud"
  "$shared/Codec/LuminaFrameDecoder|$shared/Codec/LuminaFrameDecoder"
  "$services/LensStreamRelay.service.server.luau|$services/LensStreamRelay.service.server.luau"
  "$services/PlanetSeed.service.server.luau|$services/PlanetSeed.service.server.luau"
  "game/output/ReplicatedStorage/Shared/Libs/LogChannels.luau|$shared/Libs/LogChannels.luau"
  "game/output/ReplicatedStorage/Shared/Network/RealtimeUdpTransport.luau|$shared/Network/RealtimeUdpTransport.luau"
  "game/output/Workspace/UI/EditableImages/LensSurface.luau|$luau/code/Workspace/UI/EditableImages/LensSurface.luau"
  "game/output/Workspace/UI/EditableImages/LensViewport.luau|$luau/code/Workspace/UI/EditableImages/LensViewport.luau"
  "game/Languages/TypeScript/include/RuntimeLib.lua|$luau/code/ReplicatedStorage/rbxts_include/RuntimeLib.lua"
  "game/Languages/TypeScript/include/Promise.lua|$luau/code/ReplicatedStorage/rbxts_include/Promise.lua"
  "$luau/tests/lens|$luau/tests/lens"
  "$luau/tests/lfc|$luau/tests/lfc"
  "scripts/check-lens-renderer-boundary.sh|scripts/check-lens-renderer-boundary.sh"
)

commit="$(git -C "$source_repo" rev-parse --verify "$ref^{commit}")"
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
git -C "$source_repo" archive "$commit" "${files[@]%%|*}" | tar -x -C "$staging"

drift=0
for pair in "${files[@]}"; do
  from="$staging/${pair%%|*}"
  to="$root/${pair##*|}"
  if [ "$check" -eq 1 ]; then
    diff -rq -x '._*' -x '.DS_Store' "$from" "$to" || drift=1
  else
    rm -rf "$to"
    mkdir -p "$(dirname "$to")"
    cp -R "$from" "$to"
  fi
done

if [ "$check" -eq 1 ]; then
  [ "$drift" -eq 0 ] || { echo "sync-lens-renderer: differs from $commit" >&2; exit 1; }
  echo "sync-lens-renderer: identical to $commit"
  exit 0
fi

echo "$commit" > "$root/scripts/lens-renderer.commit"
bash "$root/$luau/compile.sh"
echo "sync-lens-renderer: copied $commit"
