#!/bin/bash
# Instaladores chamados pelo App Center do Cutefish (executado como archuser).
# Falhas devem propagar: o diálogo mostra o log e o status de erro real.
set -euo pipefail
KEY="${1:-}"
ARG2="${2:-}"
ARG3="${3:-}"
ARG4="${4:-}"
ARG5="${5:-}"
ARG6="${6:-}"
EXTRAS="$(cd "$(dirname "$0")" && pwd)"
AUR="$HOME/aur"
mkdir -p "$AUR"

# ─────────────── helpers ───────────────

valid_pkg_name() {
    local name="$1"
    [[ -n "$name" && "$name" =~ ^[a-zA-Z0-9@._/+-]+$ && "$name" != *..* && "$name" != -* ]]
}

aur_install_direct() {
    local root_pkg="$1"
    echo "==> AUR IPv4 rate-limited (429); switching to direct AUR RPC v5 / git clone..."
    local order
    order=$(python3 - "$root_pkg" <<'PY'
import json, re, subprocess, sys, urllib.parse, urllib.request

root = sys.argv[1]
installed = set(subprocess.run(["pacman", "-Qq"], capture_output=True, text=True).stdout.split())
repo_avail = set(subprocess.run(["pacman", "-Ssq"], capture_output=True, text=True).stdout.split())

def strip_ver(dep):
    return re.split(r"[<>=:]", dep, 1)[0].strip()

def aur_info(names):
    if not names:
        return {}
    qs = "&".join("arg[]=" + urllib.parse.quote(n) for n in names)
    url = f"https://aur.archlinux.org/rpc/v5/info?{qs}"
    p = subprocess.run(["curl", "-fsS", "--connect-timeout", "8", "--max-time", "20", url],
                       capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"AUR RPC info failed: {p.stderr.strip()}")
    data = json.loads(p.stdout)
    return {r["Name"]: r for r in data.get("results", [])}

visited = set()
visiting = set()
build_order = []

def resolve(name):
    if name in visited or name in visiting:
        return
    visiting.add(name)
    info_map = aur_info([name])
    info = info_map.get(name)
    if not info:
        raise RuntimeError(f"AUR package not found: {name}")
    deps = []
    for k in ("Depends", "MakeDepends"):
        for d in info.get(k) or []:
            dn = strip_ver(d)
            if dn and dn not in installed and dn not in repo_avail:
                deps.append(dn)
    if deps:
        dep_infos = aur_info(deps)
        for d in deps:
            if d in dep_infos:
                resolve(d)
    visiting.remove(name)
    visited.add(name)
    base = info.get("PackageBase") or name
    if base not in build_order:
        build_order.append(base)

resolve(root)
for b in build_order:
    print(b)
PY
    )
    [ -n "$order" ] || { echo "ERROR: Could not resolve AUR package $root_pkg" >&2; return 1; }
    local base build_dir
    for base in $order; do
        build_dir="$AUR/$base"
        rm -rf "$build_dir"
        echo "==> Cloning https://aur.archlinux.org/${base}.git ..."
        git clone --depth=1 "https://aur.archlinux.org/${base}.git" "$build_dir"
        (
            cd "$build_dir"
            makepkg -si --needed --noconfirm
        )
    done
}

aur_install() {
    local pkg="$1"
    sudo -n "$EXTRAS/pacman-wrapper.sh" sync
    local log
    log=$(mktemp /tmp/cutefish-yay-XXXXXX.log)
    trap 'rm -f "$log"' RETURN
    if yay -S --needed --noconfirm --pgpfetch --sudoflags -n "$pkg" 2>&1 | tee "$log"; then
        return 0
    fi
    if grep -qE "status 429|Rate limit reached" "$log"; then
        aur_install_direct "$pkg"
        return $?
    fi
    return 1
}

