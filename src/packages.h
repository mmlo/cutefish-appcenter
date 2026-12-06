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
    std::string id;       // Canonical ID for install/uninstall (e.g. pacman/apt pkg, AUR pkg, Flatpak ID, AppImage ID, cask token, Android pkg)
    std::string iconPath; // Local icon file path (.jxl/.png/.svg/.icns) if available
};

struct UpdateItem
{
    std::string source;     // "pacman", "apt", "aur", "flatpak", "appimage", "npm", "android", "windows", "macos"
    std::string name;
    std::string oldVersion;
    std::string newVersion;
};

std::vector<Package> parseInstalled(const std::string& output);
std::vector<Package> parseSearch(const std::string& output, const std::string& defaultRepo = {});
std::vector<Package> parseSearch(const std::string& output, bool aur);
std::vector<Package> filter(const std::vector<Package>& packages, const std::string& query);
std::vector<UpdateItem> parseUpdates(const std::string& output);

} // namespace appcenter
