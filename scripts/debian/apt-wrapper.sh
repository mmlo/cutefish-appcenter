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

    repo-set-component)
        comp="${1:-}"
        mode="${2:-}"
        case "$comp" in
            contrib|non-free|non-free-firmware|backports) ;;
            *) echo "ERROR: Unsupported Debian component '$comp'" >&2; exit 1 ;;
        esac
        case "$mode" in
            enable|disable) ;;
            *) echo "ERROR: Invalid mode '$mode' (expected enable|disable)" >&2; exit 1 ;;
        esac

        codename=$(. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-trixie}" || echo trixie)
        [ -n "$codename" ] || codename="trixie"
        target=""
        if [ -f /etc/apt/sources.list.d/debian.sources ]; then
            target="/etc/apt/sources.list.d/debian.sources"
        elif [ -f /etc/apt/sources.list ]; then
            target="/etc/apt/sources.list"
        else
            echo "ERROR: No Debian sources configuration found." >&2
            exit 1
        fi

        bak=$(mktemp /tmp/cutefish-debian-src-XXXXXX)
        cp -p "$target" "$bak"
        cleanup_comp() { rm -f "$bak"; }
        trap cleanup_comp EXIT

        /usr/bin/python3 - "$target" "$codename" "$comp" "$mode" <<'PY'
import re, sys

path, codename, comp, mode = sys.argv[1:5]
text = open(path, encoding="utf-8", errors="replace").read()

if path.endswith(".sources"):
    raw_stanzas = re.split(r"\n\s*\n", text.strip())
    stanzas = []
    template = None
    backport_suite = f"{codename}-backports"
    found_backports = False

    for block in raw_stanzas:
        lines = block.splitlines()
        kv = {}
        last_k = ""
        for ln in lines:
            s = ln.strip()
            if not s or s.startswith("#"):
                continue
            if ln[0].isspace() and last_k:
                kv[last_k] = (kv[last_k] + " " + s).strip()
            elif ":" in ln:
                k, v = ln.split(":", 1)
                last_k = k.strip().lower()
                kv[last_k] = v.strip()

        suites = kv.get("suites", "").split()
        uris = kv.get("uris", "").split()
        is_sec = any("security" in s or "security" in u for s in suites for u in uris)
        if not is_sec and template is None and (codename in suites or f"{codename}-updates" in suites or "stable" in suites):
            template = dict(kv)

        if comp in ("contrib", "non-free", "non-free-firmware") and not is_sec:
            comps = kv.get("components", "main").split()
            if mode == "enable" and comp not in comps:
                comps.append(comp)
            elif mode == "disable" and comp in comps:
                comps = [c for c in comps if c != comp]
            if not comps:
                comps = ["main"]
            new_lines = []
            replaced = False
            for ln in lines:
                if re.match(r"^\s*Components\s*:", ln, re.I):
                    new_lines.append("Components: " + " ".join(comps))
                    replaced = True
                elif replaced and (ln.startswith(" ") or ln.startswith("\t")):
                    continue
                else:
                    new_lines.append(ln)
            if not replaced:
                new_lines.append("Components: " + " ".join(comps))
            stanzas.append("\n".join(new_lines))
        elif comp == "backports" and backport_suite in suites:
            found_backports = True
            if mode == "disable":
                new_suites = [s for s in suites if s != backport_suite]
                if not new_suites:
                    continue
                new_lines = [
                    ("Suites: " + " ".join(new_suites)) if re.match(r"^\s*Suites\s*:", ln, re.I) else ln
                    for ln in lines
                ]
                stanzas.append("\n".join(new_lines))
            else:
                new_lines = [
                    ("Enabled: yes") if re.match(r"^\s*Enabled\s*:", ln, re.I) else ln
                    for ln in lines
                ]
                stanzas.append("\n".join(new_lines))
        else:
            stanzas.append(block)

    if comp == "backports" and mode == "enable" and not found_backports:
        t = template or {
            "types": "deb",
            "uris": "https://deb.debian.org/debian",
            "components": "main",
            "signed-by": "/usr/share/keyrings/debian-archive-keyring.pgp",
        }
        new_stanza = [
            f"Types: {t.get('types', 'deb')}",
            f"URIs: {t.get('uris', 'https://deb.debian.org/debian')}",
            f"Suites: {backport_suite}",
            f"Components: {t.get('components', 'main')}",
        ]
        if t.get("signed-by"):
            new_stanza.append(f"Signed-By: {t['signed-by']}")
        stanzas.append("\n".join(new_stanza))

    open(path, "w", encoding="utf-8").write("\n\n".join(stanzas).rstrip() + "\n")
