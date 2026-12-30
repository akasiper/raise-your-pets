#!/usr/bin/env bash
# Lens Renderer boundary guard: Main's Luau only renders. All computation (terrain, marching
# cubes, physics, movement, ship, particles, mesh / prop geometry) lives in Lumina (Rust / C++)
# and arrives through the Lens stream protocol
# (siper-studios-lumina-engine WebAssembly/Rust/docs/lens-stream-protocol.md).
#
# One exception: Shared/LensPredict may hold movement code, and move vertices of Lumina's meshes
# under a terraform, to guess the next state while Lumina's answer travels. Lumina's state always
# replaces the guess, so that folder must stay pure arithmetic: it can not send, store or create
# anything.
#
# Fails when
#   1. LensRenderer contains a module outside the render allowlist,
#   2. any Luau outside LensPredict contains simulation / meshing / noise symbols,
#   3. LensRenderer requires a non-render module,
#   4. LensPredict contains a module outside its allowlist, requires anything but its own
#      modules, or touches a service, remote, instance or attribute,
#   5. anything but the prediction hosts requires LensPredict, or a host reaches past its
#      Predictor / Field entry points into the movement step.
# Usage: scripts/check-lens-renderer-boundary.sh [repo root]
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
RENDER_ALLOW="init Comic ComicFx PlanetDraw PlanetBands StreamWorld"
DIRS=(
  "game/Languages/Luau/code/ReplicatedStorage/Shared/LensRenderer"
  "game/output/ReplicatedStorage/Shared/LensRenderer"
)
PREDICT_DIRS=(
  "game/Languages/Luau/code/ReplicatedStorage/Shared/LensPredict"
  "game/output/ReplicatedStorage/Shared/LensPredict"
)
PREDICT_ALLOW="Dent Field Ground Motion Ring View Predictor"
# The only files that may use the predictor: the client stream, the relay and its peer store.
PREDICT_HOSTS="LensStream/Client.luau LensStream/Prediction.luau LensStream/Peers.luau Services/LensStreamRelay.service.server.luau"
PREDICT_EFFECTS='GetService|HttpService|FireServer|FireClient|FireAllClients|InvokeServer|InvokeClient|RemoteEvent|DataStore|MemoryStore|Instance\.new|SetAttribute|_G\b|shared\.|workspace|task\.|RequestAsync'
# Every Luau tree the game runs (tests and vendored packages aside).
GAME_DIRS=("game/Languages/Luau/code" "game/output")
# Computation that must not exist in Luau outside LensPredict: noise fields, marching cubes tables, gravity /
# escape / flight physics, sim stepping, particle simulation.
FORBIDDEN='math\.noise|MarchingCubes|marchCube|triTable|edgeTable|PlanetWorld|gravityAt|escapeSpeed|surfaceGravity|surface_gravity|applyGravity|integrateVelocity|pushOutOfSolid|findSupportBelow|solidNormal|rawDensity|meshChunk|self\.world:terraform\(|Planet\.terraform\(|Particles\.step|World\.step|function [A-Za-z_.:]*step\(|Motion\.step|detachAt|escapeGate|advanceUp|stepRoll|stepShip|stepOnFoot|stepBall|deckSupport|deckCeiling|supportBelow|crustDensity|surfaceHeight'
FORBIDDEN_REQUIRE='require\([^)]*\b(Planet|PlanetWorld|World|Ship|Units|Particles|Mesh|Math|Lens|MarchingCubes)\b[)"]'

fail=0
report() { echo "lens-boundary: $*" >&2; fail=1; }
# path:line<TAB>code for every Luau line in a directory, with `--` comments stripped.
code_lines() {
  find "$1" -type f \( -name '*.luau' -o -name '*.lua' \) -print0 | sort -z |
    xargs -0 awk '{ sub(/--.*$/, ""); if ($0 ~ /[^ \t]/) print FILENAME ":" FNR "\t" $0 }'
}

for d in "${DIRS[@]}"; do
  [ -d "$ROOT/$d" ] || continue
  while IFS= read -r -d '' f; do
    rel="${f#"$ROOT/$d/"}"
    name="${rel%.luau}"
    name="${name%.lua}"
    if [[ "$rel" == */* ]] || [[ " $RENDER_ALLOW " != *" $name "* ]]; then
      report "$d/$rel is not a render module (allowed: $RENDER_ALLOW); move the logic to Lumina"
    fi
  done < <(find "$ROOT/$d" -type f \( -name '*.luau' -o -name '*.lua' \) -print0)
  if hits=$(code_lines "$ROOT/$d" | grep -E $'\t'".*($FORBIDDEN_REQUIRE)"); then
    while IFS= read -r h; do report "non-render require: ${h#"$ROOT/"}"; done <<<"$hits"
  fi
done

for d in "${GAME_DIRS[@]}"; do
  [ -d "$ROOT/$d" ] || continue
  code=$(code_lines "$ROOT/$d" |
    grep -vE '^[^'$'\t'']*/(Shared/LensPredict|Tests|Packages|_Index|node_modules)/' || true)
  if hits=$(grep -E $'\t'".*($FORBIDDEN)" <<<"$code"); then
    while IFS= read -r h; do report "computation symbol: ${h#"$ROOT/"}"; done <<<"$hits"
  fi
  if hits=$(grep -E $'\t'".*LensPredict" <<<"$code"); then
    while IFS= read -r h; do
      file="${h%%$'\t'*}"
      file="${file%:*}"
      allowed=0
      for host in $PREDICT_HOSTS; do
        [[ "$file" == */"$host" ]] && allowed=1
      done
      [ "$allowed" -eq 1 ] || report "LensPredict used outside its hosts: ${h#"$ROOT/"}"
    done <<<"$hits"
  fi
done

for d in "${PREDICT_DIRS[@]}"; do
  [ -d "$ROOT/$d" ] || continue
  while IFS= read -r -d '' f; do
    rel="${f#"$ROOT/$d/"}"
    name="${rel%.luau}"
    if [[ "$rel" == */* ]] || [[ " $PREDICT_ALLOW " != *" $name "* ]]; then
      report "$d/$rel is not a predictor module (allowed: $PREDICT_ALLOW)"
    fi
  done < <(find "$ROOT/$d" -type f \( -name '*.luau' -o -name '*.lua' \) -print0)
  if hits=$(code_lines "$ROOT/$d" | grep -E $'\t'".*($PREDICT_EFFECTS)"); then
    while IFS= read -r h; do report "LensPredict must only compute: ${h#"$ROOT/"}"; done <<<"$hits"
  fi
  if hits=$(code_lines "$ROOT/$d" | grep -E 'require\(' |
    grep -vE 'require\(script\.Parent\.[A-Za-z]+\)'); then
    while IFS= read -r h; do report "LensPredict requires only itself: ${h#"$ROOT/"}"; done <<<"$hits"
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "lens-boundary: FAILED. Luau in Main renders only (LensPredict may guess movement); port the logic to Lumina and stream it." >&2
  exit 1
fi
echo "lens-boundary: ok"
