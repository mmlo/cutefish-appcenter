#!/bin/bash
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Cutefish App Center — Portable AppImage lifecycle helper (Arch Linux & Debian)
# Manages ~/Applications/*.AppImage, extracts .desktop/icon metadata, handles FUSE3-only
# systems (like Debian 13 Trixie) automatically via APPIMAGE_EXTRACT_AND_RUN=1 when libfuse.so.2
# is absent, and tracks AppImageHub / GitHub release updates.

set -euo pipefail

CMD="${1:-}"
ARG2="${2:-}"

STATE_DIR="$HOME/.local/share/cutefish-appimage"
STATE_FILE="$STATE_DIR/installed.json"
APPS_DIR="$HOME/Applications"
ICONS_DIR="$STATE_DIR/icons"
DESKTOP_DIR="$HOME/.local/share/applications"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/cutefish/appcenter"
HUB_FEED="$CACHE_DIR/appimagehub-v1.json"

mkdir -p "$STATE_DIR" "$APPS_DIR" "$ICONS_DIR" "$DESKTOP_DIR" "$CACHE_DIR"

has_fuse2() {
    if command -v ldconfig >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -q 'libfuse\.so\.2'; then
        return 0
    fi
    for p in /lib/x86_64-linux-gnu/libfuse.so.2 /usr/lib/x86_64-linux-gnu/libfuse.so.2 /usr/lib/libfuse.so.2 /lib/libfuse.so.2; do
        [ -e "$p" ] && return 0
    done
    return 1
}

# Built-in curated GitHub repository fallback for popular AppImages
curated_github_repo() {
    case "$1" in
        obsidian|Obsidian)               echo "obsidianmd/obsidian-releases" ;;
        localsend|LocalSend)             echo "localsend/localsend" ;;
        krita|Krita)                     echo "KDE/krita" ;;
        appflowy|AppFlowy)               echo "AppFlowy-IO/AppFlowy" ;;
        logseq|Logseq)                   echo "logseq/logseq" ;;
        freecad|FreeCAD)                 echo "FreeCAD/FreeCAD" ;;
        shotcut|Shotcut)                 echo "mltframework/shotcut" ;;
        audacity|Audacity)               echo "audacity/audacity" ;;
        losslesscut|LosslessCut)         echo "mifi/lossless-cut" ;;
        beekeeper-studio|BeekeeperStudio) echo "beekeeper-studio/beekeeper-studio" ;;
        bruno|Bruno)                     echo "usebruno/bruno" ;;
        superslicer|SuperSlicer)         echo "supermerill/SuperSlicer" ;;
        cura|UltiMaker-Cura|Cura)        echo "Ultimaker/Cura" ;;
        nextcloud|Nextcloud)             echo "nextcloud-releases/desktop" ;;
        vesktop|Vesktop)                 echo "Vencord/Vesktop" ;;
        joplin|Joplin)                   echo "laurent22/joplin" ;;
        freetube|FreeTube)               echo "FreeTubeApp/FreeTube" ;;
        zen-browser|ZenBrowser)          echo "zen-browser/desktop" ;;
        standardnotes|StandardNotes)     echo "standardnotes/app" ;;
        cherry-studio|CherryStudio)      echo "CherryHQ/cherry-studio" ;;
        *) return 1 ;;
    esac
}

