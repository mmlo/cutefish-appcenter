// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <array>
#include <functional>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace cutefish::ui {
class AboutDialog;
class Label;
class Menu;
class ScrollView;
class TabBar;
class View;
class Window;
}

namespace appcenter {

class CatalogSyncer;
class InstallDialog;
class InstalledChecker;
class ReposDialog;

class AppCenterWindow
{
public:
    AppCenterWindow();
    ~AppCenterWindow();

    cutefish::ui::Window& window() const { return *m_window; }

    void show();
    void activate(const std::string& activationToken = {});
    void switchToTab(const std::string& name, const std::string& activationToken = {});
    void installLocalApk(const std::string& apkPath, const std::string& activationToken = {});
    void installLocalAppImage(const std::string& appImagePath, const std::string& activationToken = {});

private:
    struct CuratedEntry {
        std::string key;
        std::string source;
        std::string package;
        std::function<void(bool)> setInstalled;
        std::function<void(const std::string&)> setUpdate;
    };

    struct GatedCategory {
        std::string requiresKey;
        cutefish::ui::View* notice = nullptr;
        std::vector<std::function<void(bool)>> setLockedCallbacks;
    };

    void buildCurated();
    void showTab(int index);
    void showHeaderMenu(cutefish::ui::View* anchor);
    void showRepositories(int initialSection = 0, bool autoBenchmark = false);
    void syncDatabases();
    void showAbout();
    void refreshCurated();
    void syncCatalog();
    void onUpdatesAvailable(std::unordered_map<std::string, std::string> updates);
    void updateTabLabels(size_t updateCount);

    std::unique_ptr<cutefish::ui::Window> m_window;
    cutefish::ui::TabBar* m_tabBar = nullptr;
    cutefish::ui::ScrollView* m_curatedScroll = nullptr;
    cutefish::ui::View* m_curated = nullptr;
    cutefish::ui::Label* m_updateBanner = nullptr;
    std::array<cutefish::ui::View*, 7> m_tabs{};
    std::vector<cutefish::ui::View*> m_curatedSections;
    std::vector<CuratedEntry> m_curatedEntries;
    std::vector<GatedCategory> m_gatedCategories;
    std::unordered_map<std::string, std::string> m_pendingUpdates;
    std::string m_loadedCatalogText;
    std::unique_ptr<InstalledChecker> m_checker;
    std::unique_ptr<CatalogSyncer> m_catalogSyncer;
    std::unique_ptr<InstallDialog> m_apkDialog;
    std::unique_ptr<InstallDialog> m_appImageDialog;
    std::unique_ptr<InstallDialog> m_syncDialog;
    std::unique_ptr<ReposDialog> m_reposDialog;
    std::unique_ptr<cutefish::ui::Menu> m_headerMenu;
    std::unique_ptr<cutefish::ui::AboutDialog> m_about;
};

} // namespace appcenter