else:
    backport_suite = f"{codename}-backports"
    out = []
    has_bp = False
    base_uri = "https://deb.debian.org/debian"
    base_comps = ["main"]
    for raw in text.splitlines():
        s = raw.strip()
        if s.startswith("deb "):
            parts = s.split()
            idx = 1
            while idx < len(parts) and parts[idx].startswith("["):
                idx += 1
            if idx + 1 < len(parts):
                uri, suite, comps = parts[idx], parts[idx + 1], parts[idx + 2:]
                is_sec = ("security" in uri or "security" in suite)
                if not is_sec and suite == codename:
                    base_uri = uri
                    base_comps = list(comps)
                if comp in ("contrib", "non-free", "non-free-firmware") and not is_sec:
                    if mode == "enable" and comp not in comps:
                        comps.append(comp)
                    elif mode == "disable":
                        comps = [c for c in comps if c != comp]
                    if not comps:
                        comps = ["main"]
                    out.append(" ".join(parts[:idx + 2] + comps))
                    continue
                if comp == "backports" and suite == backport_suite:
                    has_bp = True
                    if mode == "disable":
                        continue
        out.append(raw)
    if comp == "backports" and mode == "enable" and not has_bp:
        out.append(f"deb {base_uri} {backport_suite} {' '.join(base_comps)}")
    open(path, "w", encoding="utf-8").write("\n".join(out).rstrip() + "\n")
PY
        echo "==> Updating APT package cache..."
        if ! /usr/bin/apt-get update -o APT::Update::Error-Mode=any; then
            echo "ERROR: apt-get update failed; rolling back $target..." >&2
            cp -p "$bak" "$target"
            /usr/bin/apt-get update -qq || true
            exit 1
        fi
        ;;

    repo-toggle)
        filename="${1:-}"
        mode="${2:-}"
        [[ "$filename" =~ ^[a-zA-Z0-9._-]+(\.sources|\.list)(\.disabled)?$ ]] || {
            echo "ERROR: Invalid repository filename '$filename'" >&2; exit 1; }
        case "$filename" in
            debian.sources|debian.sources.disabled|cutefish.list|cutefish.list.disabled|cutefish.sources|cutefish.sources.disabled)
                echo "ERROR: Cannot disable protected base repository '$filename'" >&2; exit 1 ;;
        esac
        case "$mode" in
            enable|disable) ;;
            *) echo "ERROR: Invalid mode '$mode'" >&2; exit 1 ;;
        esac
        src_path="/etc/apt/sources.list.d/$filename"
        [ -f "$src_path" ] || { echo "ERROR: Repository file not found: $filename" >&2; exit 1; }

        bak=$(mktemp /tmp/cutefish-repo-bak-XXXXXX)
        cp -p "$src_path" "$bak"
        target_path="$src_path"
        cleanup_tog() { rm -f "$bak"; }
        trap cleanup_tog EXIT

        if [[ "$filename" == *.sources || "$filename" == *.sources.disabled ]]; then
            base_name="${filename%.disabled}"
            if [ "$mode" = "enable" ]; then
                target_path="/etc/apt/sources.list.d/$base_name"
                [ "$src_path" != "$target_path" ] && mv "$src_path" "$target_path"
            fi
            /usr/bin/python3 - "$target_path" "$mode" <<'PY'
import re, sys
path, mode = sys.argv[1:3]
blocks = re.split(r"\n\s*\n", open(path, encoding="utf-8", errors="replace").read().strip())
out = []
for b in blocks:
    lines = [ln for ln in b.splitlines() if not re.match(r"^\s*Enabled\s*:", ln, re.I)]
    if mode == "disable":
        lines.append("Enabled: no")
    out.append("\n".join(lines))
open(path, "w", encoding="utf-8").write("\n\n".join(out).rstrip() + "\n")
PY
        else
            base_name="${filename%.disabled}"
            if [ "$mode" = "enable" ]; then
                target_path="/etc/apt/sources.list.d/$base_name"
                [ "$src_path" != "$target_path" ] && mv "$src_path" "$target_path"
                /usr/bin/python3 - "$target_path" <<'PY'
import re, sys
path = sys.argv[1]
lines = open(path, encoding="utf-8", errors="replace").read().splitlines()
out = []
for ln in lines:
    m = re.match(r"^\s*#\s*(deb(?:-src)?\s+.*)$", ln)
    out.append(m.group(1) if m else ln)
