// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include "widgets/formdialog.h"

#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace cutefish::base {
class Process;
}

namespace cutefish::ui {
class DialogButton;
class Label;
class ScrollView;
class SegmentedControl;
class View;
class Window;
}

namespace appcenter {

class Card;

class ReposDialog : public FormDialog
{
public:
    using RunActionFn = std::function<void(
        std::string title,
        std::vector<std::string> args,
        std::function<void(bool)> done)>;

    ReposDialog(cutefish::ui::Window& parent, RunActionFn runAction);
    ~ReposDialog() override;

    void reload();
    void openSection(int index, bool autoBenchmark = false);

    std::function<void()> onRepositoriesChanged;

private:
    struct OfficialRepo {
        std::string id;
        std::string name;
        std::string description;
        bool enabled = false;
        bool isProtected = false;
    };

    struct ThirdPartyRepo {
        std::string id;
        std::string name;
        std::string uri;
        std::string suite;
        std::string components;
        std::string file;
        bool enabled = false;
        bool isProtected = false;
    };

    struct FlatpakRemote {
        std::string name;
        std::string title;
        std::string url;
        std::string scope;
        bool enabled = false;
    };

    struct MirrorEntry {
        std::string url;
        std::string serverLine;
        std::string label;
        std::string country;
        double latencyMs = 0.0;
        double speedMbps = 0.0;
        bool isCurrent = false;
    };

    void showSection(int index);
    void rebuildReposPage();
    void rebuildMirrorPage();
    void startBenchmark();
    void handleBenchmarkStderr(std::string_view chunk);
    void openAddRepoDialog();
    void openAddFlatpakRemoteDialog();
    void executeMutation(const std::string& title, std::vector<std::string> args);

    cutefish::ui::Window& m_parent;
    RunActionFn m_runAction;

    cutefish::ui::SegmentedControl* m_modeBar = nullptr;
    cutefish::ui::ScrollView* m_reposScroll = nullptr;
    cutefish::ui::ScrollView* m_mirrorScroll = nullptr;
    cutefish::ui::View* m_reposCol = nullptr;
    cutefish::ui::View* m_mirrorCol = nullptr;

    cutefish::ui::DialogButton* m_syncBtn = nullptr;
    cutefish::ui::DialogButton* m_closeBtn = nullptr;
    cutefish::ui::DialogButton* m_benchBtn = nullptr;
    cutefish::ui::DialogButton* m_applyTopBtn = nullptr;
    cutefish::ui::Label* m_benchStatus = nullptr;

    std::unique_ptr<cutefish::base::Process> m_listProc;
    std::unique_ptr<cutefish::base::Process> m_benchProc;
    std::unique_ptr<FormDialog> m_childDialog;

    std::string m_listStdout;
    std::string m_benchStdout;
    std::string m_benchErrBuf;

    std::string m_distro = "arch";
    std::vector<OfficialRepo> m_official;
    std::vector<ThirdPartyRepo> m_thirdParty;
    bool m_flatpakInstalled = false;
    std::vector<FlatpakRemote> m_flatpakRemotes;
    std::string m_currentMirrorUrl;
    std::string m_currentMirrorLabel;
    std::string m_detectedCountry;
    std::vector<MirrorEntry> m_mirrors;
    bool m_loadingList = false;
    bool m_benchmarking = false;
    bool m_pendingAutoBenchmark = false;

    std::shared_ptr<bool> m_alive = std::make_shared<bool>(true);
};

} // namespace appcenter
