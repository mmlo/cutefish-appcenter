#!/bin/bash
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Debian backend runner invoked by Cutefish App Center.
# Failures propagate so InstallDialog displays accurate status and logs.
set -euo pipefail

KEY="${1:-}"
ARG2="${2:-}"
ARG3="${3:-}"
ARG4="${4:-}"
ARG5="${5:-}"
ARG6="${6:-}"
EXTRAS="$(cd "$(dirname "$0")" && pwd)"

run_root() {
    if [ "${EUID:-$(id -u)}" -eq 0 ]; then
        "$EXTRAS/apt-wrapper.sh" "$@"
    elif command -v sudo >/dev/null 2>&1 && sudo -n "$EXTRAS/apt-wrapper.sh" "$@" 2>/dev/null; then
        return 0
    elif command -v pkexec >/dev/null 2>&1; then
        pkexec "$EXTRAS/apt-wrapper.sh" "$@"
    else
        echo "ERROR: Neither pkexec nor passwordless sudo is available to elevate privileges." >&2
        return 1
    fi
}

valid_pkg_name() {
    local name="$1"
    [[ -n "$name" && "$name" =~ ^[a-zA-Z0-9@._/+-]+$ && "$name" != *..* && "$name" != -* ]]
}

apt_install() { run_root install "$@"; }

apt_remove() {
    local pkg="$1"
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
        run_root remove "$pkg"
    else
        echo "Not installed: $pkg"
    fi
}

install_deb_url() {
    local url="$1"
    local tmp_deb
    tmp_deb=$(mktemp /tmp/cutefish-deb-XXXXXX.deb)
    trap 'rm -f "$tmp_deb"' RETURN
    echo "==> Downloading $url ..."
    curl -fL --connect-timeout 15 --max-time 600 --progress-bar -o "$tmp_deb" "$url"
    run_root install-deb "$tmp_deb"
}

ensure_flatpak_ready() {
    if ! command -v flatpak >/dev/null 2>&1; then
        echo "==> Flatpak not found; installing flatpak and configuring Flathub..."
        run_root setup-flatpak
    else
        flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo 2>/dev/null || true
    fi
}

flatpak_install() {
    local app_id="$1"
    ensure_flatpak_ready
    if flatpak remotes --system --columns=name 2>/dev/null | grep -qx "flathub"; then
        flatpak install -y --noninteractive --system flathub "$app_id"
    else
        flatpak install -y --noninteractive --user flathub "$app_id"
    fi
}

flatpak_remove() {
    local app_id="$1"
    command -v flatpak >/dev/null 2>&1 || { echo "Flatpak not installed."; return 0; }
    flatpak uninstall -y --noninteractive "$app_id"
}

flatpak_update() {
    local app_id="$1"
    command -v flatpak >/dev/null 2>&1 || return 0
    flatpak update -y --noninteractive "$app_id"
}

npm_install() { run_root npm-install "$1"; }

npm_remove() {
    if command -v npm >/dev/null 2>&1 && npm ls -g "$1" >/dev/null 2>&1; then
        run_root npm-remove "$1"
    else
        echo "Not installed: $1"
    fi
}

