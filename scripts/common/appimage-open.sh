#!/bin/bash
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Opens a double-clicked .AppImage in Cutefish App Center's native GUI installer.
set -euo pipefail

EXTRAS="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" = "--run" ]; then
    shift
    IMG="${1:-}"
    if [ ! -f "$IMG" ]; then
        echo "ERROR: AppImage not found: $IMG"
        read -rp "Press Enter to close..." _
        exit 1
    fi
    if "$EXTRAS/appimage-helper.sh" install-local "$IMG"; then
        echo ""
        echo "✅ AppImage installed! You can launch it from the menu or manage it in App Center → Installed → AppImage."
    else
        echo ""
        echo "❌ Failed to install $(basename "$IMG")."
    fi
    echo ""
    read -rp "Press Enter to close..." _
    exit 0
fi

IMG="${1:-}"
[ -n "$IMG" ] && [ -f "$IMG" ] || exit 1
IMG_ABS=$(readlink -f "$IMG" 2>/dev/null || echo "$IMG")

if [ -x /usr/bin/cutefish-appcenter ] && [ -n "${WAYLAND_DISPLAY:-}" ]; then
    exec /usr/bin/cutefish-appcenter --install-appimage "$IMG_ABS"
fi

if command -v cutefish-terminal >/dev/null 2>&1; then
    exec cutefish-terminal -e "$EXTRAS/appimage-open.sh" --run "$IMG_ABS"
else
    exec "$EXTRAS/appimage-helper.sh" install-local "$IMG_ABS"
fi
