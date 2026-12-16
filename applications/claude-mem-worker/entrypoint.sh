#!/bin/sh
set -eu
mkdir -p "$HOME"
node /usr/local/lib/claude-mem/write-settings.mjs
exec bun /opt/claude-mem/scripts/worker-service.cjs --daemon