import_gpg_key() {
    local url="$1" fpr="$2"
    if gpg --list-keys "$fpr" >/dev/null 2>&1; then
        return 0
    fi
    echo "Importing official signing key ($fpr)..."
    curl -fsSL "$url" | gpg --import 2>/dev/null || \
        gpg --keyserver keyserver.ubuntu.com --recv-keys "$fpr" 2>/dev/null || true
}

pacman_install() { sudo -n /usr/local/lib/cutefish-extras/pacman-wrapper.sh install "$@"; }

pacman_remove() {
    local pkg="$1"
    if pacman -Qi "$pkg" >/dev/null 2>&1; then
        sudo -n /usr/local/lib/cutefish-extras/pacman-wrapper.sh remove "$pkg"
    else
        echo "Not installed: $pkg"
    fi
}

# npm 12 bloqueia scripts de postinstall por padrão; alguns CLIs (Claude,
# OpenCode) não funcionam sem eles. Reinstala para garantir o script.
npm_install() {
    local pkg="$1"
    sudo -n "$EXTRAS/pacman-wrapper.sh" npm-install "$pkg"
}

npm_remove() {
    local pkg="$1"
    if npm ls -g "$pkg" >/dev/null 2>&1; then
        sudo -n "$EXTRAS/pacman-wrapper.sh" npm-remove "$pkg"
    else
        echo "Not installed: $pkg"
    fi
}

# ─────────────── Browsers ───────────────

