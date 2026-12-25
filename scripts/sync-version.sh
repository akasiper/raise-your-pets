#!/usr/bin/env bash
# Sync every version display from the repo root VERSION file.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version_file="$root/VERSION"
readme="$root/README.md"

if [ ! -f "$version_file" ]; then
  echo "sync-version: missing $version_file" >&2
  exit 1
fi

version="$(tr -d '[:space:]' < "$version_file")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]\.[0-9]$ ]]; then
  echo "sync-version: VERSION must look like 0.1.0, got '$version'" >&2
  exit 1
fi

if [ -f "$readme" ]; then
  python3 - "$readme" "$version" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
version = sys.argv[2]
raw = path.read_bytes()
newline = "\r\n" if b"\r\n" in raw else "\n"
text = raw.decode("utf-8").replace("\r\n", "\n")
updated, n = re.subn(r"(?m)^Version: .*$", f"Version: {version}", text, count=1)
if n != 1:
    raise SystemExit("sync-version: README.md is missing a 'Version: x.y.z' line")
path.write_bytes(updated.replace("\n", newline).encode("utf-8"))
PY
fi

write_version_module() {
  local dest="$1"
  local header="$2"
  mkdir -p "$(dirname "$dest")"
  if [ -n "$header" ]; then
    cat > "$dest" <<EOF
-- Compiled from Luau: ReplicatedStorage/Shared/Version.luau
-- Pass-through Luau -> Luau compiler (source files are copied/normalized, not replaced with stubs)

-- Generated from the repo root VERSION file. Metadata only; never branch on this value.
return "$version"
EOF
  else
    cat > "$dest" <<EOF
-- Generated from the repo root VERSION file. Metadata only; never branch on this value.
return "$version"
EOF
  fi
}

src_mod="$root/game/Languages/Luau/code/ReplicatedStorage/Shared/Version.luau"
out_mod="$root/game/output/ReplicatedStorage/Shared/Version.luau"
if [ -d "$root/game/Languages/Luau/code/ReplicatedStorage/Shared" ]; then
  write_version_module "$src_mod" ""
  write_version_module "$out_mod" "header"
fi

echo "sync-version: $version"
