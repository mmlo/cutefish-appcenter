#!/bin/bash
# Hardened root helper for Cutefish App Center.
# All privileged operations go through validated actions here instead of broad sudoers rules.
set -euo pipefail

ACTION="${1:-}"
shift || true

PROTECTED=(
    base linux linux-firmware systemd glibc gcc-libs bash
    coreutils filesystem util-linux shadow procps-ng
    pacman archlinux-keyring systemd-sysvcompat
    cutefish-toolkit cutefish-framework cutefish-compositor
    cutefish-core cutefish-settings cutefish-appcenter cutefish-icons
    sddm cutefish-dm networkmanager openssh dbus
)

is_protected() {
    local pkg="$1"
    for p in "${PROTECTED[@]}"; do
        [[ "$pkg" == "$p" ]] && return 0
    done
    return 1
}

valid_npm_pkg() {
    local pkg="$1"
    [[ -n "$pkg" && "$pkg" =~ ^(@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9._-]+(@[a-zA-Z0-9._-]+)?$ && "$pkg" != *..* ]]
}

appcenter_icon() {
    local name="$1"
    if [ -f "/usr/share/cutefish-appcenter/icons/$name" ]; then
        echo "/usr/share/cutefish-appcenter/icons/$name"
    elif [ -f "/usr/share/cutefish-settings/appcenter/icons/$name" ]; then
        echo "/usr/share/cutefish-settings/appcenter/icons/$name"
    else
        echo "system-software-install"
    fi
}

ensure_keyring() {
    if [ ! -f /etc/pacman.d/gnupg/trustdb.gpg ]; then
        if systemctl is-active --quiet pacman-init.service 2>/dev/null; then
            echo "Waiting for pacman keyring initialization..."
            for _ in $(seq 1 30); do
                [ -f /etc/pacman.d/gnupg/trustdb.gpg ] && break
                sleep 1
            done
        fi
        if [ ! -f /etc/pacman.d/gnupg/trustdb.gpg ]; then
            echo "Initializing Arch Linux pacman keyring..."
            /usr/bin/pacman-key --init
            /usr/bin/pacman-key --populate archlinux
        fi
    fi
}

ensure_sync_db() {
    local need_sync=0
    [ -f /var/lib/pacman/sync/core.db ] || need_sync=1
    [ -f /var/lib/pacman/sync/extra.db ] || need_sync=1
    if grep -qE '^\[multilib\]' /etc/pacman.conf 2>/dev/null && [ ! -f /var/lib/pacman/sync/multilib.db ]; then
        need_sync=1
    fi
    if [ "$need_sync" = "1" ]; then
        echo "Synchronizing Arch Linux package databases (first run)..."
        /usr/bin/pacman -Sy --noconfirm
    fi
}

