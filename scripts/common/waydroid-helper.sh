#!/bin/bash
# Cutefish OS — Waydroid (Android) app lifecycle helper
# Supports install, remove, update, is-installed, check-updates, and desktop menu sync.
set -euo pipefail

ACTION="${1:-}"
shift || true

STATE_DIR="$HOME/.local/share/cutefish-android"
STATE_FILE="$STATE_DIR/installed.json"
APP_DIR="$HOME/.local/share/applications"
ICON_DIR_SYS="/usr/share/cutefish-appcenter/icons"
ICON_DIR_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cutefish/appcenter/icons"
mkdir -p "$STATE_DIR" "$APP_DIR"

EXTRAS="$(cd "$(dirname "$0")" && pwd)"

priv_wrapper() {
    if [ -x "$EXTRAS/pacman-wrapper.sh" ]; then
        sudo -n "$EXTRAS/pacman-wrapper.sh" "$@"
    elif [ -x "$EXTRAS/apt-wrapper.sh" ]; then
        if [ "${EUID:-$(id -u)}" -eq 0 ]; then
            "$EXTRAS/apt-wrapper.sh" "$@"
        elif sudo -n "$EXTRAS/apt-wrapper.sh" "$@" 2>/dev/null; then
            return 0
        else
            pkexec "$EXTRAS/apt-wrapper.sh" "$@"
        fi
    else
        return 1
    fi
}

ensure_waydroid_installed() {
    if ! command -v waydroid >/dev/null 2>&1 || [ ! -f /var/lib/waydroid/waydroid.cfg ]; then
        echo "ERROR: Waydroid is not installed or initialized. Install Waydroid first in App Center -> Compatibility." >&2
        exit 1
    fi
}