resolve_download_spec() {
    # Resolves an AppImage id/name into: url\tversion\tdisplay_name\trepo
    local id="$1"
    python3 - "$id" "$HUB_FEED" "$(curated_github_repo "$id" 2>/dev/null || true)" <<'PY'
import json, os, re, subprocess, sys

app_id, hub_path, curated_repo = sys.argv[1], sys.argv[2], sys.argv[3].strip()

def find_hub_entry():
    if not os.path.isfile(hub_path):
        return None
    try:
        data = json.load(open(hub_path, encoding="utf-8"))
        items = data.get("items") if isinstance(data, dict) else data
        if not isinstance(items, list):
            return None
        ql = app_id.lower()
        for it in items:
            if not isinstance(it, dict):
                continue
            name = str(it.get("name") or "")
            slug = re.sub(r"[^a-z0-9._-]+", "-", name.lower()).strip("-")
            if slug == ql or name.lower() == ql:
                return it
    except Exception:
        pass
    return None

entry = find_hub_entry()
repo = curated_repo
display = app_id
if entry:
    display = str(entry.get("name") or app_id)
    if not repo:
        for link in (entry.get("links") or []):
            if isinstance(link, dict) and link.get("type") == "GitHub":
                u = str(link.get("url") or "")
                m = re.match(r"https?://github\.com/([^/]+/[^/]+?)(?:\.git|/|$)", u)
                if m:
                    repo = m.group(1)
                    break

if not repo:
    # Direct URL fallback if feed carries Download link
    if entry:
        for link in (entry.get("links") or []):
            if isinstance(link, dict) and link.get("type") == "Download":
                u = str(link.get("url") or "")
                if u.endswith(".AppImage"):
                    print(f"{u}\tlatest\t{display}\t")
                    sys.exit(0)
    sys.exit(f"Could not find an AppImage source or GitHub repository for '{app_id}'.")

api_url = f"https://api.github.com/repos/{repo}/releases/latest"
p = subprocess.run(
    ["curl", "-fsSL", "--connect-timeout", "8", "--max-time", "20",
     "-H", "Accept: application/vnd.github+json", "-A", "CutefishAppCenter/2.0", api_url],
    capture_output=True, text=True
)
if p.returncode != 0 or not p.stdout.strip():
    sys.exit(f"Failed to query GitHub releases for {repo}")

rel = json.loads(p.stdout)
tag = str(rel.get("tag_name") or "latest")
assets = rel.get("assets") or []

candidates = []
for a in assets:
    name = str(a.get("name") or "")
    url = str(a.get("browser_download_url") or "")
    nl = name.lower()
    if not nl.endswith(".appimage") or nl.endswith(".zsync"):
        continue
    if any(bad in nl for bad in ("arm64", "aarch64", "armv7", "i386", "i686", "32bit")):
        continue
    score = 2
    if "x86_64" in nl or "amd64" in nl or "x64" in nl:
        score = 0
    elif "linux" in nl:
        score = 1
    candidates.append((score, len(name), url, name))

if not candidates:
    sys.exit(f"No x86_64 .AppImage asset found in {repo} ({tag}).")

candidates.sort(key=lambda x: (x[0], x[1]))
best_url = candidates[0][2]
print(f"{best_url}\t{tag}\t{display}\t{repo}")
PY
}

