#!/usr/bin/env bash
# Brings up the Ghost SUT for Skyramp Testbot, built from PR source:
#   1. Install workspace deps + init the Casper/Source theme submodules
#   2. Build Admin (populates ghost/core/core/built/admin) + public app UMD bundles
#   3. Build the production "full" image (server + admin) and layer in the
#      PR-built public apps (mirrors e2e/Dockerfile.e2e), from a CLEAN git
#      worktree checkout (see note below) plus those build outputs copied in
#   4. Start the mailpit sidecar (for email-dependent flows: invites, resets, etc.)
#   5. Run Ghost as a single self-contained container on sqlite, attached to
#      the same compose network as mailpit
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
cd "$REPO_ROOT"

IMAGE_FULL="ghost-testbot:pr"
IMAGE_E2E="ghost-testbot-e2e:pr"
CONTAINER_NAME="ghost-testbot"
NETWORK_NAME="ghost_dev"
# Dockerfile.production's deploy stage assumes node_modules is ABSENT from the
# build context (its own `pnpm install` runs in-container from a clean tree —
# see the Dockerfile's own comment on this). Building straight out of this
# checkout works for a fresh clone, but this script also runs a full
# workspace `pnpm install` right before the image builds (to build Admin +
# the public apps), and pnpm's store-linked node_modules layout can produce
# deeply-relative symlinks that trip BuildKit's context checksum step even
# though .dockerignore excludes node_modules generically. A clean worktree
# (tracked files only, no node_modules) sidesteps that entirely and is cheap:
# worktrees share this repo's object store, so no history is duplicated.
DOCKER_CTX="$(mktemp -d)/ghost-docker-ctx"

echo "== [testbot-sut] Disk hygiene: pruning stale build cache/images ==" >&2
docker builder prune -af --filter "until=1h" >/dev/null 2>&1 || true
docker image prune -af --filter "until=1h" >/dev/null 2>&1 || true

echo "== [testbot-sut] Installing workspace dependencies ==" >&2
pnpm install --frozen-lockfile

echo "== [testbot-sut] Initializing Casper/Source theme submodules ==" >&2
git submodule update --init --recursive

echo "== [testbot-sut] Building Ghost Admin (apps/admin/dist + ghost/core/core/built/admin) ==" >&2
pnpm nx run @tryghost/admin:build

echo "== [testbot-sut] Building public app UMD bundles (portal, comments-ui, sodo-search, signup-form, announcement-bar, admin-toolbar) ==" >&2
pnpm --filter @tryghost/e2e build:apps

echo "== [testbot-sut] Starting sidecar services (mailpit) from PR source compose file ==" >&2
docker compose -f compose.dev.yaml up -d --wait mailpit

echo "== [testbot-sut] Preparing a clean Docker build context (PR source, no node_modules) ==" >&2
rm -rf "$DOCKER_CTX"
git worktree add --detach --quiet "$DOCKER_CTX" HEAD
git -C "$DOCKER_CTX" submodule update --init --recursive
mkdir -p "$DOCKER_CTX/ghost/core/core/built"
cp -a ghost/core/core/built/admin "$DOCKER_CTX/ghost/core/core/built/admin"
for app_dir in apps/*/; do
  app_name="$(basename "$app_dir")"
  if [ -d "${app_dir}umd" ]; then
    mkdir -p "$DOCKER_CTX/apps/$app_name"
    cp -a "${app_dir}umd" "$DOCKER_CTX/apps/$app_name/umd"
  fi
done

echo "== [testbot-sut] Building production image (target=full: server + admin) from PR source ==" >&2
DOCKER_BUILDKIT=1 docker build -f "$DOCKER_CTX/Dockerfile.production" --target full -t "$IMAGE_FULL" "$DOCKER_CTX"

echo "== [testbot-sut] Layering PR-built public app bundles onto the image ==" >&2
DOCKER_BUILDKIT=1 docker build -f "$DOCKER_CTX/e2e/Dockerfile.e2e" --build-arg "GHOST_IMAGE=$IMAGE_FULL" -t "$IMAGE_E2E" "$DOCKER_CTX"

echo "== [testbot-sut] Cleaning up the temporary build-context worktree ==" >&2
git worktree remove --force "$DOCKER_CTX" || rm -rf "$DOCKER_CTX"

echo "== [testbot-sut] Removing any stale container from a previous run ==" >&2
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

echo "== [testbot-sut] Starting Ghost ==" >&2
docker run -d \
  --name "$CONTAINER_NAME" \
  --network "$NETWORK_NAME" \
  -p 2368:2368 \
  -e NODE_ENV=production \
  -e server__host=0.0.0.0 \
  -e server__port=2368 \
  -e url=http://localhost:2368 \
  -e database__client=sqlite3 \
  -e database__connection__filename=content/data/ghost-testbot.db \
  -e mail__transport=SMTP \
  -e mail__options__host=ghost-dev-mailpit \
  -e mail__options__port=1025 \
  -e security__staffDeviceVerification=false \
  -e privacy__useIndexNow=false \
  -e privacy__useGravatar=false \
  -e client_sentry__disabled=true \
  "$IMAGE_E2E" >&2

echo "== [testbot-sut] Setup command complete; readiness gate takes over next ==" >&2
