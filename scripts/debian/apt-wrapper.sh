#!/bin/bash
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Hardened root helper for Cutefish App Center on Debian (invoked via pkexec or sudo).
# All privileged operations go through validated actions here.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
EXTRAS="$(cd "$(dirname "$0")" && pwd)"
ACTION="${1:-}"
shift || true

PROTECTED=(
    base-files base-passwd bash coreutils dash dpkg apt apt-utils
    debian-archive-keyring libc6 libstdc++6 systemd systemd-sysv
    linux-image-amd64 dbus network-manager polkitd openssh-client openssh-server
    cutefish-toolkit cutefish-framework cutefish-compositor
    cutefish-core cutefish-settings cutefish-appcenter cutefish-icon-theme
    cutefish-dm cutefish-desktop
)

is_protected() {
    local pkg="$1"
    for p in "${PROTECTED[@]}"; do
        [[ "$pkg" == "$p" ]] && return 0
    done
    return 1
}

valid_pkg() {
    local pkg="$1"
    [[ -n "$pkg" && "$pkg" =~ ^[a-z0-9][a-z0-9+._-]*$ && "$pkg" != *..* ]]
}

valid_npm_pkg() {
    local pkg="$1"
    [[ -n "$pkg" && "$pkg" =~ ^(@[a-zA-Z0-9._-]+/)?[a-zA-Z0-9._-]+(@[a-zA-Z0-9._-]+)?$ && "$pkg" != *..* ]]
}

appcenter_icon() {
    local name="$1"
    if [ -f "/usr/share/cutefish-appcenter/icons/$name" ]; then
        echo "/usr/share/cutefish-appcenter/icons/$name"
    else
        echo "system-software-install"
    fi
}

