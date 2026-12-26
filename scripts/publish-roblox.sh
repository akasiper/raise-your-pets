#!/usr/bin/env bash
# Strict Roblox Open Cloud Assets API publisher for Roblox place files (.rbxl / .rbxlx).
# Usage: bash scripts/publish-roblox.sh <path/to/place.rbxl>
#
# Required env:
#   GAME_PUBLISH_API_KEY (or fallback ROBLOX_API_KEY)
#   ROBLOX_PLACE_ID (numeric Place ID)
#
# Exits non-zero on ANY error, timeout, or unconfirmed publication. Never prints secrets.
set -euo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
  echo "::error::Usage: $0 <place-file.rbxl>" >&2
  exit 1
fi

FILE="$1"
if [ ! -f "$FILE" ] || [ ! -s "$FILE" ]; then
  echo "::error::Place file missing or empty: ${FILE}" >&2
  exit 1
fi

API_KEY="${GAME_PUBLISH_API_KEY:-${ROBLOX_API_KEY:-}}"
if [ -z "$API_KEY" ]; then
  echo "::error::Missing GAME_PUBLISH_API_KEY (or fallback ROBLOX_API_KEY)" >&2
  exit 1
fi

PLACE_ID="${ROBLOX_PLACE_ID:-}"
if [[ ! "$PLACE_ID" =~ ^[0-9]+$ ]]; then
  echo "::error::ROBLOX_PLACE_ID must be a numeric Place ID (got '${PLACE_ID}')" >&2
  exit 1
fi

for cmd in curl jq; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "::error::Required command not found: ${cmd}" >&2
    exit 1
  fi
done

RESP_FILE="$(mktemp)"
POLL_FILE="$(mktemp)"
trap 'rm -f "$RESP_FILE" "$POLL_FILE"' EXIT

FILE_SIZE="$(wc -c < "$FILE" | tr -d '[:space:]')"
REQUEST="$(jq -cn --argjson assetId "$PLACE_ID" '{assetId: $assetId, assetType: "Place", published: true}')"

echo "==> Publishing ${FILE} (${FILE_SIZE} bytes) to Roblox Place ${PLACE_ID} via Open Cloud Assets API..."

HTTP_CODE="$(curl -sS -o "$RESP_FILE" -w '%{http_code}' \
  -X PATCH "https://apis.roblox.com/assets/v1/assets/${PLACE_ID}" \
  -H "x-api-key: ${API_KEY}" \
  -F "request=${REQUEST}" \
  -F "fileContent=@${FILE};type=application/octet-stream")"

if [[ ! "$HTTP_CODE" =~ ^2[0-9]{2}$ ]]; then
  echo "::error::Roblox Assets API PATCH failed with HTTP ${HTTP_CODE}" >&2
  cat "$RESP_FILE" >&2
  echo "" >&2
  exit 1
fi

if ! jq empty "$RESP_FILE" >/dev/null 2>&1; then
  echo "::error::Roblox Assets API PATCH returned non-JSON response" >&2
  cat "$RESP_FILE" >&2
  echo "" >&2
  exit 1
fi

if jq -e '.done == true' "$RESP_FILE" >/dev/null 2>&1; then
  echo "==> Publish operation completed immediately."
else
  OP_ID="$(jq -r '(.operationId // (if (.path? | type) == "string" then (.path | sub("^operations/"; "")) else empty end)) // empty' "$RESP_FILE")"
  if [ -z "$OP_ID" ]; then
    echo "::error::Could not extract operation ID from Roblox Assets API response" >&2
    cat "$RESP_FILE" >&2
    echo "" >&2
    exit 1
  fi

  echo "==> Polling operation ${OP_ID} (up to 60 attempts x 5s)..."
  DONE="false"
  for attempt in $(seq 1 60); do
    POLL_CODE="$(curl -sS -o "$POLL_FILE" -w '%{http_code}' \
      -H "x-api-key: ${API_KEY}" \
      "https://apis.roblox.com/assets/v1/operations/${OP_ID}")"

    if [[ ! "$POLL_CODE" =~ ^2[0-9]{2}$ ]]; then
      echo "::error::Operation poll attempt ${attempt}/60 failed with HTTP ${POLL_CODE}" >&2
      cat "$POLL_FILE" >&2
      echo "" >&2
      exit 1
    fi

    if ! jq empty "$POLL_FILE" >/dev/null 2>&1; then
      echo "::error::Operation poll attempt ${attempt}/60 returned non-JSON response" >&2
      cat "$POLL_FILE" >&2
      echo "" >&2
      exit 1
    fi

    if jq -e '.error != null' "$POLL_FILE" >/dev/null 2>&1; then
      echo "::error::Roblox publish operation ${OP_ID} returned an error" >&2
      cat "$POLL_FILE" >&2
      echo "" >&2
      exit 1
    fi

    if jq -e '.done == true' "$POLL_FILE" >/dev/null 2>&1; then
      cp "$POLL_FILE" "$RESP_FILE"
      DONE="true"
      echo "==> Operation ${OP_ID} finished on attempt ${attempt}/60."
      break
    fi

    if [ "$attempt" -lt 60 ]; then
      sleep 5
    fi
  done

  if [ "$DONE" != "true" ]; then
    echo "::error::Timed out waiting for Roblox publish operation ${OP_ID} after 60 attempts (300s)" >&2
    exit 1
  fi
fi

if jq -e '.error != null' "$RESP_FILE" >/dev/null 2>&1; then
  echo "::error::Roblox publish operation completed with error payload" >&2
  cat "$RESP_FILE" >&2
  echo "" >&2
  exit 1
fi

EXPECTED_PATH="assets/${PLACE_ID}"
if ! jq -e --arg expectedPath "$EXPECTED_PATH" \
  '.done == true and .response.isPublished == true and .response.path == $expectedPath' \
  "$RESP_FILE" >/dev/null 2>&1; then
  echo "::error::Publish confirmation failed (expected done=true, response.isPublished=true, response.path=${EXPECTED_PATH})" >&2
  cat "$RESP_FILE" >&2
  echo "" >&2
  exit 1
fi

REVISION_ID="$(jq -r '.response.revisionId // empty' "$RESP_FILE")"
if [ -z "$REVISION_ID" ]; then
  echo "::error::Publish confirmation missing response.revisionId" >&2
  cat "$RESP_FILE" >&2
  echo "" >&2
  exit 1
fi

echo "==> Confirmed Roblox Place ${PLACE_ID} published at revision ${REVISION_ID}."

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "published_version=${REVISION_ID}" >> "$GITHUB_OUTPUT"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Roblox Open Cloud Publish Confirmed"
    echo ""
    echo "| Field | Value |"
    echo "| --- | --- |"
    echo "| Place ID | \`${PLACE_ID}\` |"
    echo "| Asset Path | \`${EXPECTED_PATH}\` |"
    echo "| Revision ID | \`${REVISION_ID}\` |"
    echo "| Published | \`true\` |"
    echo "| Artifact | \`${FILE}\` (${FILE_SIZE} bytes) |"
  } >> "$GITHUB_STEP_SUMMARY"
fi