case "$KEY" in
    # ─────────────── Curated Browsers (Debian APT / official .deb) ───────────────
    browser-chromium)         apt_install chromium ;;
    browser-chromium-remove)  apt_remove chromium ;;

    browser-firefox)
        if apt-cache show firefox >/dev/null 2>&1; then
            apt_install firefox
        else
            apt_install firefox-esr
        fi
        ;;
    browser-firefox-remove)
        apt_remove firefox
        apt_remove firefox-esr
        ;;

    browser-chrome)           install_deb_url "https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb" ;;
    browser-chrome-remove)    apt_remove google-chrome-stable ;;

    browser-brave)            flatpak_install com.brave.Browser ;;
    browser-brave-remove)     flatpak_remove com.brave.Browser ;;

    browser-opera)            flatpak_install com.opera.Opera ;;
    browser-opera-remove)     flatpak_remove com.opera.Opera ;;

    browser-edge)             install_deb_url "https://go.microsoft.com/fwlink?linkid=2149051&brand=M102" ;;
    browser-edge-remove)      apt_remove microsoft-edge-stable ;;

    browser-vivaldi)          install_deb_url "https://downloads.vivaldi.com/stable/vivaldi-stable_amd64.deb" ;;
    browser-vivaldi-remove)   apt_remove vivaldi-stable ;;

    # ─────────────── Curated AI ───────────────
    ai-chatgpt)               apt_install flatpak || true; "$EXTRAS/appimage-helper.sh" install cherry-studio ;;
    ai-chatgpt-remove)        "$EXTRAS/appimage-helper.sh" remove cherry-studio ;;

    ai-claude-desktop)        "$EXTRAS/appimage-helper.sh" install cherry-studio ;;
    ai-claude-desktop-remove) "$EXTRAS/appimage-helper.sh" remove cherry-studio ;;

    ai-claude-cli)            npm_install @anthropic-ai/claude-code ;;
    ai-claude-cli-remove)     npm_remove @anthropic-ai/claude-code ;;

    ai-grok)
        [ -x "$HOME/.grok/bin/grok" ] || curl -fsSL https://x.ai/cli/install.sh | bash
        ;;
    ai-grok-remove)
        rm -f "$HOME/.grok/bin/grok" "$HOME/.grok/bin/agent" "$HOME/.local/bin/grok" 2>/dev/null || true
        ;;

    ai-opencode)              npm_install opencode-ai ;;
    ai-opencode-remove)       npm_remove opencode-ai ;;

    ai-codex-cli)             npm_install @openai/codex ;;
    ai-codex-cli-remove)      npm_remove @openai/codex ;;

    ai-agy)
        [ -x "$HOME/.local/bin/agy" ] || curl -fsSL https://antigravity.google/cli/install.sh | bash
        ;;
    ai-agy-remove)
        rm -f "$HOME/.local/bin/agy" 2>/dev/null || true
        ;;

    ai-antigravity)
        URL='https://storage.googleapis.com/antigravity-public/antigravity-hub/2.36.0-5596661662220288/linux-x64/Antigravity.tar.gz'
        TMP_TGZ=$(mktemp /tmp/Antigravity-XXXXXX.tar.gz)
        trap 'rm -f "$TMP_TGZ"' EXIT
        curl -fsSL -o "$TMP_TGZ" "$URL"
        run_root install-antigravity "$TMP_TGZ"
        ;;
    ai-antigravity-remove)
        run_root remove-antigravity
        ;;

    ai-antigravity-ide)
        URL='https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.9.0-4671306730438656/linux-x64/Antigravity%20IDE.tar.gz'
        TMP_TGZ=$(mktemp /tmp/Antigravity-IDE-XXXXXX.tar.gz)
        trap 'rm -f "$TMP_TGZ"' EXIT
        curl -fsSL -o "$TMP_TGZ" "$URL"
        run_root install-antigravity-ide "$TMP_TGZ"
        ;;
    ai-antigravity-ide-remove)
        run_root remove-antigravity-ide
        ;;

    # ─────────────── Curated Tools ───────────────
    tools-1password)          install_deb_url "https://downloads.1password.com/linux/debian/amd64/stable/1password-latest.deb" ;;
    tools-1password-remove)   apt_remove 1password ;;

    tools-vscode)             install_deb_url "https://code.visualstudio.com/sha/download?build=stable&os=linux-deb-x64" ;;
    tools-vscode-remove)      apt_remove code ;;

    tools-docker)
        apt_install docker.io docker-compose
        run_root docker-setup "$USER"
        echo "Note: log out and back in for docker group membership to take effect."
        ;;
    tools-docker-remove)
        apt_remove docker-compose
        apt_remove docker.io
        ;;

    tools-telegram)           apt_install telegram-desktop ;;
    tools-telegram-remove)    apt_remove telegram-desktop ;;

    tools-discord)            install_deb_url "https://discord.com/api/download?platform=linux&format=deb" ;;
    tools-discord-remove)     apt_remove discord ;;

    tools-spotify)            flatpak_install com.spotify.Client ;;
    tools-spotify-remove)     flatpak_remove com.spotify.Client ;;

    tools-vlc)                apt_install vlc ;;
    tools-vlc-remove)         apt_remove vlc ;;

    tools-libreoffice)        apt_install libreoffice ;;
    tools-libreoffice-remove) apt_remove libreoffice ;;

    tools-gimp)               apt_install gimp ;;
    tools-gimp-remove)        apt_remove gimp ;;

    tools-obs)                apt_install obs-studio ;;
    tools-obs-remove)         apt_remove obs-studio ;;

    tools-steam)              flatpak_install com.valvesoftware.Steam ;;
    tools-steam-remove)       flatpak_remove com.valvesoftware.Steam ;;

    tools-xournalpp)          apt_install xournalpp ;;
    tools-xournalpp-remove)   apt_remove xournalpp ;;

    tools-rnote)              flatpak_install com.github.flxzt.rnote ;;
    tools-rnote-remove)       flatpak_remove com.github.flxzt.rnote ;;

    tools-localsend)
        ls_url=$(curl -fsSL https://api.github.com/repos/localsend/localsend/releases/latest 2>/dev/null | \
            grep -oE 'https://[^"]+linux-x86-64\.deb' | head -n1 || true)
        [ -n "$ls_url" ] || ls_url="https://github.com/localsend/localsend/releases/download/v1.19.0/LocalSend-1.19.0-linux-x86-64.deb"
        install_deb_url "$ls_url"
        ;;
    tools-localsend-remove)   apt_remove localsend ;;

    # ─────────────── Compatibility Runtimes ───────────────
    compat-flatpak)
        run_root setup-flatpak
        ;;
    compat-flatpak-remove)
        apt_remove flatpak
        ;;

    compat-reef)
        run_root setup-reef
        ;;
    compat-reef-remove)
        run_root remove-reef
        ;;

    compat-waydroid)
        run_root waydroid-setup
        run_root register-apk-mime
        gio mime application/vnd.android.package-archive cutefish-apk-installer.desktop >/dev/null 2>&1 || true
        echo "Waydroid installed and initialized! Double-click any .apk or install Android apps below."
        ;;
    compat-waydroid-remove)
        waydroid session stop 2>/dev/null || true
        run_root waydroid-remove
        run_root unregister-apk-mime
        [ -f "$HOME/.config/mimeapps.list" ] && sed -i '/cutefish-apk-installer\.desktop/d' "$HOME/.config/mimeapps.list" || true
        rm -f "$HOME/.local/share/applications"/waydroid.*.desktop 2>/dev/null || true
        rm -rf "$HOME/.local/share/cutefish-android" "$HOME/.local/share/waydroid" 2>/dev/null || true
        update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
        ;;

    compat-wine)
        apt_install wine winetricks cabextract unzip
        WINEPREFIX="$HOME/.local/share/cutefish-windows/prefix" WINEDEBUG=-all wineboot --init >/dev/null 2>&1 || true
        WINEPREFIX="$HOME/.local/share/cutefish-windows/prefix" wineserver -w >/dev/null 2>&1 || true
        run_root register-exe-mime
        for m in application/x-ms-dos-executable application/vnd.microsoft.portable-executable application/x-msdownload application/x-dosexec application/x-msi; do
            gio mime "$m" cutefish-exe-runner.desktop >/dev/null 2>&1 || true
        done
        echo "Wine & Winetricks installed! Double-click any .exe/.msi or install Windows apps below."
        ;;
    compat-wine-remove)
        apt_remove winetricks
        apt_remove wine
        run_root unregister-exe-mime
        [ -f "$HOME/.config/mimeapps.list" ] && sed -i '/cutefish-exe-runner\.desktop/d' "$HOME/.config/mimeapps.list" || true
        rm -f "$HOME/.local/share/applications"/cutefish-win-*.desktop 2>/dev/null || true
        rm -rf "$HOME/.local/share/applications/wine" "$HOME/.local/share/cutefish-windows" 2>/dev/null || true
        update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
        ;;

    compat-bottles)           flatpak_install com.usebottles.bottles ;;
    compat-bottles-remove)    flatpak_remove com.usebottles.bottles ;;

    # ─────────────── Declarative Queries & Metadata ───────────────
    featured-apt|featured-native)
        "$EXTRAS/appmeta-helper.py" featured-apt "$ARG2"
        exit 0
        ;;

    search-apt|search-native)
        "$EXTRAS/appmeta-helper.py" search-apt "$ARG2" "$ARG3"
        exit 0
        ;;

    featured-flatpak|featured-community)
        "$EXTRAS/appmeta-helper.py" featured-flatpak "$ARG2"
        exit 0
        ;;

    search-flatpak|search-community)
        "$EXTRAS/appmeta-helper.py" search-flatpak "$ARG2" "$ARG3"
        exit 0
        ;;

    search-appimage)
        "$EXTRAS/appmeta-helper.py" search-appimage "$ARG2" "$ARG3"
        exit 0
        ;;

    search-macos)
        "$EXTRAS/appmeta-helper.py" search-macos "$ARG2" "$ARG3"
        exit 0
        ;;

    app-details)
        "$EXTRAS/appmeta-helper.py" details "$ARG2" "$ARG3" "$ARG4"
        exit 0
        ;;

    launch)
        "$EXTRAS/launch-app.py" "$ARG2" "$ARG3" "$ARG4"
        exit $?
        ;;

    repo-list)
        "$EXTRAS/repo-helper.py" list
        exit 0
        ;;

    repo-benchmark)
        "$EXTRAS/repo-helper.py" benchmark-mirrors "$ARG2"
        exit 0
        ;;

    repo-sync)
        run_root sync
        ;;

    repo-set-component)
        run_root repo-set-component "$ARG2" "$ARG3"
        ;;

    repo-toggle)
        run_root repo-toggle "$ARG2" "$ARG3"
        ;;

    repo-add)
        run_root repo-add "$ARG2" "$ARG3" "$ARG4" "$ARG5" "$ARG6"
        ;;

    repo-remove)
        run_root repo-remove "$ARG2"
        ;;

    mirror-set)
        run_root mirror-set "${@:2}"
        ;;

    flatpak-remote-toggle)
        if [ "${ARG4:-}" = "user" ]; then
            if [ "$ARG3" = "enable" ]; then
                flatpak remote-modify --user --enable "$ARG2"
            else
                flatpak remote-modify --user --disable "$ARG2"
            fi
        else
            run_root flatpak-remote-toggle "$ARG2" "$ARG3"
        fi
        ;;

    flatpak-remote-add)
        run_root flatpak-remote-add "$ARG2" "$ARG3"
        ;;

    flatpak-remote-remove)
        if [ "${ARG3:-}" = "user" ]; then
            flatpak remote-delete --user --force "$ARG2"
        else
            run_root flatpak-remote-remove "$ARG2"
        fi
        ;;

    list-installed)
        # source\tid\tversion\tdisplay_name
        [ -x "$EXTRAS/waydroid-helper.sh" ] && "$EXTRAS/waydroid-helper.sh" list-installed 2>/dev/null || true
        [ -x "$EXTRAS/wine-helper.sh" ] && "$EXTRAS/wine-helper.sh" list-installed 2>/dev/null || true
        [ -x "$EXTRAS/reef-helper.sh" ] && "$EXTRAS/reef-helper.sh" list-installed 2>/dev/null || true
        [ -x "$EXTRAS/appimage-helper.sh" ] && "$EXTRAS/appimage-helper.sh" list-installed 2>/dev/null || true
        if command -v flatpak >/dev/null 2>&1; then
            flatpak list --app --columns=application,version,name 2>/dev/null | \
                awk -F'\t' 'NF>=1 && $1!="" {printf "flatpak\t%s\t%s\t%s\n", $1, ($2==""?"latest":$2), ($3==""?$1:$3)}' || true
        fi
        dpkg-query -W -f='apt\t${Package}\t${Version}\t${Package}\n' 2>/dev/null || true
        exit 0
        ;;

    check-updates)
        # Prints tab-separated lines: source\tname\told_version\tnew_version
        python3 - <<'PY' 2>/dev/null || true
