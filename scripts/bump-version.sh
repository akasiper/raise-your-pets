#!/usr/bin/env bash
# Increment the repo version by one step.
# 0.8.0 -> 0.8.1 ... 0.8.9 -> 0.9.0 ... 0.9.9 -> 1.0.0
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version_file="$root/VERSION"

if [ ! -f "$version_file" ]; then
  echo "bump-version: missing $version_file" >&2
  exit 1
fi

current="$(tr -d '[:space:]' < "$version_file")"
if [[ ! "$current" =~ ^([0-9]+)\.([0-9])\.([0-9])$ ]]; then
  echo "bump-version: VERSION must look like 0.8.0, got '$current'" >&2
  exit 1
fi

major="${BASH_REMATCH[1]}"
minor="${BASH_REMATCH[2]}"
patch="${BASH_REMATCH[3]}"

patch=$((patch + 1))
if [ "$patch" -gt 9 ]; then
  patch=0
  minor=$((minor + 1))
fi
if [ "$minor" -gt 9 ]; then
  minor=0
  major=$((major + 1))
fi

next="${major}.${minor}.${patch}"
printf '%s\n' "$next" > "$version_file"
bash "$root/scripts/sync-version.sh"
echo "bump-version: $current -> $next"
