#!/bin/bash
# Cutefish OS — Wine (Windows) app lifecycle helper
# Uses Wine 11 native WoW64 prefix (~/.local/share/cutefish-windows/prefix) and
# creates native .desktop entries in ~/.local/share/applications for Cutefish Launcher.
set -euo pipefail

ACTION="${1:-}"
shift || true

export WINEPREFIX="$HOME/.local/share/cutefish-windows/prefix"
export WINEDEBUG=-all
STATE_DIR="$HOME/.local/share/cutefish-windows"
STATE_FILE="$STATE_DIR/installed.json"
APP_DIR="$HOME/.local/share/applications"
ICON_DIR_SYS="/usr/share/cutefish-appcenter/icons"
ICON_DIR_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cutefish/appcenter/icons"
mkdir -p "$STATE_DIR" "$APP_DIR"

ensure_wine_installed() {
    if ! command -v wine >/dev/null 2>&1; then
        echo "ERROR: Wine is not installed. Install Wine & Winetricks first in App Center -> Compatibility." >&2
        exit 1
    fi
}

ensure_prefix() {
    ensure_wine_installed
    if [ ! -f "$WINEPREFIX/system.reg" ]; then
        echo "Initializing Wine prefix at $WINEPREFIX..."
        DISPLAY="${DISPLAY:-}" wineboot --init >/dev/null 2>&1 || true
        wineserver -w >/dev/null 2>&1 || true
    fi
}

resolve_icon_path() {
    local icon_name="$1"
    if [ -n "$icon_name" ]; then
        [ -f "$ICON_DIR_CACHE/$icon_name" ] && { echo "$ICON_DIR_CACHE/$icon_name"; return; }
        [ -f "$ICON_DIR_SYS/$icon_name" ] && { echo "$ICON_DIR_SYS/$icon_name"; return; }
    fi
    echo "wine"
}

gh_release() {
    local repo="$1" pattern="$2"
    python3 - "$repo" "$pattern" <<'PY'
import json, re, sys, urllib.request
repo, pat = sys.argv[1], sys.argv[2]
req = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases/latest",
                             headers={"User-Agent": "CutefishAppCenter/1.0"})
with urllib.request.urlopen(req, timeout=15) as r:
    d = json.load(r)
tag = d.get("tag_name", "latest")
for a in d.get("assets", []):
    if re.search(pat, a.get("name", "")):
        print(f"{a['browser_download_url']}\t{tag}\t{a['name']}")
        sys.exit(0)
sys.exit(f"No matching asset ({pat}) in {repo} ({tag})")
PY
}

app_spec() {
    # Prints pipe-separated fields (non-whitespace IFS so empty fields never collapse):
    # repo|asset_regex|silent_mode|display_name|icon|category|rel_exe|rel_uninst|rel_dir
    case "$1" in
        notepadpp)
            printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "notepad-plus-plus/notepad-plus-plus" 'Installer\.x64\.exe$' "nsis" \
                "Notepad++" "notepad-plus-plus.png" "Development;TextEditor;" \
                "Program Files/Notepad++/notepad++.exe" \
                "Program Files/Notepad++/uninstall.exe" \
                "Program Files/Notepad++"
            ;;
        7zip)
            printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "ip7z/7zip" '^7z[0-9]+-x64\.exe$' "nsis" \
                "7-Zip" "7-zip.png" "Utility;Archiving;" \
                "Program Files/7-Zip/7zFM.exe" \
                "Program Files/7-Zip/Uninstall.exe" \
                "Program Files/7-Zip"
            ;;
        heidisql)
            printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "HeidiSQL/HeidiSQL" '64_Portable\.zip$' "zip" \
                "HeidiSQL" "mysql.png" "Development;Database;" \
                "Program Files/HeidiSQL/heidisql.exe" \
                "" \
                "Program Files/HeidiSQL"
            ;;
        windirstat)
            printf '%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "windirstat/windirstat" 'WinDirStat-x64\.msi$' "msi" \
                "WinDirStat" "windows-11.png" "System;Utility;" \
                "Program Files/WinDirStat/WinDirStat.exe" \
                "" \
                "Program Files/WinDirStat"
            ;;
        *)
            echo "ERROR: Unknown Windows app '$1'" >&2
            exit 1
            ;;
    esac
}

record_installed() {
    local app="$1" repo="$2" ver="$3" exe="$4" name="$5"
    python3 - "$STATE_FILE" "$app" "$repo" "$ver" "$exe" "$name" <<'PY'
import json, os, sys
sf, app, repo, ver, exe, name = sys.argv[1:]
data = {}
if os.path.exists(sf):
    try:
        data = json.load(open(sf))
    except Exception:
        data = {}
data[app] = {"id": app, "repo": repo, "version": ver, "exe": exe, "name": name}
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
PY
}

unrecord_installed() {
    local app="$1"
    python3 - "$STATE_FILE" "$app" <<'PY'
import json, os, sys
sf, app = sys.argv[1:]
if not os.path.exists(sf):
    sys.exit(0)
try:
    data = json.load(open(sf))
except Exception:
    data = {}
data.pop(app, None)
with open(sf, "w") as f:
    json.dump(data, f, indent=2)
PY
}

