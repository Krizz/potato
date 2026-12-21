#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ -f .env ]; then set -a; . ./.env; set +a; fi
cd relay
WRANGLER_SEND_METRICS=false exec npx --yes wrangler@4.169.1 deploy --name "${CLOUDFLARE_WORKER_NAME:?Set CLOUDFLARE_WORKER_NAME in .env}" "$@"