integrate_local_appimage() {
    local src_path="$1"
    local app_id="${2:-}"
    local version="${3:-local}"
    local display_name="${4:-}"
    local gh_repo="${5:-}"

    [ -f "$src_path" ] || { echo "ERROR: File not found: $src_path" >&2; return 1; }
    local abs_src
    abs_src="$(readlink -f "$src_path" 2>/dev/null || echo "$src_path")"
    local base_fn
    base_fn="$(basename "$abs_src")"

    if [ -z "$app_id" ]; then
        app_id=$(echo "${base_fn%.AppImage}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9._-]+/-/g; s/^-+|-+$//g')
        [ -n "$app_id" ] || app_id="appimage-$(date +%s)"
    fi

    local target_file="$APPS_DIR/${app_id}.AppImage"
    if [ "$abs_src" != "$target_file" ]; then
        echo "==> Installing to $target_file..."
        cp -f "$abs_src" "$target_file"
    fi
    chmod 755 "$target_file"

    # Extract desktop entry & icon safely inside temp workspace (never needs FUSE mount)
    local tmp_ext
    tmp_ext="$(mktemp -d /tmp/cutefish-appimage-XXXXXX)"
    trap 'rm -rf "$tmp_ext"' RETURN

    echo "==> Extracting icon and desktop metadata..."
    (
        cd "$tmp_ext"
        APPIMAGE_EXTRACT_AND_RUN=1 timeout 25 "$target_file" --appimage-extract >/dev/null 2>&1 || true
    )

    local ext_root="$tmp_ext/squashfs-root"
    local ext_desktop=""
    local ext_icon=""
    local ext_categories="Utility;"
    if [ -d "$ext_root" ]; then
        ext_desktop=$(find "$ext_root" -maxdepth 2 -name "*.desktop" -print | head -n 1 || true)
        if [ -n "$ext_desktop" ] && [ -f "$ext_desktop" ]; then
            if [ -z "$display_name" ]; then
                display_name=$(grep -m1 '^Name=' "$ext_desktop" | cut -d= -f2- || true)
            fi
            local cats
            cats=$(grep -m1 '^Categories=' "$ext_desktop" | cut -d= -f2- || true)
            [ -n "$cats" ] && ext_categories="$cats"
        fi
        # Find highest-res icon or .DirIcon
        for cand in "$ext_root/.DirIcon" \
                    $(find "$ext_root" -maxdepth 4 -type f \( -name "*.svg" -o -name "*.png" \) 2>/dev/null | grep -E '256x256|512x512|128x128|scalable|\.png$|\.svg$' | head -n 5); do
            if [ -f "$cand" ] && [ -s "$cand" ]; then
                ext_icon="$cand"
                break
            fi
        done
    fi

    if [ -z "$display_name" ]; then
        display_name="${base_fn%.AppImage}"
    fi

    local final_icon="application-x-executable"
    if [ -n "$ext_icon" ] && [ -f "$ext_icon" ]; then
        local ext_sfx="png"
        case "$ext_icon" in
            *.svg) ext_sfx="svg" ;;
        esac
        final_icon="$ICONS_DIR/${app_id}.${ext_sfx}"
        cp -f "$ext_icon" "$final_icon"
    fi

    local exec_line="\"$target_file\""
    if ! has_fuse2; then
        echo "Note: libfuse2 not detected — configuring AppImage with APPIMAGE_EXTRACT_AND_RUN=1."
        exec_line="env APPIMAGE_EXTRACT_AND_RUN=1 \"$target_file\""
    fi

    local desktop_path="$DESKTOP_DIR/cutefish-appimage-${app_id}.desktop"
    cat > "$desktop_path" <<DESK
[Desktop Entry]
Type=Application
Name=${display_name}
Comment=${display_name} (AppImage)
Exec=${exec_line} %U
Icon=${final_icon}
Categories=${ext_categories}
StartupNotify=true
Terminal=false
DESK
    chmod 644 "$desktop_path"
    update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true

    python3 - "$STATE_FILE" "$app_id" "$display_name" "$version" "$target_file" "$desktop_path" "$final_icon" "$gh_repo" <<'PY'
import json, os, sys
sf, aid, name, ver, fpath, dpath, ipath, repo = sys.argv[1:]
data = {}
if os.path.isfile(sf):
    try:
        data = json.load(open(sf, encoding="utf-8"))
    except Exception:
        data = {}
data[aid] = {
    "id": aid,
    "name": name,
    "version": ver,
    "file": fpath,
    "desktop": dpath,
    "icon": ipath,
    "repo": repo,
}
with open(sf + ".tmp", "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
os.replace(sf + ".tmp", sf)
PY
    echo "Installed AppImage: $display_name ($version) -> $target_file"
}

case "$CMD" in
    install-local)
        [ -n "$ARG2" ] || { echo "Usage: appimage-helper.sh install-local <file.AppImage>" >&2; exit 1; }
        integrate_local_appimage "$ARG2"
        ;;

    install)
        [ -n "$ARG2" ] || { echo "Usage: appimage-helper.sh install <id>" >&2; exit 1; }
        echo "==> Resolving AppImage download for '$ARG2'..."
        IFS=$'\t' read -r DL_URL DL_VER DL_NAME DL_REPO < <(resolve_download_spec "$ARG2")
        echo "==> Downloading $DL_NAME ($DL_VER)..."
        echo "    URL: $DL_URL"
        TMP_IMG=$(mktemp /tmp/cutefish-dl-XXXXXX.AppImage)
        trap 'rm -f "$TMP_IMG"' EXIT
        curl -fL --connect-timeout 15 --max-time 600 --progress-bar -o "$TMP_IMG" "$DL_URL"
        integrate_local_appimage "$TMP_IMG" "$ARG2" "$DL_VER" "$DL_NAME" "$DL_REPO"
        ;;

    remove)
        [ -n "$ARG2" ] || { echo "Usage: appimage-helper.sh remove <id>" >&2; exit 1; }
        python3 - "$STATE_FILE" "$APPS_DIR" "$ICONS_DIR" "$DESKTOP_DIR" "$ARG2" <<'PY'
