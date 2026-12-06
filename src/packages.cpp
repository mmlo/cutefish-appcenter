// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#include "packages.h"

#include <algorithm>
#include <cctype>

namespace appcenter {

namespace {

std::vector<std::string> lines(const std::string& text)
{
    std::vector<std::string> result;
    size_t start = 0;
    while (start <= text.size()) {
        size_t end = text.find('\n', start);
        if (end == std::string::npos) end = text.size();
        std::string line = text.substr(start, end - start);
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        result.push_back(line);
        if (end == text.size()) break;
        start = end + 1;
    }
    return result;
}

std::string trim(std::string value)
{
    const auto first = value.find_first_not_of(" \t");
    if (first == std::string::npos) return {};
    const auto last = value.find_last_not_of(" \t");
    return value.substr(first, last - first + 1);
}

std::string toLower(std::string s)
{
    for (char& c : s)
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

} // namespace

std::vector<Package> parseInstalled(const std::string& output)
{
    std::vector<Package> result;
    for (const std::string& line : lines(output)) {
        if (line.empty()) continue;
        // Unified format from run-install.sh list-installed:
        //   source\tid\tversion\tdisplay_name
        const size_t t1 = line.find('\t');
        if (t1 != std::string::npos) {
            const size_t t2 = line.find('\t', t1 + 1);
            const size_t t3 = (t2 != std::string::npos) ? line.find('\t', t2 + 1) : std::string::npos;
            if (t2 != std::string::npos) {
                const std::string src = trim(line.substr(0, t1));
                const std::string id = trim(line.substr(t1 + 1, t2 - t1 - 1));
                const std::string ver = (t3 != std::string::npos)
                    ? trim(line.substr(t2 + 1, t3 - t2 - 1))
                    : trim(line.substr(t2 + 1));
                const std::string display = (t3 != std::string::npos) ? trim(line.substr(t3 + 1)) : id;
                if (!id.empty()) {
                    Package pkg;
                    pkg.name = display.empty() ? id : display;
                    pkg.version = ver;
                    pkg.repository = (src == "android")  ? "android"
                                   : (src == "windows")  ? "windows"
                                   : (src == "macos")    ? "macos"
                                   : (src == "appimage") ? "appimage"
                                   : (src == "flatpak")  ? "flatpak"
                                                         : "installed";
                    pkg.description = (src == "android")  ? id
                                    : (src == "windows")  ? "Windows (Wine)"
                                    : (src == "macos")    ? "macOS (Reef)"
                                    : (src == "appimage") ? "AppImage (Portable)"
                                    : (src == "flatpak")  ? "Flatpak (Flathub)"
                                                          : std::string();
                    pkg.installed = true;
                    pkg.id = id;
                    result.push_back(std::move(pkg));
                }
                continue;
            }
        }
        // Fallback: plain `pacman -Q` ("name version")
        const size_t space = line.find(' ');
        if (space == std::string::npos || space == 0) continue;
        const std::string name = line.substr(0, space);
        result.push_back({name, line.substr(space + 1), "installed", {}, true, name});
    }
    auto rank = [](const std::string& repo) -> int {
        if (repo == "android")  return 0;
        if (repo == "windows")  return 1;
        if (repo == "macos")    return 2;
        if (repo == "appimage") return 3;
        if (repo == "flatpak")  return 4;
        return 5;
    };
    std::sort(result.begin(), result.end(), [&](const Package& a, const Package& b) {
        const int ra = rank(a.repository);
        const int rb = rank(b.repository);
        if (ra != rb) return ra < rb;
        return toLower(a.name) < toLower(b.name);
    });
    return result;
}

std::vector<Package> parseSearch(const std::string& output, bool aur)
{
    return parseSearch(output, aur ? std::string("aur") : std::string());
}

std::vector<Package> parseSearch(const std::string& output, const std::string& defaultRepo)
{
    constexpr size_t kParseLimit = 1000;
    std::vector<Package> result;
    result.reserve(std::min<size_t>(kParseLimit, output.size() / 80 + 1));
    const auto list = lines(output);
    for (size_t i = 0; i < list.size(); ++i) {
        const std::string& line = list[i];
        if (line.empty())
            continue;

        // Structured rich format from appmeta-helper.py:
        //   RICH\trepo\tid\tdisplay_name\tversion\tinstalled(0|1)\ticon_path\tdescription
        if (line.rfind("RICH\t", 0) == 0) {
            std::vector<std::string> cols;
            size_t pos = 5;
            for (int c = 0; c < 6; ++c) {
                size_t tab = line.find('\t', pos);
                if (tab == std::string::npos) break;
                cols.push_back(line.substr(pos, tab - pos));
                pos = tab + 1;
            }
            if (cols.size() == 6) {
                Package pkg;
                const std::string rawRepo = trim(cols[0]);
                pkg.repository = !rawRepo.empty() ? rawRepo : (defaultRepo.empty() ? "installed" : defaultRepo);
                pkg.id = trim(cols[1]);
                pkg.name = trim(cols[2]);
                if (pkg.name.empty()) pkg.name = pkg.id;
                pkg.version = trim(cols[3]);
                pkg.installed = (trim(cols[4]) == "1");
                pkg.iconPath = trim(cols[5]);
                pkg.description = trim(line.substr(pos));
                if (!pkg.id.empty()) {
                    result.push_back(std::move(pkg));
                    if (result.size() >= kParseLimit)
                        break;
                }
            }
            continue;
        }

        if (line.front() == ' ' || line.front() == '\t')
            continue;
        const size_t slash = line.find('/');
        if (slash == std::string::npos) continue;
        const std::string repository = line.substr(0, slash);
        const std::string rest = line.substr(slash + 1);
        const size_t space = rest.find(' ');
        if (space == std::string::npos || space == 0) continue;
        Package package;
        package.name = rest.substr(0, space);
        package.id = package.name;
        package.version = rest.substr(space + 1);
        package.installed = package.version.find("[installed]") != std::string::npos
                         || package.version.find("[instalado]") != std::string::npos;
        const size_t bracket = package.version.find(" [");
        if (bracket != std::string::npos)
            package.version = trim(package.version.substr(0, bracket));
        package.repository = !repository.empty() ? repository : defaultRepo;
        if (i + 1 < list.size() && !list[i + 1].empty()
            && (list[i + 1].front() == ' ' || list[i + 1].front() == '\t')) {
            package.description = trim(list[++i]);
        }
        result.push_back(std::move(package));
        if (result.size() >= kParseLimit)
            break;
    }
    return result;
}

std::vector<Package> filter(const std::vector<Package>& packages, const std::string& query)
{
    const std::string q = toLower(trim(query));
    if (q.empty())
        return packages;
    std::vector<Package> out;
    out.reserve(packages.size());
    for (const auto& pkg : packages) {
        if (toLower(pkg.name).find(q) != std::string::npos
            || toLower(pkg.description).find(q) != std::string::npos
            || toLower(pkg.id).find(q) != std::string::npos) {
            out.push_back(pkg);
        }
    }
    return out;
}

std::vector<UpdateItem> parseUpdates(const std::string& output)
{
    std::vector<UpdateItem> result;
    for (const std::string& line : lines(output)) {
        if (line.empty()) continue;
        const size_t t1 = line.find('\t');
        if (t1 == std::string::npos) continue;
        const size_t t2 = line.find('\t', t1 + 1);
        if (t2 == std::string::npos) continue;
        const size_t t3 = line.find('\t', t2 + 1);
        if (t3 == std::string::npos) continue;
        UpdateItem item;
        item.source = trim(line.substr(0, t1));
        item.name = trim(line.substr(t1 + 1, t2 - t1 - 1));
        item.oldVersion = trim(line.substr(t2 + 1, t3 - t2 - 1));
        item.newVersion = trim(line.substr(t3 + 1));
        if (!item.name.empty())
            result.push_back(std::move(item));
    }
    return result;
}

} // namespace appcenter