find_wayland_display() {
    if [ -n "${WAYLAND_DISPLAY:-}" ] && [ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/$WAYLAND_DISPLAY" ]; then
        return 0
    fi
    local rdir="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
    for sock in "$rdir"/cutefish-* "$rdir"/wayland-*; do
        if [ -S "$sock" ]; then
            export XDG_RUNTIME_DIR="$rdir"
            export WAYLAND_DISPLAY="$(basename "$sock")"
            return 0
        fi
    done
    return 1
}

ensure_session_running() {
    ensure_waydroid_installed
    if ! systemctl is-active --quiet waydroid-container.service; then
        echo "Starting waydroid-container service..."
        priv_wrapper waydroid-start
    fi

    if waydroid status 2>/dev/null | grep -q "Session:[[:space:]]*RUNNING"; then
        return 0
    fi

    if ! find_wayland_display; then
        echo "ERROR: No active Wayland display found. Start a graphical Cutefish session and launch Waydroid first." >&2
        exit 1
    fi

    echo "Starting Waydroid session on $WAYLAND_DISPLAY (first Android boot can take 20-45s)..."
    nohup waydroid session start >/tmp/waydroid-session.log 2>&1 </dev/null &
    local waited=0
    while [ "$waited" -lt 75 ]; do
        if waydroid status 2>/dev/null | grep -q "Session:[[:space:]]*RUNNING"; then
            # waydroid app list runs without sudo and succeeds as soon as Android PackageManager is up
            if waydroid app list >/dev/null 2>&1; then
                echo "Android system ready (${waited}s)."
                break
            fi
        fi
        sleep 2
        waited=$((waited + 2))
        if [ $((waited % 10)) -eq 0 ]; then
            echo "  Still booting Android container... (${waited}s)"
        fi
    done

    if ! waydroid status 2>/dev/null | grep -q "Session:[[:space:]]*RUNNING"; then
        echo "ERROR: Waydroid session did not start within 60s. Check /tmp/waydroid-session.log" >&2
        tail -n 20 /tmp/waydroid-session.log >&2 || true
        exit 1
    fi

    # Enable native multi-window mode so Android apps behave like regular desktop windows
    waydroid prop set persist.waydroid.multi_windows true >/dev/null 2>&1 || true
}

resolve_icon_path() {
    local icon_name="$1"
    if [ -n "$icon_name" ]; then
        [ -f "$ICON_DIR_CACHE/$icon_name" ] && { echo "$ICON_DIR_CACHE/$icon_name"; return; }
        [ -f "$ICON_DIR_SYS/$icon_name" ] && { echo "$ICON_DIR_SYS/$icon_name"; return; }
    fi
    echo "waydroid"
}

sync_desktop_entry() {
    local pkg="$1" name="$2" icon_name="$3"
    local desktop="$APP_DIR/waydroid.${pkg}.desktop"
    local icon_path
    icon_path="$(resolve_icon_path "$icon_name")"
    local launcher="${EXTRAS}/waydroid-helper.sh launch ${pkg}"

    # Wait briefly for Waydroid to finish writing both its .desktop and extracted PNG icon
    for _ in 1 2 3 4 5; do
        [ -f "$desktop" ] && [ -s "$HOME/.local/share/waydroid/data/icons/${pkg}.png" ] && break
        sleep 1
    done

    # Prefer the verified high-res catalog PNG icon if available (eliminates icon race condition)
    local final_icon="$HOME/.local/share/waydroid/data/icons/${pkg}.png"
    if [ -f "$icon_path" ]; then
        final_icon="$icon_path"
    fi

    if [ -f "$desktop" ]; then
        # Ensure it's visible in Cutefish Launcher, uses crisp icon, and uses our self-healing launch wrapper
        sed -i 's/^NoDisplay=true/NoDisplay=false/' "$desktop" || true
        sed -i "s|^Exec=waydroid app launch .*|Exec=${launcher}|" "$desktop" || true
        if [ -f "$final_icon" ]; then
            sed -i "0,/^Icon=.*/s|^Icon=.*|Icon=${final_icon}|" "$desktop" || true
        fi
        if ! grep -q '^Categories=' "$desktop"; then
            echo "Categories=Android;Utility;" >> "$desktop"
        fi
        touch "$desktop"
    else
        cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=${name:-$pkg}
Comment=Android app via Waydroid
Exec=${launcher}
Icon=${final_icon}
Categories=Android;Utility;
Terminal=false
NoDisplay=false
EOF
    fi
    update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
}

resolve_apk() {
    local pkg="$1" spec="$2"
    python3 - "$pkg" "$spec" <<'PY'
import json, re, sys, urllib.request

pkg, spec = sys.argv[1], sys.argv[2]
ua = {"User-Agent": "CutefishAppCenter/1.0"}

def fetch_json(url):
    req = urllib.request.Request(url, headers=ua)
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.load(r)

if spec.startswith("fdroid:"):
    fid = spec.split(":", 1)[1] or pkg
    d = fetch_json(f"https://f-droid.org/api/v1/packages/{fid}")
    code = d.get("suggestedVersionCode")
    ver_name = str(code)
    for p in d.get("packages", []):
        if p.get("versionCode") == code:
            ver_name = p.get("versionName", ver_name)
            break
    if not code and d.get("packages"):
        code = d["packages"][0]["versionCode"]
        ver_name = d["packages"][0].get("versionName", str(code))
    url = f"https://f-droid.org/repo/{fid}_{code}.apk"
    print(f"{url}\t{ver_name}\t{code}")
elif spec.startswith("github:"):
    rest = spec.split(":", 1)[1]
    repo, pattern = (rest.split("|", 1) + [r"\.apk$"])[:2]
    d = fetch_json(f"https://api.github.com/repos/{repo}/releases/latest")
    tag = d.get("tag_name", "latest")
    matched = None
    for a in d.get("assets", []):
        if re.search(pattern, a.get("name", "")):
            matched = a["browser_download_url"]
            break
    if not matched:
        for a in d.get("assets", []):
            if a.get("name", "").endswith(".apk"):
                matched = a["browser_download_url"]
                break
    if not matched:
        sys.exit(f"No APK asset found in {repo} ({tag})")
    print(f"{matched}\t{tag}\t0")
elif spec.startswith("direct:"):
    url = spec.split(":", 1)[1]
    print(f"{url}\tlatest\t0")
else:
    sys.exit(f"Unsupported Android source spec: {spec}")
PY
}

record_installed() {
    local pkg="$1" spec="$2" name="$3" icon="$4" ver_name="$5" ver_code="$6"
    python3 - "$STATE_FILE" "$pkg" "$spec" "$name" "$icon" "$ver_name" "$ver_code" <<'PY'
import json, os, sys
sf, pkg, spec, name, icon, vname, vcode = sys.argv[1:]
data = {}
if os.path.exists(sf):
    try:
        data = json.load(open(sf))
    except Exception:
        data = {}
data[pkg] = {
    "package": pkg,
    "spec": spec,
    "name": name,
    "icon": icon,
    "versionName": vname,
    "versionCode": int(vcode) if vcode.isdigit() else 0,
}
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
PY
}

unrecord_installed() {
    local pkg="$1"
    python3 - "$STATE_FILE" "$pkg" <<'PY'
import json, os, sys
sf, pkg = sys.argv[1:]
if not os.path.exists(sf):
    sys.exit(0)
try:
    data = json.load(open(sf))
except Exception:
    data = {}
data.pop(pkg, None)
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
PY
}

case "$ACTION" in
    launch)
        PKG="${1:-}"
        [ -n "$PKG" ] || { echo "Usage: waydroid-helper.sh launch <pkgId>" >&2; exit 1; }
        ensure_waydroid_installed
        # If session is running but wedged/unresponsive (e.g. after resize in multi_windows),
        # automatically reset container + session so the app always reopens cleanly.
        if waydroid status 2>/dev/null | grep -q "Session:[[:space:]]*RUNNING"; then
            if ! timeout 4 waydroid app list >/dev/null 2>&1; then
                waydroid session stop >/dev/null 2>&1 || true
                priv_wrapper waydroid-restart >/dev/null 2>&1 || true
            fi
        fi
        ensure_session_running
        # Clear ghost Android task left behind when a multi-window surface was closed via X
        priv_wrapper waydroid-force-stop "$PKG" >/dev/null 2>&1 || true
        exec waydroid app launch "$PKG"
        ;;

    status)
        if command -v waydroid >/dev/null 2>&1 && [ -f /var/lib/waydroid/waydroid.cfg ]; then
            echo "WAYDROID_READY"
            exit 0
        fi
        exit 1
        ;;

    is-installed)
        PKG="${1:-}"
        [ -n "$PKG" ] || exit 1
        command -v waydroid >/dev/null 2>&1 && [ -f /var/lib/waydroid/waydroid.cfg ] || exit 1
        # Check recorded state first (fast, works even when Waydroid session is idle/stopped)
        if [ -f "$STATE_FILE" ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if sys.argv[2] in d else 1)" "$STATE_FILE" "$PKG" 2>/dev/null; then
            exit 0
        fi
        # Also check desktop file generated by Waydroid (catches apps installed via Aurora/F-Droid)
        [ -f "$APP_DIR/waydroid.${PKG}.desktop" ] && exit 0
        exit 1
        ;;

    install-local)
        APK="${1:-}"
        [ -n "$APK" ] && [ -f "$APK" ] || { echo "ERROR: APK file not found: $APK" >&2; exit 1; }
        ensure_session_running

        BEFORE=$(waydroid app list 2>/dev/null | tr -d '\r' || true)
        echo "Installing $(basename "$APK") into Waydroid..."
        waydroid app install "$APK"

        # Poll waydroid app list (up to 12s) until Android's PackageManager indexes the new app
        NEW_PKG=""
        APP_NAME=""
        for _ in $(seq 1 12); do
            sleep 1
            AFTER_RAW=$(waydroid app list 2>/dev/null | tr -d '\r' || true)
            FOUND=$(python3 - "$BEFORE" "$AFTER_RAW" <<'PY'
import sys

def parse_apps(text):
    apps = {}
    cur_name = ""
    for line in text.splitlines():
        if line.startswith("Name:"):
            cur_name = line.split(":", 1)[1].strip()
        elif line.startswith("packageName:"):
            pkg = line.split(":", 1)[1].strip()
            if pkg:
                apps[pkg] = cur_name or pkg
            cur_name = ""
    return apps

before = parse_apps(sys.argv[1])
after = parse_apps(sys.argv[2])
added = [p for p in after if p not in before]
if added:
    p = added[0]
    print(f"{p}\t{after[p]}")
PY
            )
            if [ -n "$FOUND" ]; then
                IFS=$'\t' read -r NEW_PKG APP_NAME <<< "$FOUND"
                break
            fi
        done

        if [ -n "$NEW_PKG" ]; then
            [ -n "$APP_NAME" ] || APP_NAME="$NEW_PKG"
            record_installed "$NEW_PKG" "local-apk" "$APP_NAME" "" "local" "0"
            sync_desktop_entry "$NEW_PKG" "$APP_NAME" ""
            echo "Installed $APP_NAME ($NEW_PKG) — shortcut added to system menu."
        else
            # Already installed (in-place upgrade) — refresh desktop shortcuts
            for f in "$APP_DIR"/waydroid.*.desktop; do
                [ -f "$f" ] || continue
                p=$(basename "$f" .desktop | sed 's/^waydroid\.//')
                sed -i "s|^Exec=waydroid app launch .*|Exec=${EXTRAS}/waydroid-helper.sh launch ${p}|" "$f" || true
            done
            update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
            echo "Installed / updated $(basename "$APK") in Waydroid."
        fi
        ;;

    list-installed)
        command -v waydroid >/dev/null 2>&1 && [ -f /var/lib/waydroid/waydroid.cfg ] || exit 0
        python3 - "$STATE_FILE" "$APP_DIR" <<'PY'
