#!/bin/bash
# Opens a double-clicked .apk in Cutefish App Center's native GUI installer
# (only registered while Waydroid is installed). Falls back to terminal if headless.
set -euo pipefail

if [ "${1:-}" = "--run" ]; then
    shift
    APK="${1:-}"
    if [ ! -f "$APK" ]; then
        echo "ERROR: APK not found: $APK"
        read -rp "Press Enter to close..." _
        exit 1
    fi
    if /usr/local/lib/cutefish-extras/waydroid-helper.sh install-local "$APK"; then
        echo ""
        echo "✅ App installed! You can launch it from the menu or uninstall it in App Center → Installed → Android."
    else
        echo ""
        echo "❌ Failed to install $(basename "$APK")."
    fi
    echo ""
    read -rp "Press Enter to close..." _
    exit 0
fi

APK="${1:-}"
[ -n "$APK" ] && [ -f "$APK" ] || exit 1
APK_ABS=$(readlink -f "$APK" 2>/dev/null || echo "$APK")

if [ -x /usr/bin/cutefish-appcenter ] && [ -n "${WAYLAND_DISPLAY:-}" ]; then
    exec /usr/bin/cutefish-appcenter --install-apk "$APK_ABS"
fi

if command -v cutefish-terminal >/dev/null 2>&1; then
    exec cutefish-terminal -e /usr/local/lib/cutefish-extras/apk-open.sh --run "$APK_ABS"
else
    exec /usr/local/lib/cutefish-extras/waydroid-helper.sh install-local "$APK_ABS"
fi