case "$KEY" in
    browser-firefox)          pacman_install firefox ;;
    browser-firefox-remove)   pacman_remove firefox ;;

    browser-chromium)         pacman_install chromium ;;
    browser-chromium-remove)  pacman_remove chromium ;;

    browser-chrome)           aur_install google-chrome ;;
    browser-chrome-remove)    pacman_remove google-chrome ;;

    browser-brave)            aur_install brave-bin ;;
    browser-brave-remove)     pacman_remove brave-bin ;;

    browser-opera)            aur_install opera ;;
    browser-opera-remove)     pacman_remove opera ;;

    browser-edge)             aur_install microsoft-edge-stable-bin ;;
    browser-edge-remove)      pacman_remove microsoft-edge-stable-bin ;;

    browser-vivaldi)          pacman_install vivaldi ;;
    browser-vivaldi-remove)   pacman_remove vivaldi ;;

    # ─────────────── AI ───────────────

    ai-chatgpt)               aur_install chatgpt-desktop ;;
    ai-chatgpt-remove)        pacman_remove chatgpt-desktop ;;

    ai-claude-desktop)        aur_install claude-desktop ;;
    ai-claude-desktop-remove) pacman_remove claude-desktop ;;

    ai-claude-cli)            npm_install @anthropic-ai/claude-code ;;
    ai-claude-cli-remove)     npm_remove @anthropic-ai/claude-code ;;

    ai-grok)
        [ -x "$HOME/.grok/bin/grok" ] || curl -fsSL https://x.ai/cli/install.sh | bash
        ;;
    ai-grok-remove)
        rm -f "$HOME/.grok/bin/grok" "$HOME/.grok/bin/agent" \
              "$HOME/.local/bin/grok" 2>/dev/null || true
        ;;

    ai-opencode)              npm_install opencode-ai ;;
    ai-opencode-remove)       npm_remove opencode-ai ;;

    ai-codex-cli)             npm_install @openai/codex ;;
    ai-codex-cli-remove)      npm_remove @openai/codex ;;

    ai-codex-gui)
        sudo -n "$EXTRAS/pacman-wrapper.sh" install-codex-gui
        ;;
    ai-codex-gui-remove)
        sudo -n "$EXTRAS/pacman-wrapper.sh" remove-codex-gui
        ;;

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
        sudo -n "$EXTRAS/pacman-wrapper.sh" install-antigravity "$TMP_TGZ"
        ;;
    ai-antigravity-remove)
        sudo -n "$EXTRAS/pacman-wrapper.sh" remove-antigravity
        ;;

    ai-antigravity-ide)
        URL='https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.9.0-4671306730438656/linux-x64/Antigravity%20IDE.tar.gz'
        TMP_TGZ=$(mktemp /tmp/Antigravity-IDE-XXXXXX.tar.gz)
        trap 'rm -f "$TMP_TGZ"' EXIT
        curl -fsSL -o "$TMP_TGZ" "$URL"
        sudo -n "$EXTRAS/pacman-wrapper.sh" install-antigravity-ide "$TMP_TGZ"
        ;;
    ai-antigravity-ide-remove)
        sudo -n "$EXTRAS/pacman-wrapper.sh" remove-antigravity-ide
        ;;

    # ─────────────── Tools ───────────────

    tools-1password)
        import_gpg_key "https://downloads.1password.com/linux/keys/1password.asc" "3FEF9748469ADBE15DA7CA80AC2D62742012EA22"
        aur_install 1password
        ;;
    tools-1password-remove)   pacman_remove 1password ;;

    tools-vscode)             aur_install visual-studio-code-bin ;;
    tools-vscode-remove)      pacman_remove visual-studio-code-bin ;;

    tools-docker)
        pacman_install docker docker-compose
        sudo -n /usr/local/lib/cutefish-extras/pacman-wrapper.sh docker-setup "$USER"
        echo "Note: log out and back in for docker group membership to take effect."
        ;;
    tools-docker-remove)
        pacman_remove docker-compose
        pacman_remove docker
        ;;

    tools-telegram)           pacman_install telegram-desktop ;;
    tools-telegram-remove)    pacman_remove telegram-desktop ;;

    tools-discord)            pacman_install discord ;;
    tools-discord-remove)     pacman_remove discord ;;

    tools-spotify)
        import_gpg_key "https://download.spotify.com/debian/pubkey_5384CE82BA52C83A.gpg" "E1096BCBFF6D418796DE78515384CE82BA52C83A"
        aur_install spotify
        ;;
    tools-spotify-remove)     pacman_remove spotify ;;

    tools-vlc)                pacman_install vlc ;;
    tools-vlc-remove)         pacman_remove vlc ;;

    tools-libreoffice)        pacman_install libreoffice-fresh ;;
    tools-libreoffice-remove) pacman_remove libreoffice-fresh ;;

    tools-gimp)               pacman_install gimp ;;
    tools-gimp-remove)        pacman_remove gimp ;;

    tools-obs)                pacman_install obs-studio ;;
    tools-obs-remove)         pacman_remove obs-studio ;;

    tools-steam)              pacman_install steam ;;
    tools-steam-remove)       pacman_remove steam ;;

    tools-localsend)          aur_install localsend-bin ;;
    tools-localsend-remove)   pacman_remove localsend-bin ;;

    # ─────────────── Compatibility (Android & Windows) ───────────────

    compat-waydroid)
        pacman_install waydroid python-pyclip wl-clipboard
        sudo -n "$EXTRAS/pacman-wrapper.sh" waydroid-setup
        sudo -n "$EXTRAS/pacman-wrapper.sh" register-apk-mime
        gio mime application/vnd.android.package-archive cutefish-apk-installer.desktop >/dev/null 2>&1 || true
        echo "Waydroid installed and initialized! Double-click any .apk or install Android apps below."
        ;;
    compat-waydroid-remove)
        waydroid session stop 2>/dev/null || true
        sudo -n "$EXTRAS/pacman-wrapper.sh" waydroid-remove
        sudo -n "$EXTRAS/pacman-wrapper.sh" unregister-apk-mime
        [ -f "$HOME/.config/mimeapps.list" ] && sed -i '/cutefish-apk-installer\.desktop/d' "$HOME/.config/mimeapps.list" || true
        rm -f "$HOME/.local/share/applications"/waydroid.*.desktop 2>/dev/null || true
        rm -rf "$HOME/.local/share/cutefish-android" "$HOME/.local/share/waydroid" 2>/dev/null || true
        update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
        ;;

    compat-wine)
        pacman_install wine winetricks cabextract unzip
        WINEPREFIX="$HOME/.local/share/cutefish-windows/prefix" WINEDEBUG=-all wineboot --init >/dev/null 2>&1 || true
        WINEPREFIX="$HOME/.local/share/cutefish-windows/prefix" wineserver -w >/dev/null 2>&1 || true
        sudo -n "$EXTRAS/pacman-wrapper.sh" register-exe-mime
        for m in application/x-ms-dos-executable application/vnd.microsoft.portable-executable application/x-msdownload application/x-dosexec application/x-msi; do
            gio mime "$m" cutefish-exe-runner.desktop >/dev/null 2>&1 || true
        done
        echo "Wine & Winetricks installed! Double-click any .exe/.msi or install Windows apps below."
        ;;
    compat-wine-remove)
        pacman_remove winetricks
        pacman_remove wine
        sudo -n "$EXTRAS/pacman-wrapper.sh" unregister-exe-mime
        [ -f "$HOME/.config/mimeapps.list" ] && sed -i '/cutefish-exe-runner\.desktop/d' "$HOME/.config/mimeapps.list" || true
        rm -f "$HOME/.local/share/applications"/cutefish-win-*.desktop 2>/dev/null || true
        rm -rf "$HOME/.local/share/applications/wine" "$HOME/.local/share/cutefish-windows" 2>/dev/null || true
        update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
        ;;

    compat-bottles)           aur_install bottles ;;
    compat-bottles-remove)    pacman_remove bottles ;;

    compat-winboat)           aur_install winboat-bin ;;
    compat-winboat-remove)    pacman_remove winboat-bin ;;

    # ─────────────── Declarative & Update Actions ───────────────

    featured-pacman|featured-native)
        "$EXTRAS/appmeta-helper.py" featured-pacman "$ARG2"
        exit 0
        ;;

    search-pacman|search-native)
        "$EXTRAS/appmeta-helper.py" search-pacman "$ARG2" "$ARG3"
        exit 0
        ;;

    featured-aur|featured-community)
        "$EXTRAS/appmeta-helper.py" featured-aur "$ARG2"
        exit 0
        ;;

    search-aur|search-community)
        "$EXTRAS/appmeta-helper.py" search-aur "$ARG2" "$ARG3"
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
        sudo -n "$EXTRAS/pacman-wrapper.sh" repo-sync
        ;;

    repo-toggle)
        sudo -n "$EXTRAS/pacman-wrapper.sh" repo-toggle "$ARG2" "$ARG3"
        ;;

    repo-add)
        sudo -n "$EXTRAS/pacman-wrapper.sh" repo-add "$ARG2" "$ARG3" "$ARG4"
        ;;

    repo-remove)
        sudo -n "$EXTRAS/pacman-wrapper.sh" repo-remove "$ARG2"
        ;;

    mirror-set)
        sudo -n "$EXTRAS/pacman-wrapper.sh" mirror-set "${@:2}"
        ;;

    flatpak-remote-toggle)
        if [ "${ARG4:-}" = "user" ]; then
            if [ "$ARG3" = "enable" ]; then
                flatpak remote-modify --user --enable "$ARG2"
            else
                flatpak remote-modify --user --disable "$ARG2"
            fi
        else
            sudo -n "$EXTRAS/pacman-wrapper.sh" flatpak-remote-toggle "$ARG2" "$ARG3"
        fi
        ;;

    flatpak-remote-add)
        sudo -n "$EXTRAS/pacman-wrapper.sh" flatpak-remote-add "$ARG2" "$ARG3"
        ;;

    flatpak-remote-remove)
        if [ "${ARG3:-}" = "user" ]; then
            flatpak remote-delete --user --force "$ARG2"
        else
            sudo -n "$EXTRAS/pacman-wrapper.sh" flatpak-remote-remove "$ARG2"
        fi
        ;;

    list-installed)
        # Unified Installed list for App Center -> Installed tab:
        # source\tid\tversion\tdisplay_name
        if [ -x "$EXTRAS/waydroid-helper.sh" ]; then
            "$EXTRAS/waydroid-helper.sh" list-installed 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/wine-helper.sh" ]; then
            "$EXTRAS/wine-helper.sh" list-installed 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/reef-helper.sh" ]; then
            "$EXTRAS/reef-helper.sh" list-installed 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/appimage-helper.sh" ]; then
            "$EXTRAS/appimage-helper.sh" list-installed 2>/dev/null || true
        fi
        pacman -Q 2>/dev/null | awk '{printf "pacman\t%s\t%s\t%s\n", $1, $2, $1}' || true
        exit 0
        ;;

    check-updates)
        # Prints tab-separated lines: source\tname\told_version\tnew_version
        if command -v checkupdates >/dev/null 2>&1; then
            checkupdates 2>/dev/null | awk '{printf "pacman\t%s\t%s\t%s\n", $1, $2, $4}' || true
        fi
        if command -v yay >/dev/null 2>&1; then
            yay -Qua 2>/dev/null | awk '{printf "aur\t%s\t%s\t%s\n", $1, $2, $4}' || true
        fi
        if command -v npm >/dev/null 2>&1; then
            python3 - <<'PY' 2>/dev/null || true