import glob, json, os, sys

sf, app_dir = sys.argv[1], sys.argv[2]
apps = {}

if os.path.exists(sf):
    try:
        for pkg, info in json.load(open(sf)).items():
            apps[pkg] = (info.get("name") or pkg, str(info.get("versionName") or "Android"))
    except Exception:
        pass

# Also include user-installed Android apps from Waydroid .desktop files (Aurora Store / F-Droid / manual APK)
# while excluding LineageOS built-in system apps (com.android.*, org.lineageos.*)
for path in sorted(glob.glob(os.path.join(app_dir, "waydroid.*.desktop"))):
    base = os.path.basename(path)
    pkg = base[len("waydroid."):-len(".desktop")]
    if pkg.startswith(("com.android.", "org.lineageos.", "android")):
        continue
    if pkg in apps:
        continue
    name = pkg
    try:
        for line in open(path, errors="replace"):
            if line.startswith("Name="):
                name = line.split("=", 1)[1].strip()
                break
    except Exception:
        pass
    apps[pkg] = (name, "Android")

for pkg in sorted(apps, key=lambda k: apps[k][0].lower()):
    name, ver = apps[pkg]
    print(f"android\t{pkg}\t{ver}\t{name}")
PY
        ;;

    install)
        PKG="${1:-}"
        SPEC="${2:-}"
        NAME="${3:-$PKG}"
        ICON="${4:-}"
        [ -n "$PKG" ] && [ -n "$SPEC" ] || { echo "Usage: waydroid-helper.sh install <pkgId> <spec> [name] [icon]" >&2; exit 1; }

        ensure_session_running
        echo "Resolving latest official APK for $NAME ($PKG)..."
        IFS=$'\t' read -r APK_URL VER_NAME VER_CODE < <(resolve_apk "$PKG" "$SPEC")
        TMP_APK="/tmp/cutefish-android-${PKG}.apk"
        trap 'rm -f "$TMP_APK"' EXIT

        echo "Downloading $NAME ($VER_NAME) from $APK_URL..."
        curl -fL --connect-timeout 15 --max-time 600 -A "CutefishAppCenter/1.0" -o "$TMP_APK" "$APK_URL"

        echo "Installing $NAME into Waydroid..."
        waydroid app install "$TMP_APK"

        # Query real installed version from Android if available
        LIVE_VER=$(waydroid shell dumpsys package "$PKG" 2>/dev/null | awk -F= '/versionName=/{print $2; exit}' | tr -d '\r' || true)
        LIVE_CODE=$(waydroid shell dumpsys package "$PKG" 2>/dev/null | sed -n 's/.*versionCode=\([0-9]*\).*/\1/p' | head -1 | tr -d '\r' || true)
        [ -n "$LIVE_VER" ] && [ "$VER_NAME" = "latest" ] && VER_NAME="$LIVE_VER"
        [ -n "$LIVE_CODE" ] && [ "${VER_CODE:-0}" = "0" ] && VER_CODE="$LIVE_CODE"

        record_installed "$PKG" "$SPEC" "$NAME" "$ICON" "$VER_NAME" "${VER_CODE:-0}"
        sync_desktop_entry "$PKG" "$NAME" "$ICON"
        echo "Installed $NAME ($VER_NAME) — shortcut added to system menu."
        ;;

    remove)
        PKG="${1:-}"
        [ -n "$PKG" ] || { echo "Usage: waydroid-helper.sh remove <pkgId>" >&2; exit 1; }
        ensure_session_running
        echo "Removing $PKG from Waydroid..."
        if ! priv_wrapper waydroid-uninstall "$PKG"; then
            waydroid app remove "$PKG" || true
        fi
        rm -f "$APP_DIR/waydroid.${PKG}.desktop"
        unrecord_installed "$PKG"
        update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
        echo "Removed $PKG and cleaned system menu shortcut."
        ;;

    update)
        PKG="${1:-}"
        [ -n "$PKG" ] || { echo "Usage: waydroid-helper.sh update <pkgId>" >&2; exit 1; }
        [ -f "$STATE_FILE" ] || { echo "No installed Android apps recorded." >&2; exit 1; }
        IFS=$'\t' read -r SPEC NAME ICON < <(python3 - "$STATE_FILE" "$PKG" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
item = d.get(sys.argv[2])
if not item:
    sys.exit(1)
print(f"{item['spec']}\t{item.get('name', sys.argv[2])}\t{item.get('icon', '')}")
PY
)
        exec "$0" install "$PKG" "$SPEC" "$NAME" "$ICON"
        ;;

    check-updates)
        command -v waydroid >/dev/null 2>&1 && [ -f /var/lib/waydroid/waydroid.cfg ] && [ -f "$STATE_FILE" ] || exit 0
        python3 - "$STATE_FILE" <<'PY'