import re, subprocess
p = subprocess.run(["apt", "list", "--upgradable"], capture_output=True, text=True, timeout=20,
                   env={"LANG": "C", "LC_ALL": "C", "PATH": "/usr/bin:/bin"})
for line in p.stdout.splitlines():
    if "/" not in line or line.startswith("Listing"):
        continue
    m = re.match(r"^(\S+?)/\S+\s+(\S+)\s+\S+\s+\[upgradable from:\s*([^\]]+)\]", line)
    if m:
        print(f"apt\t{m.group(1)}\t{m.group(3)}\t{m.group(2)}")
PY
        if command -v flatpak >/dev/null 2>&1; then
            flatpak remote-ls --updates --columns=application,version 2>/dev/null | \
                awk -F'\t' '$1!="" {printf "flatpak\t%s\tinstalled\t%s\n", $1, ($2==""?"latest":$2)}' || true
        fi
        if command -v npm >/dev/null 2>&1; then
            python3 - <<'PY' 2>/dev/null || true
import json, subprocess
p = subprocess.run(["npm", "outdated", "-g", "--json"], capture_output=True, text=True, timeout=20)
if p.stdout.strip():
    for name, info in sorted(json.loads(p.stdout).items()):
        cur, lat = info.get("current", "?"), info.get("latest", "?")
        if cur and lat and cur != lat:
            print(f"npm\t{name}\t{cur}\t{lat}")