import json, subprocess
p = subprocess.run(["npm", "outdated", "-g", "--json"], capture_output=True, text=True, timeout=20)
if p.stdout.strip():
    data = json.loads(p.stdout)
    for name, info in sorted(data.items()):
        cur = info.get("current", "?")
        lat = info.get("latest", "?")
        if cur and lat and cur != lat:
            print(f"npm\t{name}\t{cur}\t{lat}")
PY
        fi
        if [ -x "$EXTRAS/waydroid-helper.sh" ]; then
            "$EXTRAS/waydroid-helper.sh" check-updates 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/wine-helper.sh" ]; then
            "$EXTRAS/wine-helper.sh" check-updates 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/reef-helper.sh" ]; then
            "$EXTRAS/reef-helper.sh" check-updates 2>/dev/null || true
        fi
        if [ -x "$EXTRAS/appimage-helper.sh" ]; then
            "$EXTRAS/appimage-helper.sh" check-updates 2>/dev/null || true
        fi
        exit 0
        ;;

    system-update)
        echo "==> Updating official Arch Linux packages..."
        sudo -n /usr/local/lib/cutefish-extras/pacman-wrapper.sh upgrade
        if command -v yay >/dev/null 2>&1; then
            echo ""
            echo "==> Updating AUR packages..."
            yay -Sua --noconfirm --sudoflags -n || true
        fi
        if command -v npm >/dev/null 2>&1; then
            echo ""
            echo "==> Checking global npm CLIs..."
            for pkg in @anthropic-ai/claude-code opencode-ai @openai/codex; do
                if npm ls -g --depth=0 "$pkg" >/dev/null 2>&1; then
                    echo "  -> Updating $pkg..."
                    sudo -n "$EXTRAS/pacman-wrapper.sh" npm-install "$pkg@latest"
                fi
            done
        fi
        if [ -x "$EXTRAS/waydroid-helper.sh" ]; then
            while IFS=$'\t' read -r _src pkg _old _new; do
                [ -n "$pkg" ] || continue
                echo ""
                echo "==> Updating Android app: $pkg..."
                "$EXTRAS/waydroid-helper.sh" update "$pkg" || true
            done < <("$EXTRAS/waydroid-helper.sh" check-updates 2>/dev/null || true)
        fi
        if [ -x "$EXTRAS/wine-helper.sh" ]; then
            while IFS=$'\t' read -r _src app _old _new; do
                [ -n "$app" ] || continue
                echo ""
                echo "==> Updating Windows app: $app..."
                "$EXTRAS/wine-helper.sh" update "$app" || true
            done < <("$EXTRAS/wine-helper.sh" check-updates 2>/dev/null || true)
        fi
        if [ -x "$EXTRAS/reef-helper.sh" ]; then
            while IFS=$'\t' read -r _src app _old _new; do
                [ -n "$app" ] || continue
                echo ""
                echo "==> Updating macOS app: $app..."
                "$EXTRAS/reef-helper.sh" update "$app" || true
            done < <("$EXTRAS/reef-helper.sh" check-updates 2>/dev/null || true)
        fi
        if [ -x "$EXTRAS/appimage-helper.sh" ]; then
            while IFS=$'\t' read -r _src app _old _new; do
                [ -n "$app" ] || continue
                echo ""
                echo "==> Updating AppImage app: $app..."
                "$EXTRAS/appimage-helper.sh" update "$app" || true
            done < <("$EXTRAS/appimage-helper.sh" check-updates 2>/dev/null || true)
        fi
        ;;

    update-pkg)
        valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
        case "$ARG2" in
            pacman)   pacman_install "$ARG3" ;;
            aur)      aur_install "$ARG3" ;;
            npm)      sudo -n "$EXTRAS/pacman-wrapper.sh" npm-install "$ARG3@latest" ;;
            android)  "$EXTRAS/waydroid-helper.sh" update "$ARG3" ;;
            windows)  "$EXTRAS/wine-helper.sh" update "$ARG3" ;;
            macos)    "$EXTRAS/reef-helper.sh" update "$ARG3" ;;
            appimage) "$EXTRAS/appimage-helper.sh" update "$ARG3" ;;
            *)        echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    update-aur)
        valid_pkg_name "$ARG2" || { echo "Invalid package name: $ARG2" >&2; exit 1; }
        yay -S --noconfirm --sudoflags -n "$ARG2"
        ;;

    update-npm)
        valid_pkg_name "$ARG2" || { echo "Invalid package name: $ARG2" >&2; exit 1; }
        sudo -n "$EXTRAS/pacman-wrapper.sh" npm-install "$ARG2@latest"
        ;;

    update-android)
        valid_pkg_name "$ARG2" || { echo "Invalid Android package: $ARG2" >&2; exit 1; }
        "$EXTRAS/waydroid-helper.sh" update "$ARG2"
        ;;

    update-windows)
        valid_pkg_name "$ARG2" || { echo "Invalid Windows app: $ARG2" >&2; exit 1; }
        "$EXTRAS/wine-helper.sh" update "$ARG2"
        ;;

    install-pkg)
        valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
        case "$ARG2" in
            pacman)   pacman_install "$ARG3" ;;
            aur)      aur_install "$ARG3" ;;
            npm)      npm_install "$ARG3" ;;
            android)  "$EXTRAS/waydroid-helper.sh" install "$ARG3" "$ARG4" "$ARG5" "$ARG6" ;;
            windows)  "$EXTRAS/wine-helper.sh" install "$ARG3" ;;
            macos)    "$EXTRAS/reef-helper.sh" install "$ARG3" ;;
            appimage) "$EXTRAS/appimage-helper.sh" install "$ARG3" ;;
            *)        echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    remove-pkg)
        case "$ARG2" in
            pacman|aur)
                valid_pkg_name "$ARG3" || { echo "Invalid package name: $ARG3" >&2; exit 1; }
                pacman_remove "$ARG3"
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
            *)          echo "Unsupported source: $ARG2" >&2; exit 1 ;;
        esac
        ;;

    *)
        echo "Chave desconhecida: $KEY" >&2
        exit 1
        ;;
esac
echo "OK: $KEY"