case "$ACTION" in
    status)
        command -v wine >/dev/null 2>&1 && { echo "WINE_READY"; exit 0; }
        exit 1
        ;;

    is-installed)
        APP="${1:-}"
        [ -n "$APP" ] && command -v wine >/dev/null 2>&1 || exit 1
        if [[ "$APP" == wine-desktop:* ]]; then
            [ -f "$APP_DIR/wine/Programs/${APP#wine-desktop:}" ] && exit 0
            exit 1
        fi
        IFS='|' read -r _ _ _ _ _ _ REL_EXE _ _ < <(app_spec "$APP")
        [ -f "$WINEPREFIX/drive_c/$REL_EXE" ] && exit 0
        exit 1
        ;;

    install|update)
        APP="${1:-}"
        [ -n "$APP" ] || { echo "Usage: wine-helper.sh install <appId>" >&2; exit 1; }
        ensure_prefix
        IFS='|' read -r REPO REGEX MODE NAME ICON CATS REL_EXE _ REL_DIR < <(app_spec "$APP")
        echo "Resolving latest official Windows installer for $NAME..."
        IFS=$'\t' read -r URL VER FNAME < <(gh_release "$REPO" "$REGEX")

        TMP_FILE="/tmp/cutefish-win-${APP}-${FNAME}"
        trap 'rm -f "$TMP_FILE"' EXIT
        echo "Downloading $NAME ($VER)..."
        curl -fL --connect-timeout 15 --max-time 600 -A "CutefishAppCenter/1.0" -o "$TMP_FILE" "$URL"

        echo "Installing $NAME into Wine prefix ($WINEPREFIX)..."
        case "$MODE" in
            nsis)
                wine "$TMP_FILE" /S
                ;;
            inno)
                wine "$TMP_FILE" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-
                ;;
            msi)
                wine msiexec /i "$TMP_FILE" /qn /norestart
                ;;
            zip)
                mkdir -p "$WINEPREFIX/drive_c/$REL_DIR"
                unzip -oq "$TMP_FILE" -d "$WINEPREFIX/drive_c/$REL_DIR"
                ;;
        esac
        wineserver -w >/dev/null 2>&1 || true

        EXE_FULL="$WINEPREFIX/drive_c/$REL_EXE"
        if [ ! -f "$EXE_FULL" ]; then
            echo "ERROR: Expected executable not found after install: $EXE_FULL" >&2
            exit 1
        fi

        ICON_PATH="$(resolve_icon_path "$ICON")"
        # Reuse Wine's extracted real app icon if available (e.g. WinDirStat), and remove
        # duplicate winemenubuilder .desktop entries so each Windows app appears only once in the menu.
        if [ -d "$APP_DIR/wine/Programs" ]; then
            while IFS= read -r -d '' dup; do
                if [ "$ICON" = "windows-11.png" ]; then
                    WINE_ICON=$(awk -F= '/^Icon=/{print $2; exit}' "$dup" || true)
                    [ -n "$WINE_ICON" ] && ICON_PATH="$WINE_ICON"
                fi
                rm -f "$dup"
            done < <(find "$APP_DIR/wine/Programs" -iname "*${NAME}*.desktop" -print0 2>/dev/null)
        fi
        DESKTOP="$APP_DIR/cutefish-win-${APP}.desktop"
        cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=${NAME}
Comment=Windows application via Wine
Exec=env WINEPREFIX="${WINEPREFIX}" WINEDEBUG=-all wine "${EXE_FULL}"
Icon=${ICON_PATH}
Categories=${CATS}
Terminal=false
StartupNotify=true
EOF
        update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
        record_installed "$APP" "$REPO" "$VER" "$EXE_FULL" "$NAME"
        echo "Installed $NAME ($VER) — shortcut added to system menu."
        ;;

    run-local)
        FILE="${1:-}"
        [ -n "$FILE" ] && [ -f "$FILE" ] || { echo "ERROR: File not found: $FILE" >&2; exit 1; }
        ensure_prefix
        LOWER=$(printf '%s' "$FILE" | tr '[:upper:]' '[:lower:]')
        if [[ "$LOWER" == *.msi ]]; then
            wine msiexec /i "$FILE"
        else
            wine "$FILE"
        fi
        wineserver -w >/dev/null 2>&1 || true
        update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
        ;;

    list-installed)
        command -v wine >/dev/null 2>&1 || exit 0
        python3 - "$STATE_FILE" "$APP_DIR" "$WINEPREFIX" <<'PY'
import json, os, sys

sf, app_dir, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
items = {}
seen_names = set()

if os.path.exists(sf):
    try:
        for app_id, info in json.load(open(sf)).items():
            exe = info.get("exe", "")
            if exe and not os.path.exists(exe):
                continue
            name = info.get("name") or app_id
            ver = str(info.get("version") or "Windows")
            items[app_id] = (name, ver)
            seen_names.add(name.lower())
    except Exception:
        pass

