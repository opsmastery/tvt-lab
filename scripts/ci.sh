#!/usr/bin/env bash
# Local CI for this repo. Runs on this machine, not on a GitHub runner.
# Run it with `make ci` or scripts/ci.sh; the pre-push hook (if enabled) runs it too.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
step() { printf '\n== %s\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || { echo "missing tool: $1 ($2)" >&2; exit 1; }; }

step "shell syntax"
for f in scripts/*.sh; do [ -e "$f" ] && bash -n "$f"; done
if command -v shellcheck >/dev/null 2>&1; then step "shellcheck"; shellcheck scripts/*.sh; else echo "shellcheck not installed; skipped"; fi
step "compose files parse"
CT="$(command -v podman || command -v docker || true)"
if [ -n "$CT" ]; then
  find . -maxdepth 2 \( -name 'compose*.y*ml' -o -name 'docker-compose*.y*ml' \) -not -path './.git/*' -print0 |
    while IFS= read -r -d '' f; do echo "$f"; LAB_LOGS="${LAB_LOGS:-$PWD/lab-logs}" "$CT" compose -f "$f" config -q; done
else
  echo "podman or docker not installed; compose check skipped"
fi
printf "\nlocal CI passed\n"
