#!/bin/bash
# Generates Sources/CedarNotes/Calendar/GoogleOAuthConfig.swift from the
# template, injecting the OAuth client credentials from the gitignored
# config/oauth-client.json (Google Cloud Console download). With no
# credentials file it generates a placeholder build: everything compiles and
# runs, and calendar connect reports that OAuth is not configured.
set -euo pipefail
cd "$(dirname "$0")/.."
TEMPLATE=Sources/CedarNotes/Calendar/GoogleOAuthConfig.swift.template
OUT=Sources/CedarNotes/Calendar/GoogleOAuthConfig.swift
JSON=config/oauth-client.json
if [ -f "$JSON" ]; then
  ID=$(sed -n 's/.*"client_id"[^"]*"\([^"]*\)".*/\1/p' "$JSON" | head -1)
  SECRET=$(sed -n 's/.*"client_secret"[^"]*"\([^"]*\)".*/\1/p' "$JSON" | head -1)
  if [ -z "$ID" ] || [ -z "$SECRET" ]; then
    echo "gen-oauth-config: could not parse $JSON" >&2; exit 1
  fi
  echo "gen-oauth-config: injected credentials from $JSON"
else
  ID=""
  SECRET=""
  echo "gen-oauth-config: no $JSON - generating placeholder build (calendar connect disabled)"
fi
sed -e "s|__GOOGLE_CLIENT_ID__|$ID|" -e "s|__GOOGLE_CLIENT_SECRET__|$SECRET|" "$TEMPLATE" > "$OUT"