# Also discover apps installed manually via double-clicked .exe/.msi (Wine Start Menu shortcuts)
wine_prog = os.path.join(app_dir, "wine", "Programs")
if os.path.isdir(wine_prog):
    for root, _, files in os.walk(wine_prog):
        for fn in sorted(files):
            if not fn.endswith(".desktop"):
                continue
            low = fn.lower()
            if any(w in low for w in ("uninstall", "readme", "help", "manual", "website", "homepage", "license")):
                continue
            full = os.path.join(root, fn)
            name = fn[:-len(".desktop")]
            try:
                for line in open(full, errors="replace"):
                    if line.startswith("Name="):
                        name = line.split("=", 1)[1].strip()
                        break
            except Exception:
                pass
            if name.lower() in seen_names:
                continue
            rel = os.path.relpath(full, wine_prog)
            key = "wine-desktop:" + rel
            items[key] = (name, "Windows")
            seen_names.add(name.lower())

for app_id in sorted(items, key=lambda k: items[k][0].lower()):
    name, ver = items[app_id]
    print(f"windows\t{app_id}\t{ver}\t{name}")
PY
        ;;

    remove)
        APP="${1:-}"
        [ -n "$APP" ] || { echo "Usage: wine-helper.sh remove <appId>" >&2; exit 1; }
        if [[ "$APP" == wine-desktop:* ]]; then
            REL="${APP#wine-desktop:}"
            DESK="$APP_DIR/wine/Programs/$REL"
            if [ -f "$DESK" ]; then
                APP_PATH=$(awk -F= '/^Path=/{print $2; exit}' "$DESK" || true)
                APP_NAME=$(awk -F= '/^Name=/{print $2; exit}' "$DESK" || true)
                echo "Removing Windows app: ${APP_NAME:-$REL}..."
                if [ -n "$APP_PATH" ] && [[ "$APP_PATH" == "$WINEPREFIX/drive_c/Program Files"* ]] && [ -d "$APP_PATH" ]; then
                    for uninst in "$APP_PATH"/unins*.exe "$APP_PATH"/[Uu]ninstall*.exe; do
                        if [ -f "$uninst" ]; then
                            wine "$uninst" /S /VERYSILENT /NORESTART >/dev/null 2>&1 || true
                            wineserver -w >/dev/null 2>&1 || true
                            break
                        fi
                    done
                    rm -rf "$APP_PATH"
                fi
                rm -f "$DESK"
                # Remove matching folder in wine/Programs if empty or holds only Uninstall shortcut
                DESK_DIR="$(dirname "$DESK")"
                if [ "$DESK_DIR" != "$APP_DIR/wine/Programs" ] && [ -d "$DESK_DIR" ]; then
                    find "$DESK_DIR" -iname '*uninstall*.desktop' -delete 2>/dev/null || true
                    rmdir "$DESK_DIR" 2>/dev/null || true
                fi
            fi
            update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
            echo "Removed Windows app shortcut and files."
            exit 0
        fi
        IFS='|' read -r _ _ _ NAME _ _ _ REL_UNINST REL_DIR < <(app_spec "$APP")
        if command -v wine >/dev/null 2>&1 && [ -n "$REL_UNINST" ] && [ -f "$WINEPREFIX/drive_c/$REL_UNINST" ]; then
            echo "Running uninstaller for $NAME..."
            wine "$WINEPREFIX/drive_c/$REL_UNINST" /S /VERYSILENT /NORESTART >/dev/null 2>&1 || true
            wineserver -w >/dev/null 2>&1 || true
        fi
        [ -n "$REL_DIR" ] && rm -rf "$WINEPREFIX/drive_c/$REL_DIR"
        rm -f "$APP_DIR/cutefish-win-${APP}.desktop"
        if [ -d "$APP_DIR/wine/Programs" ]; then
            find "$APP_DIR/wine/Programs" -iname "*${NAME}*.desktop" -delete 2>/dev/null || true
        fi
        unrecord_installed "$APP"
        update-desktop-database "$APP_DIR" >/dev/null 2>&1 || true
        echo "Removed $NAME and cleaned system menu shortcut."
        ;;

    check-updates)
        command -v wine >/dev/null 2>&1 && [ -f "$STATE_FILE" ] || exit 0
        python3 - "$STATE_FILE" <<'PY'
import json, sys, urllib.request
data = json.load(open(sys.argv[1]))
ua = {"User-Agent": "CutefishAppCenter/1.0"}
for app, info in data.items():
    repo = info.get("repo", "")
    old_ver = info.get("version", "")
    if not repo or not old_ver:
        continue
    try:
        req = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases/latest", headers=ua)
        with urllib.request.urlopen(req, timeout=8) as r:
            d = json.load(r)
        new_ver = d.get("tag_name", "")
        if new_ver and new_ver != old_ver:
            print(f"windows\t{app}\t{old_ver}\t{new_ver}")
    except Exception:
        pass
PY
        ;;

    *)
        echo "Usage: wine-helper.sh {status|is-installed|install|remove|update|check-updates}" >&2
        exit 1
        ;;
esac
