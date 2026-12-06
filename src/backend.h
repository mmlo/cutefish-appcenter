// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <string>

namespace appcenter::backend {

enum class Distro {
    Arch,
    Debian,
};

/** Returns the active distribution backend (env override > compile flag > runtime probe). */
Distro currentDistro();

bool isDebian();
bool isArch();

/** Directory holding run-install.sh and helper scripts/wrappers for this build. */
const char* extrasDir();
std::string helperPath(const char* filename);

/** Tab labels and backend repository identifiers for the active distro. */
const char* nativeTabLabel();
const char* communityTabLabel();
const char* nativeRepoKey();
const char* communityRepoKey();

/** System and remote curated catalog locations (kept separate per distro). */
const char* systemCatalogPath();
const char* catalogCacheFilename();
const char* defaultRemoteCatalogUrl();

/** Returns true if a native system package must be protected from UI removal. */
bool isProtectedPackage(const std::string& id);

/** Localized About dialog description matching the active distro edition. */
std::string aboutDescription();

} // namespace appcenter::backend