import json, sys, urllib.request

data = json.load(open(sys.argv[1]))
ua = {"User-Agent": "CutefishAppCenter/1.0"}

def fetch_json(url):
    req = urllib.request.Request(url, headers=ua)
    with urllib.request.urlopen(req, timeout=8) as r:
        return json.load(r)

for pkg, info in data.items():
    spec = info.get("spec", "")
    old_ver = str(info.get("versionName", ""))
    old_code = int(info.get("versionCode", 0) or 0)
    try:
        if spec.startswith("fdroid:"):
            fid = spec.split(":", 1)[1] or pkg
            d = fetch_json(f"https://f-droid.org/api/v1/packages/{fid}")
            new_code = int(d.get("suggestedVersionCode") or 0)
            new_ver = str(new_code)
            for p in d.get("packages", []):
                if p.get("versionCode") == new_code:
                    new_ver = p.get("versionName", new_ver)
                    break
            if new_code > old_code > 0 or (old_ver and new_ver and new_ver != old_ver and new_code >= old_code):
                print(f"android\t{pkg}\t{old_ver or old_code}\t{new_ver}")
        elif spec.startswith("github:"):
            repo = spec.split(":", 1)[1].split("|", 1)[0]
            d = fetch_json(f"https://api.github.com/repos/{repo}/releases/latest")
            new_ver = d.get("tag_name", "")
            if new_ver and old_ver and new_ver != old_ver:
                print(f"android\t{pkg}\t{old_ver}\t{new_ver}")
    except Exception:
        pass
PY
        ;;

    *)
        echo "Usage: waydroid-helper.sh {status|is-installed|install|remove|update|check-updates}" >&2
        exit 1
        ;;
esac
