// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#include "backend.h"

#include <cstdlib>
#include <filesystem>
#include <unordered_set>

#include "base/i18n.h"

#ifndef APPCENTER_EXTRAS_DIR
#define APPCENTER_EXTRAS_DIR "/usr/local/lib/cutefish-extras"
#endif

namespace appcenter::backend {

Distro currentDistro()
{
    static const Distro cached = []() -> Distro {
        if (const char* env = std::getenv("CUTEFISH_APPCENTER_BACKEND"); env && *env) {
            const std::string v(env);
            if (v == "debian" || v == "apt")
                return Distro::Debian;
            if (v == "arch" || v == "pacman")
                return Distro::Arch;
        }
#if defined(APPCENTER_BACKEND_DEBIAN)
        return Distro::Debian;
#elif defined(APPCENTER_BACKEND_ARCH)
        return Distro::Arch;
#else
        std::error_code ec;
        if (std::filesystem::exists("/usr/bin/apt-get", ec)
            && !std::filesystem::exists("/usr/bin/pacman", ec)) {
            return Distro::Debian;
        }
        return Distro::Arch;
#endif
    }();
    return cached;
}

bool isDebian()
{
    return currentDistro() == Distro::Debian;
}

bool isArch()
{
    return currentDistro() == Distro::Arch;
}

const char* extrasDir()
{
    if (const char* env = std::getenv("CUTEFISH_APPCENTER_EXTRAS_DIR"); env && *env)
        return env;
    return APPCENTER_EXTRAS_DIR;
}

std::string helperPath(const char* filename)
{
    return std::string(extrasDir()) + "/" + filename;
}

const char* nativeTabLabel()
{
    return isDebian() ? "APT" : "Pacman";
}

const char* communityTabLabel()
{
    return isDebian() ? "Flatpak" : "AUR";
}

const char* nativeRepoKey()
{
    return isDebian() ? "apt" : "pacman";
}

const char* communityRepoKey()
{
    return isDebian() ? "flatpak" : "aur";
}

const char* systemCatalogPath()
{
    return isDebian()
        ? "/usr/share/cutefish-appcenter/catalog/apps-debian.json"
        : "/usr/share/cutefish-appcenter/catalog/apps.json";
}

const char* catalogCacheFilename()
{
    return isDebian() ? "apps-debian.json" : "apps.json";
}

const char* defaultRemoteCatalogUrl()
{
    return isDebian()
        ? "https://raw.githubusercontent.com/mmlo/cutefish-appcenter/main/catalog/apps-debian.json"
        : "https://raw.githubusercontent.com/mmlo/cutefish-appcenter/main/catalog/apps.json";
}

bool isProtectedPackage(const std::string& id)
{
    static const std::unordered_set<std::string> kArchProtected = {
        "base", "linux", "linux-firmware", "systemd", "glibc", "gcc-libs",
        "bash", "coreutils", "filesystem", "util-linux", "shadow",
        "procps-ng", "pacman", "archlinux-keyring", "systemd-sysvcompat",
        "cutefish-toolkit", "cutefish-framework", "cutefish-compositor",
        "cutefish-core", "cutefish-settings", "cutefish-appcenter", "cutefish-icons",
        "cutefish-dm", "sddm", "networkmanager", "openssh", "dbus"
    };
    static const std::unordered_set<std::string> kDebianProtected = {
        "base-files", "base-passwd", "bash", "coreutils", "dash", "dpkg",
        "apt", "apt-utils", "debian-archive-keyring", "libc6", "libstdc++6",
        "systemd", "systemd-sysv", "linux-image-amd64", "dbus", "network-manager",
        "polkitd", "openssh-client", "openssh-server",
        "cutefish-toolkit", "cutefish-framework", "cutefish-compositor",
        "cutefish-core", "cutefish-settings", "cutefish-appcenter", "cutefish-icon-theme",
        "cutefish-dm", "cutefish-desktop"
    };
    const auto& set = isDebian() ? kDebianProtected : kArchProtected;
    return set.count(id) != 0;
}

std::string aboutDescription()
{
    if (isDebian()) {
        return cutefish::i18n::tr(
            "Cutefish OS (Debian Edition)\nUnified App Center (APT, Flatpak, AppImage, macOS Reef) by @mmlo");
    }
    return cutefish::i18n::tr(
        "Cutefish OS (Arch Linux) — Beta 1\nArch Linux port & App Center by @mmlo");
}

} // namespace appcenter::backend