ensure_apt_cache() {
    local need_update=0
    if ! ls /var/lib/apt/lists/*_Packages* >/dev/null 2>&1; then
        need_update=1
    else
        local stamp="/var/lib/apt/periodic/update-success-stamp"
        local now mtime=0
        now=$(date +%s)
        [ -f "$stamp" ] && mtime=$(stat -c %Y "$stamp" 2>/dev/null || echo 0)
        if [ "$mtime" -eq 0 ]; then
            mtime=$(stat -c %Y /var/lib/apt/lists 2>/dev/null || echo 0)
        fi
        if [ $((now - mtime)) -gt 3600 ]; then
            need_update=1
        fi
    fi
    if [ "$need_update" -eq 1 ]; then
        echo "Updating APT package index..."
        /usr/bin/apt-get update -qq || /usr/bin/apt-get update
    fi
}

ensure_nodejs_npm() {
    if ! command -v npm >/dev/null 2>&1; then
        echo "Installing nodejs and npm from Debian repositories..."
        ensure_apt_cache
        /usr/bin/apt-get install -y nodejs npm
    fi
}

case "$ACTION" in
    sync)
        exec /usr/bin/apt-get update
        ;;

    install)
        for pkg in "$@"; do
            valid_pkg "$pkg" || { echo "ERROR: Invalid Debian package name '$pkg'" >&2; exit 1; }
        done
        ensure_apt_cache
        exec /usr/bin/apt-get install -y -- "$@"
        ;;

    install-deb)
        deb_file="${1:-}"
        [ -f "$deb_file" ] || { echo "ERROR: .deb file not found: $deb_file" >&2; exit 1; }
        case "$deb_file" in
            *.deb) ;;
            *) echo "ERROR: Not a .deb file: $deb_file" >&2; exit 1 ;;
        esac
        ensure_apt_cache
        exec /usr/bin/apt-get install -y -- "$deb_file"
        ;;

    remove)
        for pkg in "$@"; do
            valid_pkg "$pkg" || { echo "ERROR: Invalid Debian package name '$pkg'" >&2; exit 1; }
            if is_protected "$pkg"; then
                echo "ERROR: Cannot remove essential system package '$pkg'" >&2
                exit 1
            fi
        done
        /usr/bin/apt-get remove --purge -y -- "$@"
        exec /usr/bin/apt-get autoremove -y
        ;;

    upgrade)
        /usr/bin/apt-get update
        exec /usr/bin/apt-get full-upgrade -y
        ;;

    setup-flatpak)
        if ! command -v flatpak >/dev/null 2>&1; then
            ensure_apt_cache
            /usr/bin/apt-get install -y flatpak ca-certificates
        fi
        /usr/bin/flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
        echo "Flatpak + Flathub repository configured."
        ;;

    setup-reef)
        if [ ! -f /etc/apt/sources.list.d/cutefish-reef.sources ] && [ ! -f /etc/apt/sources.list.d/cutefish-reef.list ]; then
            echo "Adding official Cutefish Reef APT repository..."
            /usr/bin/mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
            /usr/bin/curl -fsSL -o /etc/apt/keyrings/cutefish-reef.asc \
                https://raw.githubusercontent.com/cutefishos/packaging/main/debian/cutefish-desktop/debian/cutefish-reef.asc
            cat > /etc/apt/sources.list.d/cutefish-reef.sources <<'SRC'
Types: deb
URIs: https://download.cutefish.org/reef
Suites: trixie-nightly
Components: main
Architectures: amd64 arm64
Signed-By: /etc/apt/keyrings/cutefish-reef.asc
SRC
        fi
        /usr/bin/apt-get update
        /usr/bin/apt-get install -y cutefish-reef
        /usr/bin/mkdir -p /Applications /Volumes
        /usr/bin/chmod 1777 /Applications /Volumes 2>/dev/null || true
        echo "Cutefish Reef installed and ready!"
        ;;

    remove-reef)
        if /usr/bin/dpkg-query -W -f='${Status}' cutefish-reef 2>/dev/null | grep -q "install ok installed"; then
            /usr/bin/apt-get remove --purge -y cutefish-reef
            /usr/bin/apt-get autoremove -y
        fi
        ;;

    npm-install)
        pkg="${1:-}"
        valid_npm_pkg "$pkg" || { echo "ERROR: Invalid npm package '$pkg'" >&2; exit 1; }
        ensure_nodejs_npm
        base_pkg="${pkg%@*}"
        [ -n "$base_pkg" ] || base_pkg="$pkg"
        /usr/bin/npm uninstall -g "$base_pkg" >/dev/null 2>&1 || true
        exec /usr/bin/npm install -g "$pkg"
        ;;

    npm-remove)
        pkg="${1:-}"
        valid_npm_pkg "$pkg" || { echo "ERROR: Invalid npm package '$pkg'" >&2; exit 1; }
        command -v npm >/dev/null 2>&1 || exit 0
        exec /usr/bin/npm uninstall -g "$pkg"
        ;;

    install-antigravity)
        tarball="${1:-}"
        [ -f "$tarball" ] || { echo "ERROR: Tarball not found: $tarball" >&2; exit 1; }
        /usr/bin/rm -rf /opt/antigravity
        /usr/bin/mkdir -p /opt/antigravity /usr/share/icons/hicolor/512x512/apps /usr/share/pixmaps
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
        /usr/bin/mkdir -p /opt/antigravity-ide /usr/share/pixmaps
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
        /usr/bin/systemctl enable --now docker.service 2>/dev/null || true
        /usr/bin/usermod -aG docker "$local_user"
        ;;

    waydroid-setup)
        if ! command -v waydroid >/dev/null 2>&1; then
            ensure_apt_cache
            if apt-cache show waydroid >/dev/null 2>&1; then
                /usr/bin/apt-get install -y waydroid wl-clipboard python3-pyclip || /usr/bin/apt-get install -y waydroid wl-clipboard
            else
                echo "Adding official Waydroid Debian repository..."
                /usr/bin/apt-get install -y curl ca-certificates extrepo || /usr/bin/apt-get install -y curl ca-certificates
                if command -v extrepo >/dev/null 2>&1; then
                    /usr/bin/extrepo enable waydroid
                    /usr/bin/apt-get update
                    /usr/bin/apt-get install -y waydroid wl-clipboard
                else
                    /usr/bin/curl -fsSL https://repo.waydro.id/waydroid.gpg -o /usr/share/keyrings/waydroid.gpg
                    echo "deb [signed-by=/usr/share/keyrings/waydroid.gpg] https://repo.waydro.id/ trixie main" > /etc/apt/sources.list.d/waydroid.list
                    /usr/bin/apt-get update
                    /usr/bin/apt-get install -y waydroid wl-clipboard
                fi
            fi
        fi
        if [ ! -f /var/lib/waydroid/waydroid.cfg ]; then
            echo "Initializing Waydroid Android image (this downloads ~1 GB once)..."
            /usr/bin/waydroid init -s VANILLA -f
        fi
        /usr/bin/systemctl enable --now waydroid-container.service 2>/dev/null || true
        ;;

    waydroid-start)
        /usr/bin/systemctl start waydroid-container.service
        ;;

    waydroid-restart)
        /usr/bin/systemctl restart waydroid-container.service
        ;;

    waydroid-force-stop)
        pkg="${1:-}"
        [[ "$pkg" =~ ^[a-zA-Z0-9._]+$ ]] || { echo "ERROR: Invalid Android package '$pkg'" >&2; exit 1; }
        /usr/bin/waydroid shell am force-stop "$pkg" >/dev/null 2>&1 || true
        ;;

    waydroid-uninstall)
        pkg="${1:-}"
        [[ "$pkg" =~ ^[a-zA-Z0-9._]+$ ]] || { echo "ERROR: Invalid Android package '$pkg'" >&2; exit 1; }
        /usr/bin/waydroid shell pm uninstall "$pkg"
        ;;

    waydroid-remove)
        /usr/bin/systemctl stop waydroid-container.service 2>/dev/null || true
        /usr/bin/systemctl disable waydroid-container.service 2>/dev/null || true
        if /usr/bin/dpkg-query -W -f='${Status}' waydroid 2>/dev/null | grep -q "install ok installed"; then
            /usr/bin/apt-get remove --purge -y waydroid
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
Exec=${EXTRAS}/apk-open.sh %f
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
Exec=${EXTRAS}/exe-open.sh %f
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

    *)
        echo "Usage: apt-wrapper.sh {sync|install|install-deb|remove|upgrade|setup-flatpak|setup-reef|remove-reef|npm-install|npm-remove|docker-setup|waydroid-*|register-*-mime}" >&2
        exit 1
        ;;
esac
