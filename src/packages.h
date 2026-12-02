// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <string>
#include <vector>

namespace appcenter {

struct Package
{
    std::string name;
    std::string version;
    std::string repository;
    std::string description;
    bool installed = false;
    std::string id; // Canonical ID for uninstall (e.g. Android pkg, Windows key/wine-desktop:..., or pacman name)
};

struct UpdateItem
{
    std::string source;     // "pacman", "aur", "npm", "android", "windows"
    std::string name;
    std::string oldVersion;
    std::string newVersion;
};

std::vector<Package> parseInstalled(const std::string& output);
std::vector<Package> parseSearch(const std::string& output, bool aur);
std::vector<Package> filter(const std::vector<Package>& packages, const std::string& query);
std::vector<UpdateItem> parseUpdates(const std::string& output);

} // namespace appcenter