import json, os, sys
sf, apps_dir, icons_dir, desk_dir, aid = sys.argv[1:]
data = {}
if os.path.isfile(sf):
    try:
        data = json.load(open(sf, encoding="utf-8"))
    except Exception:
        data = {}
info = data.pop(aid, None)
paths = []
if info:
    for k in ("file", "desktop", "icon"):
        p = info.get(k, "")
        if p and (p.startswith(apps_dir) or p.startswith(desk_dir) or p.startswith(icons_dir)):
            paths.append(p)
if aid.startswith("local:"):
    fn = aid[6:]
    paths.append(os.path.join(apps_dir, fn))
else:
    paths.append(os.path.join(apps_dir, f"{aid}.AppImage"))
    paths.append(os.path.join(desk_dir, f"cutefish-appimage-{aid}.desktop"))
for p in paths:
    if p and os.path.isfile(p):
        try:
            os.remove(p)
            print("Removed:", p)
        except OSError as e:
            print("Warning:", e)
with open(sf + ".tmp", "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
os.replace(sf + ".tmp", sf)
PY
        update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true
        echo "Removed AppImage '$ARG2'."
        ;;

    list-installed)
        python3 - "$STATE_FILE" "$APPS_DIR" <<'PY'
import glob, json, os, sys
sf, apps_dir = sys.argv[1:]
seen_files = set()
if os.path.isfile(sf):
    try:
        data = json.load(open(sf, encoding="utf-8"))
        for aid, info in sorted(data.items()):
            fpath = info.get("file", "")
            if fpath and os.path.isfile(fpath):
                seen_files.add(os.path.realpath(fpath))
                ver = info.get("version") or "local"
                name = info.get("name") or aid
                print(f"appimage\t{aid}\t{ver}\t{name}")
    except Exception:
        pass
if os.path.isdir(apps_dir):
    for p in sorted(glob.glob(os.path.join(apps_dir, "*.AppImage"))):
        rp = os.path.realpath(p)
        if rp not in seen_files:
            fn = os.path.basename(p)
            print(f"appimage\tlocal:{fn}\tlocal\t{fn[:-9]}")
PY
        ;;

    check-updates)
        [ -f "$STATE_FILE" ] || exit 0
        python3 - "$STATE_FILE" <<'PY'
import json, subprocess, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for aid, info in sorted(data.items()):
    repo = info.get("repo", "")
    cur = info.get("version", "")
    if not repo or not cur or cur == "local":
        continue
    url = f"https://api.github.com/repos/{repo}/releases/latest"
    p = subprocess.run(["curl", "-fsSL", "--connect-timeout", "3", "--max-time", "5", "-A", "CutefishAppCenter/2.0", url],
                       capture_output=True, text=True)
    if p.returncode == 0 and p.stdout.strip():
        try:
            tag = json.loads(p.stdout).get("tag_name", "")
            if tag and tag != cur:
                print(f"appimage\t{aid}\t{cur}\t{tag}")
        except Exception:
            pass
PY
        ;;

    update)
        [ -n "$ARG2" ] || { echo "Usage: appimage-helper.sh update <id>" >&2; exit 1; }
        exec "$0" install "$ARG2"
        ;;

    *)
        echo "Usage: appimage-helper.sh {install-local <file>|install <id>|remove <id>|list-installed|check-updates|update <id>}" >&2
        exit 1
        ;;
esac
