#!/usr/bin/env bash
# Surfaced in the PR comment when targetReadyCheckCommand times out.
set +e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

echo "--- docker compose ps (sidecars) ---"
docker compose -f compose.dev.yaml ps

echo "--- ghost-testbot container state ---"
docker inspect --format '{{.State.Status}}' ghost-testbot 2>&1

echo "--- ghost-testbot logs (tail 200) ---"
docker logs --tail 200 ghost-testbot 2>&1

echo "--- ghost-dev-mailpit logs (tail 50) ---"
docker logs --tail 50 ghost-dev-mailpit 2>&1
