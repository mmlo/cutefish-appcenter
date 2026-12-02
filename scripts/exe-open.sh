#!/bin/bash
# Runs or installs a double-clicked Windows .exe or .msi via Cutefish's Wine prefix
# (only registered while Wine & Winetricks is installed).
set -euo pipefail
TARGET="${1:-}"
[ -n "$TARGET" ] && [ -f "$TARGET" ] || exit 1
exec /usr/local/lib/cutefish-extras/wine-helper.sh run-local "$TARGET"
