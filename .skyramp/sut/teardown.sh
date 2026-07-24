#!/usr/bin/env bash
# Tears down the Ghost SUT started by setup.sh. Best-effort throughout so a
# partially-failed setup can still be cleaned up before the next retry.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

CONTAINER_NAME="ghost-testbot"

echo "== [testbot-sut] Stopping Ghost container ==" >&2
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

echo "== [testbot-sut] Removing any leftover build-context worktrees ==" >&2
git worktree list --porcelain 2>/dev/null \
  | awk '/^worktree /{print $2}' \
  | grep 'ghost-docker-ctx$' \
  | while read -r wt; do
      git worktree remove --force "$wt" 2>/dev/null || rm -rf "$wt"
    done
git worktree prune >/dev/null 2>&1 || true

echo "== [testbot-sut] Stopping sidecar services ==" >&2
docker compose -f compose.dev.yaml down -v --remove-orphans >/dev/null 2>&1 || true

echo "== [testbot-sut] Disk hygiene: pruning build cache/images for the next run ==" >&2
docker builder prune -af --filter "until=1h" >/dev/null 2>&1 || true
docker image prune -af --filter "until=1h" >/dev/null 2>&1 || true

echo "== [testbot-sut] Teardown complete ==" >&2
