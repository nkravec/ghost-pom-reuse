#!/usr/bin/env bash
# Prints a Ghost Admin API Authorization header value ("Ghost <jwt>") to stdout.
# Everything else is routed to stderr so Testbot's captured token isn't corrupted.
#
# Steps (all idempotent, safe to re-run against an already-provisioned instance):
#   1. Create the owner account via the setup API, if setup hasn't run yet.
#   2. Log in as the owner to obtain a session cookie.
#   3. Create (or reuse) a "Skyramp Testbot" custom integration — Ghost
#      auto-generates a content + admin API key pair for it.
#   4. Sign a short-lived JWT with the admin key's secret (the same scheme
#      Ghost's own Admin API key auth expects: Authorization: Ghost <jwt>).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

BASE_URL="${GHOST_TESTBOT_URL:-http://localhost:2368}"
OWNER_NAME="Testbot Admin"
OWNER_EMAIL="testbot-admin@ghost.org"
OWNER_PASSWORD='test@123@test'
BLOG_TITLE="Testbot"
INTEGRATION_NAME="Skyramp Testbot"
COOKIE_JAR="$(mktemp)"
trap 'rm -f "$COOKIE_JAR"' EXIT

log() { echo "$@" >&2; }

log "== [testbot-auth] Checking Ghost setup status =="
setup_status=$(curl -sf "$BASE_URL/ghost/api/admin/authentication/setup" | jq -r '.setup[0].status // false')

if [ "$setup_status" != "true" ]; then
  log "== [testbot-auth] Creating owner account =="
  curl -sf -X POST "$BASE_URL/ghost/api/admin/authentication/setup" \
    -H "Content-Type: application/json" \
    -H "Origin: $BASE_URL" \
    -d "{\"setup\":[{\"name\":\"$OWNER_NAME\",\"email\":\"$OWNER_EMAIL\",\"password\":\"$OWNER_PASSWORD\",\"blogTitle\":\"$BLOG_TITLE\"}]}" \
    >/dev/null
else
  log "== [testbot-auth] Owner account already provisioned =="
fi

log "== [testbot-auth] Authenticating session =="
curl -sf -c "$COOKIE_JAR" -X POST "$BASE_URL/ghost/api/admin/session" \
  -H "Content-Type: application/json" \
  -H "Origin: $BASE_URL" \
  -d "{\"username\":\"$OWNER_EMAIL\",\"password\":\"$OWNER_PASSWORD\"}" \
  >/dev/null

log "== [testbot-auth] Looking up existing '$INTEGRATION_NAME' integration =="
integrations_json=$(curl -sf -b "$COOKIE_JAR" -H "Origin: $BASE_URL" "$BASE_URL/ghost/api/admin/integrations/?include=api_keys&limit=all")
integration_json=$(echo "$integrations_json" | jq -c --arg name "$INTEGRATION_NAME" '[.integrations[] | select(.name==$name)][0]')

if [ "$integration_json" = "null" ] || [ -z "$integration_json" ]; then
  log "== [testbot-auth] Creating '$INTEGRATION_NAME' integration =="
  create_json=$(curl -sf -b "$COOKIE_JAR" -X POST "$BASE_URL/ghost/api/admin/integrations/?include=api_keys" \
    -H "Content-Type: application/json" \
    -H "Origin: $BASE_URL" \
    -d "{\"integrations\":[{\"name\":\"$INTEGRATION_NAME\"}]}")
  integration_json=$(echo "$create_json" | jq -c '.integrations[0]')
else
  log "== [testbot-auth] Reusing existing integration =="
fi

KEY_ID=$(echo "$integration_json" | jq -r '.api_keys[] | select(.type=="admin") | .id')
# The API serializes `secret` as the combined "<id>:<hex-secret>" Admin API Key
# shown in Settings > Integrations (matching Ghost's documented client usage),
# not the bare hex value — so the actual signing secret is everything after
# the colon.
KEY_SECRET=$(echo "$integration_json" | jq -r '.api_keys[] | select(.type=="admin") | .secret' | cut -d: -f2)

if [ -z "$KEY_ID" ] || [ -z "$KEY_SECRET" ]; then
  log "ERROR: could not resolve an admin API key for the '$INTEGRATION_NAME' integration"
  exit 1
fi

log "== [testbot-auth] Minting Admin API JWT (kid=$KEY_ID) =="
TOKEN=$(cd "$REPO_ROOT/ghost/core" && node -e "
const jwt = require('jsonwebtoken');
const [id, secret] = process.argv.slice(1);
process.stdout.write(jwt.sign({}, Buffer.from(secret, 'hex'), {
    keyid: id,
    algorithm: 'HS256',
    expiresIn: '5m',
    audience: '/admin/'
}));
" "$KEY_ID" "$KEY_SECRET")

echo "Ghost $TOKEN"