PY
        fi
        [ -x "$EXTRAS/waydroid-helper.sh" ] && "$EXTRAS/waydroid-helper.sh" check-updates 2>/dev/null || true
        [ -x "$EXTRAS/wine-helper.sh" ] && "$EXTRAS/wine-helper.sh" check-updates 2>/dev/null || true
        [ -x "$EXTRAS/reef-helper.sh" ] && "$EXTRAS/reef-helper.sh" check-updates 2>/dev/null || true
        [ -x "$EXTRAS/appimage-helper.sh" ] && "$EXTRAS/appimage-helper.sh" check-updates 2>/dev/null || true
        exit 0
        ;;

    system-update)
        echo "==> Updating official Debian APT packages..."
        run_root upgrade
        if command -v flatpak >/dev/null 2>&1; then
            echo ""
            echo "==> Updating Flatpak applications..."
            flatpak update -y --noninteractive || true
        fi
        if command -v npm >/dev/null 2>&1; then
            echo ""
            echo "==> Checking global npm CLIs..."
            for pkg in @anthropic-ai/claude-code opencode-ai @openai/codex; do
                if npm ls -g --depth=0 "$pkg" >/dev/null 2>&1; then
                    echo "  -> Updating $pkg..."
                    run_root npm-install "$pkg@latest"
                fi
            done
        fi
        for helper_spec in "waydroid-helper.sh:Android" "wine-helper.sh:Windows" "reef-helper.sh:macOS" "appimage-helper.sh:AppImage"; do
            h="${helper_spec%%:*}"
            lbl="${helper_spec#*:}"
            if [ -x "$EXTRAS/$h" ]; then
                while IFS=$'\t' read -r _src app _old _new; do
                    [ -n "$app" ] || continue
                    echo ""
                    echo "==> Updating $lbl app: $app..."
                    "$EXTRAS/$h" update "$app" || true
                done < <("$EXTRAS/$h" check-updates 2>/dev/null || true)
            fi
        done
        ;;

    update-pkg)
        valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
        case "$ARG2" in
            apt)      apt_install "$ARG3" ;;
            flatpak)  flatpak_update "$ARG3" ;;
            npm)      run_root npm-install "$ARG3@latest" ;;
            android)  "$EXTRAS/waydroid-helper.sh" update "$ARG3" ;;
            windows)  "$EXTRAS/wine-helper.sh" update "$ARG3" ;;
            macos)    "$EXTRAS/reef-helper.sh" update "$ARG3" ;;
            appimage) "$EXTRAS/appimage-helper.sh" update "$ARG3" ;;
            *)        echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    install-pkg)
        valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
        case "$ARG2" in
            apt)      apt_install "$ARG3" ;;
            flatpak)  flatpak_install "$ARG3" ;;
            npm)      npm_install "$ARG3" ;;
            android)  "$EXTRAS/waydroid-helper.sh" install "$ARG3" "$ARG4" "$ARG5" "$ARG6" ;;
            windows)  "$EXTRAS/wine-helper.sh" install "$ARG3" ;;
            macos)
                if [ ! -x /usr/bin/reef ]; then
                    echo "==> Installing Cutefish Reef runtime first..."
                    run_root setup-reef
                fi
                "$EXTRAS/reef-helper.sh" install "$ARG3"
                ;;
            appimage) "$EXTRAS/appimage-helper.sh" install "$ARG3" ;;
            *)        echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    remove-pkg)
        case "$ARG2" in
            apt)
                valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
                apt_remove "$ARG3"
                ;;
            flatpak)
                valid_pkg_name "$ARG3" || { echo "Invalid Flatpak ID: $ARG3" >&2; exit 1; }
                flatpak_remove "$ARG3"
                ;;
            npm)
                valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
                npm_remove "$ARG3"
                ;;
            android)
                valid_pkg_name "$ARG3" || { echo "Invalid Android package: $ARG3" >&2; exit 1; }
                "$EXTRAS/waydroid-helper.sh" remove "$ARG3"
                ;;
            windows)
                [[ -n "$ARG3" && "$ARG3" != *..* ]] || { echo "Invalid Windows app: $ARG3" >&2; exit 1; }
                "$EXTRAS/wine-helper.sh" remove "$ARG3"
                ;;
            macos)
                [[ -n "$ARG3" && "$ARG3" != *..* && "$ARG3" != */* ]] || { echo "Invalid macOS app: $ARG3" >&2; exit 1; }
                "$EXTRAS/reef-helper.sh" remove "$ARG3"
                ;;
            appimage)
                [[ -n "$ARG3" && "$ARG3" != *..* && "$ARG3" != */* ]] || { echo "Invalid AppImage app: $ARG3" >&2; exit 1; }
                "$EXTRAS/appimage-helper.sh" remove "$ARG3"
                ;;
            *) echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    *)
        echo "Unknown action: $KEY" >&2
        exit 1
        ;;
esac
echo "OK: $KEY"