open(path, "w", encoding="utf-8").write("\n".join(out).rstrip() + "\n")
PY
            else
                target_path="/etc/apt/sources.list.d/$base_name.disabled"
                [ "$src_path" != "$target_path" ] && mv "$src_path" "$target_path"
            fi
        fi

        echo "==> Verifying repository with apt-get update..."
        if ! /usr/bin/apt-get update -o APT::Update::Error-Mode=any; then
            echo "ERROR: Repository verification failed; rolling back..." >&2
            rm -f "$target_path"
            cp -p "$bak" "$src_path"
            /usr/bin/apt-get update -qq || true
            exit 1
        fi
        ;;

    repo-add)
        repo_id="${1:-}"
        uri="${2:-}"
        suite="${3:-}"
        comps="${4:-}"
        key_url="${5:-}"
        [[ "$repo_id" =~ ^[a-z0-9][a-z0-9._-]{0,48}$ ]] || {
            echo "ERROR: Invalid repository ID '$repo_id' (use lowercase letters, digits, ., _, -)" >&2; exit 1; }
        case "$repo_id" in
            debian|cutefish) echo "ERROR: Reserved repository ID '$repo_id'" >&2; exit 1 ;;
        esac
        [[ "$uri" =~ ^https?://[a-zA-Z0-9._:/-]+$ ]] || {
            echo "ERROR: Invalid repository URI '$uri'" >&2; exit 1; }
        [[ "$suite" =~ ^[a-zA-Z0-9._/-]+$ ]] || {
            echo "ERROR: Invalid suite '$suite'" >&2; exit 1; }
        [[ "$comps" =~ ^[a-zA-Z0-9._\ -]+$ ]] || {
            echo "ERROR: Invalid components '$comps'" >&2; exit 1; }
        if [ -n "$key_url" ] && [[ ! "$key_url" =~ ^https://[a-zA-Z0-9._:/~%-]+$ ]]; then
            echo "ERROR: Signing key URL must use https://" >&2; exit 1
        fi

        src_file="/etc/apt/sources.list.d/cutefish-user-${repo_id}.sources"
        key_file=""
        if [ -n "$key_url" ]; then
            /usr/bin/mkdir -p /etc/apt/keyrings
            tmp_key=$(mktemp /tmp/cutefish-key-XXXXXX)
            echo "==> Downloading signing key from $key_url ..."
            if ! /usr/bin/curl -fsSL --connect-timeout 10 --max-time 30 -o "$tmp_key" "$key_url"; then
                rm -f "$tmp_key"
                echo "ERROR: Failed to download GPG signing key." >&2
                exit 1
            fi
            if grep -q "BEGIN PGP PUBLIC KEY BLOCK" "$tmp_key" 2>/dev/null; then
                key_file="/etc/apt/keyrings/cutefish-user-${repo_id}.asc"
            else
                key_file="/etc/apt/keyrings/cutefish-user-${repo_id}.gpg"
            fi
            /usr/bin/install -m 644 "$tmp_key" "$key_file"
            rm -f "$tmp_key"
        fi

        {
            echo "Types: deb"
            echo "URIs: $uri"
            echo "Suites: $suite"
            echo "Components: $comps"
            [ -n "$key_file" ] && echo "Signed-By: $key_file"
        } > "$src_file"
        /usr/bin/chmod 644 "$src_file"

        echo "==> Verifying repository with apt-get update..."
        if ! /usr/bin/apt-get update -o APT::Update::Error-Mode=any; then
            echo "ERROR: Repository verification failed; rolling back..." >&2
            rm -f "$src_file"
            [ -n "$key_file" ] && rm -f "$key_file"
            /usr/bin/apt-get update -qq || true
            exit 1
        fi
        ;;

    repo-remove)
        filename="${1:-}"
        [[ "$filename" =~ ^[a-zA-Z0-9._-]+(\.sources|\.list)(\.disabled)?$ ]] || {
            echo "ERROR: Invalid repository filename '$filename'" >&2; exit 1; }
        case "$filename" in
            debian.sources|debian.sources.disabled|cutefish.list|cutefish.list.disabled|cutefish.sources|cutefish.sources.disabled)
                echo "ERROR: Cannot remove protected base repository '$filename'" >&2; exit 1 ;;
        esac
        target="/etc/apt/sources.list.d/$filename"
        [ -f "$target" ] || { echo "ERROR: Repository file not found: $filename" >&2; exit 1; }
        rm -f "$target"
        if [[ "$filename" =~ ^cutefish-user-([a-z0-9._-]+)\.sources(\.disabled)?$ ]]; then
            uid="${BASH_REMATCH[1]}"
            rm -f "/etc/apt/keyrings/cutefish-user-${uid}.asc" "/etc/apt/keyrings/cutefish-user-${uid}.gpg" 2>/dev/null || true
        fi
        /usr/bin/apt-get update
        ;;

    mirror-set)
        mirror_uri="${1:-}"
        [[ "$mirror_uri" =~ ^https?://[a-zA-Z0-9._:/-]+$ ]] || {
            echo "ERROR: Invalid Debian mirror URI '$mirror_uri'" >&2; exit 1; }
        target=""
        if [ -f /etc/apt/sources.list.d/debian.sources ]; then
            target="/etc/apt/sources.list.d/debian.sources"
        elif [ -f /etc/apt/sources.list ]; then
            target="/etc/apt/sources.list"
        else
            echo "ERROR: Debian sources configuration not found." >&2; exit 1
        fi

        bak=$(mktemp /tmp/cutefish-mirror-bak-XXXXXX)
        cp -p "$target" "$bak"
        cleanup_mir() { rm -f "$bak"; }
        trap cleanup_mir EXIT

        /usr/bin/python3 - "$target" "$mirror_uri" <<'PY'
import re, sys
path, uri = sys.argv[1:3]
text = open(path, encoding="utf-8", errors="replace").read()
if path.endswith(".sources"):
    blocks = re.split(r"\n\s*\n", text.strip())
    out = []
    for block in blocks:
        lines = block.splitlines()
        kv = {}
        last_k = ""
        for ln in lines:
            s = ln.strip()
            if not s or s.startswith("#"):
                continue
            if ln[0].isspace() and last_k:
                kv[last_k] = (kv[last_k] + " " + s).strip()
            elif ":" in ln:
                k, v = ln.split(":", 1)
                last_k = k.strip().lower()
                kv[last_k] = v.strip()
        suites = kv.get("suites", "")
        uris = kv.get("uris", "")
        is_sec = ("security" in suites or "security" in uris)
        if not is_sec:
            new_lines = []
            replaced = False
            for ln in lines:
                if re.match(r"^\s*URIs\s*:", ln, re.I):
                    new_lines.append(f"URIs: {uri}")
                    replaced = True
                elif replaced and (ln.startswith(" ") or ln.startswith("\t")):
                    continue
                else:
                    new_lines.append(ln)
            if not replaced:
                new_lines.append(f"URIs: {uri}")
            out.append("\n".join(new_lines))
        else:
            out.append(block)
    open(path, "w", encoding="utf-8").write("\n\n".join(out).rstrip() + "\n")
else:
    out = []
    for raw in text.splitlines():
        s = raw.strip()
        if s.startswith("deb "):
            parts = s.split()
            idx = 1
            while idx < len(parts) and parts[idx].startswith("["):
                idx += 1
            if idx + 1 < len(parts):
                old_u, suite = parts[idx], parts[idx + 1]
                if "security" not in old_u and "security" not in suite:
                    parts[idx] = uri
                    out.append(" ".join(parts))
                    continue
        out.append(raw)
    open(path, "w", encoding="utf-8").write("\n".join(out).rstrip() + "\n")
PY
        echo "==> Verifying new Debian mirror $mirror_uri with apt-get update..."
        if ! /usr/bin/apt-get update -o APT::Update::Error-Mode=any; then
            echo "ERROR: Mirror verification failed; rolling back previous mirror..." >&2
            cp -p "$bak" "$target"
            /usr/bin/apt-get update -qq || true
            exit 1
        fi
        ;;

    flatpak-remote-toggle)
        name="${1:-}"
        mode="${2:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote name '$name'" >&2; exit 1; }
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
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote name '$name'" >&2; exit 1; }
        [[ "$url" =~ ^https://[a-zA-Z0-9._:/?=\&%-]+$ ]] || {
            echo "ERROR: Flatpak remote URL must use https://" >&2; exit 1; }
        if ! command -v flatpak >/dev/null 2>&1; then
            ensure_apt_cache
            /usr/bin/apt-get install -y flatpak ca-certificates
        fi
        exec /usr/bin/flatpak remote-add --if-not-exists --system "$name" "$url"
        ;;

    flatpak-remote-remove)
        name="${1:-}"
        [[ "$name" =~ ^[a-zA-Z0-9._-]+$ ]] || { echo "ERROR: Invalid Flatpak remote name '$name'" >&2; exit 1; }
        command -v flatpak >/dev/null 2>&1 || exit 0
        exec /usr/bin/flatpak remote-delete --force "$name"
        ;;

    *)
        echo "Usage: apt-wrapper.sh {sync|install|install-deb|remove|upgrade|setup-flatpak|setup-reef|remove-reef|repo-*|mirror-set|flatpak-remote-*|npm-*|docker-setup|waydroid-*|register-*-mime}" >&2
        exit 1
        ;;
esac
