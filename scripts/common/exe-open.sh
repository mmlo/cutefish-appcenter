#!/bin/bash
# Runs or installs a double-clicked Windows .exe or .msi via Cutefish's Wine prefix
# (only registered while Wine & Winetricks is installed).
set -euo pipefail
EXTRAS="$(cd "$(dirname "$0")" && pwd)"
TARGET="${1:-}"
[ -n "$TARGET" ] && [ -f "$TARGET" ] || exit 1
exec "$EXTRAS/wine-helper.sh" run-local "$TARGET"