case "$ACTION" in
    sync)
        ensure_keyring
        ensure_sync_db
        ;;
    install)
        ensure_keyring
        if [ -d /run/archiso/cowspace ]; then
            # Live ISO runs on tmpfs RAM: avoid a full multi-GB system upgrade into RAM
            # and reclaim downloaded package archives immediately after installation.
            /usr/bin/pacman -Sy --needed --noconfirm "$@"
            /usr/bin/rm -f /var/cache/pacman/pkg/*.pkg.tar.* 2>/dev/null || true
        else
            exec /usr/bin/pacman -Syu --needed --noconfirm "$@"
        fi
        ;;
    remove)
        for pkg in "$@"; do
            if is_protected "$pkg"; then
                echo "ERROR: Cannot remove essential system package '$pkg'" >&2
                exit 1
            fi
        done
        exec /usr/bin/pacman -Rns --noconfirm "$@"
        ;;
    upgrade)
        ensure_keyring
        exec /usr/bin/pacman -Syu --noconfirm
        ;;
    npm-install)
        pkg="${1:-}"
        valid_npm_pkg "$pkg" || { echo "ERROR: Invalid npm package '$pkg'" >&2; exit 1; }
        base_pkg="${pkg%@*}"
        [ -n "$base_pkg" ] || base_pkg="$pkg"
        /usr/bin/npm uninstall -g "$base_pkg" >/dev/null 2>&1 || true
        exec /usr/bin/npm install -g --allow-scripts="$base_pkg" "$pkg"
        ;;
    npm-remove)
        pkg="${1:-}"
        valid_npm_pkg "$pkg" || { echo "ERROR: Invalid npm package '$pkg'" >&2; exit 1; }
        exec /usr/bin/npm uninstall -g "$pkg"
        ;;
    install-codex-gui)
        /usr/bin/rm -f /usr/share/applications/codex.desktop /usr/share/pixmaps/codex.png
        tmp_sh=$(mktemp /tmp/codex-install-XXXXXX.sh)
        trap 'rm -f "$tmp_sh"' EXIT
        /usr/bin/curl --proto '=https' --tlsv1.2 -fL -o "$tmp_sh" \
            https://persistent.oaistatic.com/codex-app-prod/linux/install-arch.sh
        yes | /usr/bin/bash "$tmp_sh"
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    remove-codex-gui)
        if /usr/bin/pacman -Qi chatgpt-bin >/dev/null 2>&1; then
            /usr/bin/pacman -Rns --noconfirm chatgpt-bin
        fi
        /usr/bin/rm -f /usr/share/applications/codex.desktop /usr/share/pixmaps/codex.png
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    install-antigravity)
        tarball="${1:-}"
        [ -f "$tarball" ] || { echo "ERROR: Tarball not found: $tarball" >&2; exit 1; }
        /usr/bin/rm -rf /opt/antigravity
        /usr/bin/mkdir -p /opt/antigravity /usr/share/icons/hicolor/512x512/apps
        /usr/bin/tar -xzf "$tarball" -C /opt/antigravity --strip-components=1
        /usr/bin/ln -sf /opt/antigravity/antigravity /usr/bin/antigravity
        icon_src=$(appcenter_icon "google-antigravity.png")
        if [ -f "$icon_src" ]; then
            /usr/bin/install -m 644 "$icon_src" /usr/share/pixmaps/antigravity-logo.png
            /usr/bin/install -m 644 "$icon_src" /usr/share/icons/hicolor/512x512/apps/antigravity.png
        fi
        cat > /usr/share/applications/antigravity.desktop <<'DESK'
[Desktop Entry]
Type=Application
Name=Antigravity
Comment=Google Antigravity
Exec=/usr/bin/antigravity --ozone-platform=wayland
Icon=/usr/share/pixmaps/antigravity-logo.png
Categories=Development;IDE;
DESK
        /usr/bin/chmod 644 /usr/share/applications/antigravity.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    remove-antigravity)
        /usr/bin/rm -rf /opt/antigravity /usr/bin/antigravity \
            /usr/share/applications/antigravity.desktop /usr/share/pixmaps/antigravity.png \
            /usr/share/pixmaps/antigravity-logo.png \
            /usr/share/icons/hicolor/512x512/apps/antigravity.png
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    install-antigravity-ide)
        tarball="${1:-}"
        [ -f "$tarball" ] || { echo "ERROR: Tarball not found: $tarball" >&2; exit 1; }
        /usr/bin/rm -rf /opt/antigravity-ide
        /usr/bin/mkdir -p /opt/antigravity-ide
        /usr/bin/tar -xzf "$tarball" -C /opt/antigravity-ide --strip-components=1
        BIN=""
        for cand in /opt/antigravity-ide/antigravity /opt/antigravity-ide/antigravity-ide /opt/antigravity-ide/bin/antigravity; do
            if [ -x "$cand" ]; then BIN="$cand"; break; fi
        done
        if [ -z "$BIN" ]; then
            BIN=$(find /opt/antigravity-ide -maxdepth 2 -type f -executable | head -1)
        fi
        [ -n "$BIN" ] || { echo "ERROR: Executable not found in /opt/antigravity-ide" >&2; exit 1; }
        /usr/bin/ln -sf "$BIN" /usr/bin/antigravity-ide
        icon_src=$(appcenter_icon "google-antigravity.png")
        if [ -f "$icon_src" ]; then
            /usr/bin/install -m 644 "$icon_src" /usr/share/pixmaps/antigravity-ide-logo.png
        fi
        cat > /usr/share/applications/antigravity-ide.desktop <<'DESK'
[Desktop Entry]
Type=Application
Name=Antigravity IDE
Comment=Google Antigravity IDE
Exec=/usr/bin/antigravity-ide --ozone-platform=wayland %F
Icon=/usr/share/pixmaps/antigravity-ide-logo.png
Categories=Development;IDE;
StartupNotify=true
DESK
        /usr/bin/chmod 644 /usr/share/applications/antigravity-ide.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    remove-antigravity-ide)
        /usr/bin/rm -rf /opt/antigravity-ide /usr/bin/antigravity-ide \
            /usr/share/applications/antigravity-ide.desktop /usr/share/pixmaps/antigravity-ide-logo.png
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    docker-setup)
        local_user="${1:-}"
        if [[ ! "$local_user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
            echo "ERROR: Invalid username '$local_user'" >&2
            exit 1
        fi
        /usr/bin/systemctl enable --now docker.service
        /usr/bin/usermod -aG docker "$local_user"
        ;;
    waydroid-setup)
        if [ ! -f /var/lib/waydroid/waydroid.cfg ]; then
            echo "Initializing Waydroid Android image (this downloads ~1 GB once)..."
            /usr/bin/waydroid init -s VANILLA -f
        fi
        /usr/bin/systemctl enable --now waydroid-container.service
        ;;
    waydroid-start)
        /usr/bin/systemctl start waydroid-container.service
        ;;
    waydroid-restart)
        /usr/bin/systemctl restart waydroid-container.service
        ;;
    waydroid-force-stop)
        pkg="${1:-}"
        if [[ ! "$pkg" =~ ^[a-zA-Z0-9._]+$ ]]; then
            echo "ERROR: Invalid Android package '$pkg'" >&2
            exit 1
        fi
        /usr/bin/waydroid shell am force-stop "$pkg" >/dev/null 2>&1 || true
        ;;
    waydroid-uninstall)
        pkg="${1:-}"
        if [[ ! "$pkg" =~ ^[a-zA-Z0-9._]+$ ]]; then
            echo "ERROR: Invalid Android package '$pkg'" >&2
            exit 1
        fi
        /usr/bin/waydroid shell pm uninstall "$pkg"
        ;;
    waydroid-remove)
        /usr/bin/systemctl stop waydroid-container.service 2>/dev/null || true
        /usr/bin/systemctl disable waydroid-container.service 2>/dev/null || true
        if /usr/bin/pacman -Qi waydroid >/dev/null 2>&1; then
            /usr/bin/pacman -Rns --noconfirm waydroid
        fi
        /usr/bin/rm -rf /var/lib/waydroid /etc/waydroid-extra
        /usr/bin/rm -f /usr/share/applications/cutefish-apk-installer.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    register-apk-mime)
        WAYDROID_ICON=$(appcenter_icon "waydroid.png")
        cat > /usr/share/applications/cutefish-apk-installer.desktop <<DESK
[Desktop Entry]
Type=Application
Name=Install Android App (Waydroid)
Name[pt_BR]=Instalar App Android (Waydroid)
Comment=Install .apk packages into Waydroid
Exec=/usr/local/lib/cutefish-extras/apk-open.sh %f
Icon=${WAYDROID_ICON}
MimeType=application/vnd.android.package-archive;
NoDisplay=true
Terminal=false
DESK
        /usr/bin/chmod 644 /usr/share/applications/cutefish-apk-installer.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    unregister-apk-mime)
        /usr/bin/rm -f /usr/share/applications/cutefish-apk-installer.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    register-exe-mime)
        WIN_ICON=$(appcenter_icon "windows-11.png")
        cat > /usr/share/applications/cutefish-exe-runner.desktop <<DESK
[Desktop Entry]
Type=Application
Name=Run Windows Application (Wine)
Name[pt_BR]=Executar Aplicativo Windows (Wine)
Comment=Run or install Windows .exe and .msi files via Wine
Exec=/usr/local/lib/cutefish-extras/exe-open.sh %f
Icon=${WIN_ICON}
MimeType=application/x-ms-dos-executable;application/vnd.microsoft.portable-executable;application/x-msdownload;application/x-dosexec;application/x-msi;
NoDisplay=true
Terminal=false
DESK
        /usr/bin/chmod 644 /usr/share/applications/cutefish-exe-runner.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    unregister-exe-mime)
        /usr/bin/rm -f /usr/share/applications/cutefish-exe-runner.desktop
        /usr/bin/update-desktop-database /usr/share/applications 2>/dev/null || true
        ;;
    query)
        exec /usr/bin/pacman -Q "$@"
        ;;
    search)
        ensure_sync_db >/dev/null 2>&1 || true
        exec /usr/bin/env LC_ALL=C /usr/bin/pacman -Ss "$@"
        ;;

    repo-sync)
        ensure_keyring
        exec /usr/bin/pacman -Sy --noconfirm
        ;;

    repo-toggle)
        name="${1:-}"
        mode="${2:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid repository name '$name'" >&2; exit 1; }
        case "$name" in
            options|core|extra) echo "ERROR: Cannot disable protected base repository '$name'" >&2; exit 1 ;;
        esac
        case "$mode" in
            enable|disable) ;;
            *) echo "ERROR: Invalid mode '$mode'" >&2; exit 1 ;;
        esac

        bak=$(mktemp /tmp/cutefish-pacman-conf-XXXXXX)
        cp -p /etc/pacman.conf "$bak"
        cleanup_pconf() { rm -f "$bak"; }
        trap cleanup_pconf EXIT

        /usr/bin/python3 - "$name" "$mode" <<'PY'
import re, sys

sec, mode = sys.argv[1:3]
path = "/etc/pacman.conf"
lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
out = []
in_sec = False
found = False
hdr_re = re.compile(r"^#?\s*\[" + re.escape(sec) + r"\]\s*$")
any_hdr_re = re.compile(r"^#?\s*\[([a-zA-Z0-9._-]+)\]\s*$")

for raw in lines:
    s = raw.strip()
    if hdr_re.match(s):
        in_sec = True
        found = True
        out.append(f"[{sec}]" if mode == "enable" else f"#[{sec}]")
        continue
    if in_sec:
        if not s:
            in_sec = False
            out.append(raw)
            continue
        if any_hdr_re.match(s):
            in_sec = False
            out.append(raw)
            continue
        clean = s.lstrip("#").strip()
        if any(clean.startswith(k) for k in ("Include", "Server", "SigLevel", "Usage")):
            out.append(clean if mode == "enable" else f"#{clean}")
        else:
            out.append(raw)
        continue
    out.append(raw)

if not found:
    if sec == "multilib" and mode == "enable":
        out.extend(["", "[multilib]", "Include = /etc/pacman.d/mirrorlist"])
    else:
        raise SystemExit(f"Repository section [{sec}] not found in /etc/pacman.conf")

open(path, "w", encoding="utf-8").write("\n".join(out).rstrip() + "\n")
PY
        echo "==> Verifying /etc/pacman.conf with pacman -Sy..."
        if ! (ensure_keyring && /usr/bin/pacman -Sy --noconfirm); then
            echo "ERROR: pacman -Sy failed; rolling back /etc/pacman.conf..." >&2
            cp -p "$bak" /etc/pacman.conf
            /usr/bin/pacman -Sy --noconfirm || true
            exit 1
        fi
        ;;

    repo-add)
        name="${1:-}"
        url="${2:-}"
        siglevel="${3:-Required DatabaseOptional}"
        [[ "$name" =~ ^[a-z0-9][a-z0-9._-]{0,40}$ ]] || {
            echo "ERROR: Invalid repository name '$name'" >&2; exit 1; }
        case "$name" in
            options|core|extra|multilib|core-testing|extra-testing|multilib-testing)
                echo "ERROR: Reserved repository name '$name'" >&2; exit 1 ;;
        esac
        [[ "$url" =~ ^https?://[a-zA-Z0-9._:/\$%-]+$ ]] || {
            echo "ERROR: Invalid repository Server URL '$url'" >&2; exit 1; }
        case "$siglevel" in
            "Required DatabaseOptional"|"Optional TrustAll"|"Never") ;;
            *) echo "ERROR: Invalid SigLevel '$siglevel'" >&2; exit 1 ;;
        esac

        bak=$(mktemp /tmp/cutefish-pacman-conf-XXXXXX)
        cp -p /etc/pacman.conf "$bak"
        cleanup_padd() { rm -f "$bak"; }
        trap cleanup_padd EXIT

        if grep -qE "^\[${name}\]$" /etc/pacman.conf; then
            echo "ERROR: Repository [$name] already exists." >&2
            exit 1
        fi

        {
            echo ""
            echo "[${name}]"
            echo "SigLevel = ${siglevel}"
            echo "Server = ${url}"
        } >> /etc/pacman.conf

        echo "==> Verifying [$name] with pacman -Sy..."
        if ! (ensure_keyring && /usr/bin/pacman -Sy --noconfirm); then
            echo "ERROR: Failed to sync [$name]; rolling back /etc/pacman.conf..." >&2
            cp -p "$bak" /etc/pacman.conf
            /usr/bin/pacman -Sy --noconfirm || true
            exit 1
        fi
        ;;

    repo-remove)
        name="${1:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid repository name '$name'" >&2; exit 1; }
        case "$name" in
            options|core|extra|multilib|core-testing|extra-testing|multilib-testing)
                echo "ERROR: Cannot remove built-in repository '$name'" >&2; exit 1 ;;
        esac

        bak=$(mktemp /tmp/cutefish-pacman-conf-XXXXXX)
        cp -p /etc/pacman.conf "$bak"
        cleanup_prem() { rm -f "$bak"; }
        trap cleanup_prem EXIT

        /usr/bin/python3 - "$name" <<'PY'
import re, sys
sec = sys.argv[1]
path = "/etc/pacman.conf"
lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
out = []
skip = False
found = False
hdr_re = re.compile(r"^#?\s*\[" + re.escape(sec) + r"\]\s*$")
any_hdr_re = re.compile(r"^#?\s*\[([a-zA-Z0-9._-]+)\]\s*$")
for raw in lines:
    s = raw.strip()
    if hdr_re.match(s):
        skip = True
        found = True
        continue
    if skip:
        if not s or any_hdr_re.match(s):
            skip = False
            if s:
                out.append(raw)
        continue
    out.append(raw)
if not found:
    raise SystemExit(f"Repository [{sec}] not found")
open(path, "w", encoding="utf-8").write("\n".join(out).rstrip() + "\n")
PY
        rm -f "/var/lib/pacman/sync/${name}.db" "/var/lib/pacman/sync/${name}.db.sig" 2>/dev/null || true
        if ! /usr/bin/pacman -Sy --noconfirm; then
            echo "ERROR: pacman -Sy failed after removal; rolling back..." >&2
            cp -p "$bak" /etc/pacman.conf
            exit 1
        fi
        ;;

    mirror-set)
        [ "$#" -ge 1 ] || { echo "ERROR: At least one mirror URL is required" >&2; exit 1; }
        [ "$#" -le 10 ] || { echo "ERROR: Too many mirrors passed (max 10)" >&2; exit 1; }
        for u in "$@"; do
            [[ "$u" =~ ^https://[a-zA-Z0-9._:/\$%-]+$ ]] || {
                echo "ERROR: Invalid Arch mirror URL '$u'" >&2; exit 1; }
        done

        mlist="/etc/pacman.d/mirrorlist"
        bak=$(mktemp /tmp/cutefish-mirrorlist-bak-XXXXXX)
        [ -f "$mlist" ] && cp -p "$mlist" "$bak"
        cleanup_ml() { rm -f "$bak"; }
        trap cleanup_ml EXIT

        {
            echo "# Cutefish App Center benchmarked Arch Linux HTTPS mirrors"
            for u in "$@"; do
                echo "Server = $u"
            done
        } > "$mlist"
        /usr/bin/chmod 644 "$mlist"

        echo "==> Verifying new mirrorlist with pacman -Syy..."
        if ! (ensure_keyring && /usr/bin/pacman -Syy --noconfirm); then
            echo "ERROR: Mirror verification failed; rolling back /etc/pacman.d/mirrorlist..." >&2
            [ -f "$bak" ] && cp -p "$bak" "$mlist"
            /usr/bin/pacman -Sy --noconfirm || true
            exit 1
        fi
        ;;

    flatpak-remote-toggle)
        name="${1:-}"
        mode="${2:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote '$name'" >&2; exit 1; }
        command -v flatpak >/dev/null 2>&1 || { echo "ERROR: flatpak is not installed." >&2; exit 1; }
        if [ "$mode" = "enable" ]; then
            /usr/bin/flatpak remote-modify --enable "$name"
        elif [ "$mode" = "disable" ]; then
            /usr/bin/flatpak remote-modify --disable "$name"
        else
            echo "ERROR: Invalid mode '$mode'" >&2; exit 1
        fi
        ;;

    flatpak-remote-add)
        name="${1:-}"
        url="${2:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote '$name'" >&2; exit 1; }
        [[ "$url" =~ ^https://[a-zA-Z0-9._:/?=\&%-]+$ ]] || {
            echo "ERROR: Flatpak remote URL must use https://" >&2; exit 1; }
        command -v flatpak >/dev/null 2>&1 || /usr/bin/pacman -S --needed --noconfirm flatpak
        exec /usr/bin/flatpak remote-add --if-not-exists --system "$name" "$url"
        ;;

    flatpak-remote-remove)
        name="${1:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote '$name'" >&2; exit 1; }
        command -v flatpak >/dev/null 2>&1 || exit 0
        exec /usr/bin/flatpak remote-delete --force "$name"
        ;;

    *)
        echo "Usage: pacman-wrapper.sh {sync|install|remove|upgrade|repo-*|mirror-set|flatpak-remote-*|npm-*|docker-setup|waydroid-*|register-*-mime|query|search}" >&2
        exit 1
        ;;
esac
