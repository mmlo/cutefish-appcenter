// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#include "repos_dialog.h"
#include "backend.h"

#include <algorithm>
#include <cstdio>
#include <sstream>

#include <nlohmann/json.hpp>

#include "base/i18n.h"
#include "base/process.h"
#include "ui/application.h"
#include "ui/cell_layout.h"
#include "ui/dialog_window.h"
#include "ui/label.h"
#include "ui/layout.h"
#include "ui/scroll_bar.h"
#include "ui/scroll_view.h"
#include "ui/segmented_control.h"
#include "ui/switch.h"
#include "ui/text_field.h"
#include "ui/theme.h"
#include "widgets/card.h"
#include "widgets/listrow.h"
#include "widgets/metrics.h"
#include "widgets/sections.h"

using namespace cutefish;
using namespace cutefish::ui;
using cutefish::i18n::tr;
using json = nlohmann::json;

namespace appcenter {

namespace {

class ScrollBody : public View
{
public:
    ScrollBody()
    {
        column = addChild<ColumnLayout>();
        column->setSpacing(metrics::sectionSpacing);
    }

    SizeF sizeHint() const override
    {
        const SizeF s = column->sizeHint();
        return {s.width, s.height + 16.0};
    }

    double heightForWidth(double width) const override
    {
        return column->heightForWidth(width) + 16.0;
    }

    ColumnLayout* column = nullptr;

protected:
    void layout() override
    {
        const double w = geometry().width;
        const double h = std::max(column->heightForWidth(w), geometry().height - 16.0);
        column->setGeometry({0.0, 0.0, w, h});
    }
};

static void clearChildren(View* parent)
{
    if (!parent)
        return;
    while (!parent->children().empty())
        parent->takeChild(parent->children().back().get());
}

static std::string formatDouble(double v, int decimals)
{
    char buf[32];
    std::snprintf(buf, sizeof(buf), decimals == 0 ? "%.0f" : "%.1f", v);
    return buf;
}

class AddRepoModal : public FormDialog
{
public:
    AddRepoModal(Window& parent,
                 bool isDebian,
                 std::function<void(std::vector<std::string>)> onSubmit)
        : FormDialog(parent, tr("Add Repository"), 520)
        , m_isDebian(isDebian)
        , m_onSubmit(std::move(onSubmit))
    {
        auto* card = content()->addChild<Card>(Card::Style::List);
        card->setLayoutHints({.fillWidth = true});

        if (m_isDebian) {
            m_f1 = card->addChild<TextFieldRow>(tr("ID"), 320);
            m_f1->field()->setPlaceholder("mozilla");
            m_f2 = card->addChild<TextFieldRow>(tr("URI"), 320);
            m_f2->field()->setPlaceholder("https://packages.mozilla.org/apt");
            m_f3 = card->addChild<TextFieldRow>(tr("Suite"), 320);
            m_f3->field()->setPlaceholder("mozilla");
            m_f4 = card->addChild<TextFieldRow>(tr("Components"), 320);
            m_f4->field()->setText("main");
            m_f5 = card->addChild<TextFieldRow>(tr("GPG Key URL"), 320);
            m_f5->field()->setPlaceholder(tr("Optional HTTPS key URL"));
        } else {
            m_f1 = card->addChild<TextFieldRow>(tr("Name"), 320);
            m_f1->field()->setPlaceholder("cutefish");
            m_f2 = card->addChild<TextFieldRow>(tr("Server URL"), 320);
            m_f2->field()->setPlaceholder("https://example.org/arch/$repo/os/$arch");
            m_f3 = card->addChild<TextFieldRow>(tr("SigLevel"), 320);
            m_f3->field()->setText("Required DatabaseOptional");
        }

        m_hint = content()->addChild<Footnote>(
            m_isDebian
                ? tr("Creates a DEB822 .sources entry and automatically rolls back if apt-get update fails.")
                : tr("Adds a [section] to pacman.conf and automatically rolls back if pacman -Sy fails."));
        m_hint->setLayoutHints({.fillWidth = true});

        m_err = content()->addChild<Label>();
        m_err->setLayoutHints({.fillWidth = true});
        m_err->setVisible(false);

        auto* btns = addButtonRow();
        auto* cancelBtn = btns->addChild<DialogButton>(tr("Cancel"));
        cancelBtn->onClicked = [this] { requestClose(); };
        auto* addBtn = btns->addChild<DialogButton>(tr("Add"), true);
        addBtn->onClicked = [this] { submit(); };
    }

private:
    void submit()
    {
        auto showErr = [this](const std::string& msg) {
            m_err->setText(msg);
            m_err->setColor(cutefish::ui::accent::red);
            m_err->setVisible(true);
        };

        const std::string v1 = m_f1 ? m_f1->field()->text() : "";
        const std::string v2 = m_f2 ? m_f2->field()->text() : "";
        const std::string v3 = m_f3 ? m_f3->field()->text() : "";
        if (v1.empty() || v2.empty() || v3.empty()) {
            showErr(tr("Please fill in all required repository fields."));
            return;
        }
        std::vector<std::string> args;
        if (m_isDebian) {
            const std::string comps = m_f4 ? m_f4->field()->text() : "main";
            const std::string key = m_f5 ? m_f5->field()->text() : "";
            if (comps.empty()) {
                showErr(tr("Components cannot be empty (e.g. main)."));
                return;
            }
            args = {"repo-add", v1, v2, v3, comps, key};
        } else {
            args = {"repo-add", v1, v2, v3};
        }
        auto cb = std::move(m_onSubmit);
        requestClose();
        if (cb)
            cb(std::move(args));
    }

    bool m_isDebian;
    std::function<void(std::vector<std::string>)> m_onSubmit;
    TextFieldRow* m_f1 = nullptr;
    TextFieldRow* m_f2 = nullptr;
    TextFieldRow* m_f3 = nullptr;
    TextFieldRow* m_f4 = nullptr;
    TextFieldRow* m_f5 = nullptr;
    Footnote* m_hint = nullptr;
    Label* m_err = nullptr;
};

class AddFlatpakRemoteModal : public FormDialog
{
public:
    AddFlatpakRemoteModal(Window& parent,
                          std::function<void(std::string, std::string)> onSubmit)
        : FormDialog(parent, tr("Add Flatpak Remote"), 500)
        , m_onSubmit(std::move(onSubmit))
    {
        auto* card = content()->addChild<Card>(Card::Style::List);
        card->setLayoutHints({.fillWidth = true});

        m_name = card->addChild<TextFieldRow>(tr("Remote Name"), 300);
        m_name->field()->setPlaceholder("flathub-beta");
        m_url = card->addChild<TextFieldRow>(tr(".flatpakrepo URL"), 300);
        m_url->field()->setPlaceholder("https://dl.flathub.org/beta-repo/flathub-beta.flatpakrepo");

        m_err = content()->addChild<Label>();
        m_err->setLayoutHints({.fillWidth = true});
        m_err->setVisible(false);

        auto* btns = addButtonRow();
        auto* cancelBtn = btns->addChild<DialogButton>(tr("Cancel"));
        cancelBtn->onClicked = [this] { requestClose(); };
        auto* addBtn = btns->addChild<DialogButton>(tr("Add"), true);
        addBtn->onClicked = [this] {
            const std::string n = m_name->field()->text();
            const std::string u = m_url->field()->text();
            if (n.empty() || u.rfind("https://", 0) != 0) {
                m_err->setText(tr("Enter a valid remote name and an https:// .flatpakrepo URL."));
                m_err->setColor(cutefish::ui::accent::red);
                m_err->setVisible(true);
                return;
            }
            auto cb = std::move(m_onSubmit);
            requestClose();
            if (cb)
                cb(n, u);
        };
    }

private:
    std::function<void(std::string, std::string)> m_onSubmit;
    TextFieldRow* m_name = nullptr;
    TextFieldRow* m_url = nullptr;
    Label* m_err = nullptr;
};

} // namespace

ReposDialog::ReposDialog(Window& parent, RunActionFn runAction)
    : FormDialog(parent, tr("Repositories & Fastest Mirror"), 720)
    , m_parent(parent)
    , m_runAction(std::move(runAction))
{
    setFixedHeight(620);

    m_modeBar = content()->addChild<SegmentedControl>(
        std::vector<std::string>{tr("Repositories"), tr("Fastest Mirror")},
        SegmentedControl::Style::Segmented);
    m_modeBar->setLayoutHints({.fillWidth = true});
    m_modeBar->setCurrentIndex(0, false);
    m_modeBar->onCurrentChanged = [this](int idx) { showSection(idx); };

    m_reposScroll = content()->addChild<ScrollView>();
    m_reposScroll->setVerticalBarPadding(ScrollBar::inset, ScrollBar::inset);
    m_reposScroll->setLayoutHints({.fillWidth = true, .fillHeight = true});
    auto* reposBody = m_reposScroll->setContent<ScrollBody>();
    m_reposCol = reposBody->column;

    m_mirrorScroll = content()->addChild<ScrollView>();
    m_mirrorScroll->setVerticalBarPadding(ScrollBar::inset, ScrollBar::inset);
    m_mirrorScroll->setLayoutHints({.fillWidth = true, .fillHeight = true});
    auto* mirrorBody = m_mirrorScroll->setContent<ScrollBody>();
    m_mirrorCol = mirrorBody->column;
    m_mirrorScroll->setVisible(false);

    auto* btns = addButtonRow();
    m_syncBtn = btns->addChild<DialogButton>(tr("Sync Databases"));
    m_syncBtn->onClicked = [this] {
        executeMutation(tr("Sync Package Databases"), {"repo-sync"});
    };
    m_closeBtn = btns->addChild<DialogButton>(tr("Close"), true);
    m_closeBtn->onClicked = [this] { requestClose(); };

    onShown = [this] { reload(); };
}

ReposDialog::~ReposDialog()
{
    *m_alive = false;
    if (m_listProc && m_listProc->isRunning())
        m_listProc->kill();
    if (m_benchProc && m_benchProc->isRunning())
        m_benchProc->kill();
}

void ReposDialog::showSection(int index)
{
    if (m_reposScroll)
        m_reposScroll->setVisible(index == 0);
    if (m_mirrorScroll)
        m_mirrorScroll->setVisible(index == 1);
}

void ReposDialog::openSection(int index, bool autoBenchmark)
{
    if (m_modeBar)
        m_modeBar->setCurrentIndex(index, false);
    showSection(index);
    if (autoBenchmark && index == 1) {
        if (!m_loadingList && !m_official.empty()) {
            m_pendingAutoBenchmark = false;
            startBenchmark();
        } else {
            m_pendingAutoBenchmark = true;
        }
    } else {
        m_pendingAutoBenchmark = false;
    }
}

void ReposDialog::reload()
{
    if (m_loadingList)
        return;
    m_loadingList = true;
    m_listStdout.clear();

    if (m_reposCol && m_official.empty()) {
        clearChildren(m_reposCol);
        auto* loading = m_reposCol->addChild<Label>(tr("Loading configured repositories…"));
        loading->setLayoutHints({.fillWidth = true});
    }

    auto alive = m_alive;
    m_listProc = std::make_unique<base::Process>(&Application::instance()->loop());
    m_listProc->onStandardOutput = [this, alive](std::string_view chunk) {
        if (*alive)
            m_listStdout += chunk;
    };
    m_listProc->onFinished = [this, alive](int code, bool crashed) {
        if (!*alive)
            return;
        m_loadingList = false;
        if (!crashed && code == 0 && !m_listStdout.empty()) {
            try {
                const json j = json::parse(m_listStdout);
                m_distro = j.value("distro", backend::isDebian() ? "debian" : "arch");

                m_official.clear();
                for (const auto& item : j.value("official", json::array())) {
                    m_official.push_back({
                        item.value("id", ""),
                        item.value("name", ""),
                        item.value("description", ""),
                        item.value("enabled", false),
                        item.value("protected", false),
                    });
                }

                m_thirdParty.clear();
                for (const auto& item : j.value("third_party", json::array())) {
                    m_thirdParty.push_back({
                        item.value("id", ""),
                        item.value("name", ""),
                        item.value("uri", ""),
                        item.value("suite", ""),
                        item.value("components", ""),
                        item.value("file", ""),
                        item.value("enabled", false),
                        item.value("protected", false),
                    });
                }

                const auto fp = j.value("flatpak", json::object());
                m_flatpakInstalled = fp.value("installed", false);
                m_flatpakRemotes.clear();
                for (const auto& item : fp.value("remotes", json::array())) {
                    m_flatpakRemotes.push_back({
                        item.value("name", ""),
                        item.value("title", ""),
                        item.value("url", ""),
                        item.value("scope", "system"),
                        item.value("enabled", false),
                    });
                }

                const auto mir = j.value("current_mirror", json::object());
                m_currentMirrorUrl = mir.value("url", "");
                m_currentMirrorLabel = mir.value("label", "");
            } catch (...) {
            }
        }
        rebuildReposPage();
        rebuildMirrorPage();
        if (m_pendingAutoBenchmark) {
            m_pendingAutoBenchmark = false;
            startBenchmark();
        }
    };

    if (!m_listProc->start(backend::helperPath("run-install.sh"), {"repo-list"})) {
        m_loadingList = false;
        rebuildReposPage();
        rebuildMirrorPage();
    }
}

void ReposDialog::rebuildReposPage()
{
    if (!m_reposCol)
        return;
    clearChildren(m_reposCol);

    const bool isDebian = (m_distro == "debian");

    // ── 1. Official Repositories ──
    auto* offSec = m_reposCol->addChild<Section>(tr("Official Repositories"));
    offSec->setLayoutHints({.fillWidth = true});
    auto* offCard = offSec->addChild<Card>(Card::Style::List);
    offCard->setLayoutHints({.fillWidth = true});

    if (m_official.empty()) {
        auto* empty = offCard->addChild<InfoRow>(tr("Status"), tr("Could not inspect official repositories."));
        empty->setLayoutHints({.fillWidth = true});
    } else {
        for (const auto& rep : m_official) {
            auto* row = offCard->addChild<SwitchRow>(
                rep.isProtected ? (rep.name + "  [" + std::string(tr("Required")) + "]") : rep.name);
            row->setChecked(rep.enabled);
            row->control()->setEnabled(!rep.isProtected);
            if (!rep.isProtected) {
                const std::string id = rep.id;
                const std::string name = rep.name;
                row->onToggled = [this, isDebian, id, name](bool checked) {
                    const std::string mode = checked ? "enable" : "disable";
                    if (isDebian) {
                        executeMutation(tr("Update Repository Component"),
                                        {"repo-set-component", id, mode});
                    } else {
                        executeMutation(tr("Update Pacman Repository"),
                                        {"repo-toggle", id, mode});
                    }
                };
            }
        }
    }

    auto* offNote = offSec->addChild<Footnote>(
        isDebian
            ? tr("Base Debian main repository is protected. Toggle contrib, non-free, non-free-firmware, or trixie-backports as needed.")
            : tr("Core and Extra repositories are protected. Enable multilib for Steam, 32-bit games, and Wine."));
    offNote->setLayoutHints({.fillWidth = true});

    // ── 2. Third-Party Repositories ──
    auto* tpSec = m_reposCol->addChild<Section>(tr("Third-Party Repositories"));
    tpSec->setLayoutHints({.fillWidth = true});
    auto* tpCard = tpSec->addChild<Card>(Card::Style::List);
    tpCard->setLayoutHints({.fillWidth = true});

    if (m_thirdParty.empty()) {
        auto* empty = tpCard->addChild<InfoRow>(tr("None"), tr("No third-party repositories configured."));
        empty->setLayoutHints({.fillWidth = true});
    } else {
        for (const auto& rep : m_thirdParty) {
            auto* row = tpCard->addChild<ListRow>();
            row->setInteractive(false);
            row->setHighlightOnPress(false);

            std::string title = rep.name;
            if (rep.isProtected)
                title += "  [" + std::string(tr("Protected")) + "]";
            row->setText(title);

            if (!rep.uri.empty()) {
                auto* uriLbl = row->addContent<Label>(rep.uri);
                uriLbl->setElide(Label::Elide::Right);
                uriLbl->setColor(Theme::current().disabledText);
                uriLbl->setLayoutHints({.fillWidth = true, .maximumWidth = 280});
            }

            if (!rep.isProtected) {
                auto* rmBtn = row->addContent<DialogButton>(tr("Remove"));
                rmBtn->setDestructive(true);
                const std::string target = isDebian ? rep.file : rep.id;
                const std::string label = rep.name;
                rmBtn->onClicked = [this, target, label] {
                    executeMutation(std::string(tr("Remove Repository")) + ": " + label,
                                    {"repo-remove", target});
                };

                auto* sw = row->addContent<Switch>();
                sw->setChecked(rep.enabled);
                setTrailingSwitchPadding(sw);
                sw->onToggled = [this, target, label](bool checked) {
                    executeMutation(std::string(tr("Update Repository")) + ": " + label,
                                    {"repo-toggle", target, checked ? "enable" : "disable"});
                };
            }
        }
    }

    auto* addTpRow = tpSec->addChild<RowLayout>();
    addTpRow->setLayoutHints({.fillWidth = true});
    auto* addTpBtn = addTpRow->addChild<DialogButton>(tr("+ Add Repository…"), true);
    addTpBtn->onClicked = [this] { openAddRepoDialog(); };

    // ── 3. Flatpak Remotes ──
    if (isDebian || m_flatpakInstalled) {
        auto* fpSec = m_reposCol->addChild<Section>(tr("Flatpak Remotes"));
        fpSec->setLayoutHints({.fillWidth = true});
        auto* fpCard = fpSec->addChild<Card>(Card::Style::List);
        fpCard->setLayoutHints({.fillWidth = true});

        if (!m_flatpakInstalled) {
            auto* info = fpCard->addChild<InfoRow>(
                tr("Flatpak"),
                tr("Not installed yet — add a remote below or install any Flatpak app to set up Flathub automatically."));
            info->setLayoutHints({.fillWidth = true});
        } else if (m_flatpakRemotes.empty()) {
            auto* info = fpCard->addChild<InfoRow>(tr("Flatpak"), tr("No Flatpak remotes configured."));
            info->setLayoutHints({.fillWidth = true});
        } else {
            for (const auto& rem : m_flatpakRemotes) {
                auto* row = fpCard->addChild<ListRow>();
                row->setInteractive(false);
                row->setHighlightOnPress(false);
                row->setText(rem.name + " (" + rem.scope + ")");

                if (!rem.url.empty()) {
                    auto* urlLbl = row->addContent<Label>(rem.url);
                    urlLbl->setElide(Label::Elide::Right);
                    urlLbl->setColor(Theme::current().disabledText);
                    urlLbl->setLayoutHints({.fillWidth = true, .maximumWidth = 260});
                }

                auto* rmBtn = row->addContent<DialogButton>(tr("Remove"));
                rmBtn->setDestructive(true);
                const std::string rName = rem.name;
                const std::string rScope = rem.scope;
                rmBtn->onClicked = [this, rName, rScope] {
                    executeMutation(std::string(tr("Remove Flatpak Remote")) + ": " + rName,
                                    {"flatpak-remote-remove", rName, rScope});
                };

                auto* sw = row->addContent<Switch>();
                sw->setChecked(rem.enabled);
                setTrailingSwitchPadding(sw);
                sw->onToggled = [this, rName, rScope](bool checked) {
                    executeMutation(std::string(tr("Update Flatpak Remote")) + ": " + rName,
                                    {"flatpak-remote-toggle", rName, checked ? "enable" : "disable", rScope});
                };
            }
        }

        auto* addFpRow = fpSec->addChild<RowLayout>();
        addFpRow->setLayoutHints({.fillWidth = true});
        auto* addFpBtn = addFpRow->addChild<DialogButton>(tr("+ Add Flatpak Remote…"));
        addFpBtn->onClicked = [this] { openAddFlatpakRemoteDialog(); };
    }
}

void ReposDialog::rebuildMirrorPage()
{
    if (!m_mirrorCol)
        return;
    clearChildren(m_mirrorCol);
    m_benchBtn = nullptr;
    m_applyTopBtn = nullptr;
    m_benchStatus = nullptr;

    const bool isDebian = (m_distro == "debian");

    // ── Active Mirror Summary ──
    auto* curSec = m_mirrorCol->addChild<Section>(tr("Current Mirror"));
    curSec->setLayoutHints({.fillWidth = true});
    auto* curCard = curSec->addChild<Card>(Card::Style::List);
    curCard->setLayoutHints({.fillWidth = true});

    auto* urlRow = curCard->addChild<InfoRow>(
        tr("Primary Server"),
        m_currentMirrorUrl.empty() ? std::string(tr("Default")) : m_currentMirrorUrl);
    urlRow->setLayoutHints({.fillWidth = true});

    if (!m_detectedCountry.empty()) {
        auto* regRow = curCard->addChild<InfoRow>(tr("Detected Country"), m_detectedCountry);
        regRow->setLayoutHints({.fillWidth = true});
    }

    // ── Benchmark Controls ──
    auto* ctrlSec = m_mirrorCol->addChild<Section>(tr("Connection Speed Benchmark"));
    ctrlSec->setLayoutHints({.fillWidth = true});

    auto* btnRow = ctrlSec->addChild<RowLayout>();
    btnRow->setSpacing(metrics::s);
    btnRow->setLayoutHints({.fillWidth = true});

    m_benchBtn = btnRow->addChild<DialogButton>(
        m_benchmarking ? tr("Testing Mirrors…") : tr("Test Fastest Mirrors"), true);
    m_benchBtn->setEnabled(!m_benchmarking);
    m_benchBtn->onClicked = [this] { startBenchmark(); };

    m_applyTopBtn = btnRow->addChild<DialogButton>(
        isDebian ? tr("Apply Fastest Mirror") : tr("Apply Top 5 Fastest Mirrors"));
    m_applyTopBtn->setEnabled(!m_benchmarking && !m_mirrors.empty());
    m_applyTopBtn->onClicked = [this, isDebian] {
        if (m_mirrors.empty())
            return;
        std::vector<std::string> args = {"mirror-set"};
        const size_t limit = isDebian ? 1 : std::min<size_t>(5, m_mirrors.size());
        for (size_t i = 0; i < limit; ++i)
            args.push_back(m_mirrors[i].serverLine);
        executeMutation(tr("Apply Fastest Mirror"), std::move(args));
    };

    m_benchStatus = ctrlSec->addChild<Label>(
        m_benchmarking
            ? tr("Measuring latency and download speed across regional mirrors…")
            : (m_mirrors.empty()
                   ? tr("Run a quick live download test against nearby mirrors to pick the fastest server for your connection.")
                   : std::string(tr("Ranked by lowest total download time and highest throughput. Changes verify and roll back automatically on error."))));
    m_benchStatus->setLayoutHints({.fillWidth = true});

    // ── Ranked Mirrors ──
    if (!m_mirrors.empty()) {
        auto* resSec = m_mirrorCol->addChild<Section>(tr("Fastest Mirrors Ranked"));
        resSec->setLayoutHints({.fillWidth = true});
        auto* resCard = resSec->addChild<Card>(Card::Style::List);
        resCard->setLayoutHints({.fillWidth = true});

        for (size_t i = 0; i < m_mirrors.size(); ++i) {
            const auto& m = m_mirrors[i];
            auto* row = resCard->addChild<ListRow>();
            row->setInteractive(false);
            row->setHighlightOnPress(false);

            std::string title = "#" + std::to_string(i + 1) + "  " + m.label;
            if (!m.country.empty())
                title += "  [" + m.country + "]";
            if (m.isCurrent)
                title += "  (" + std::string(tr("Active")) + ")";
            row->setText(title);

            const std::string stats = formatDouble(m.latencyMs, 0) + " ms  ·  " + formatDouble(m.speedMbps, 1) + " MB/s";
            auto* statsLbl = row->addContent<Label>(stats);
            statsLbl->setColor(i == 0 ? cutefish::ui::accent::green : Theme::current().disabledText);

            auto* useBtn = row->addContent<DialogButton>(m.isCurrent ? tr("Active") : tr("Use"));
            useBtn->setEnabled(!m.isCurrent);
            const std::string serverLine = m.serverLine;
            const std::string label = m.label;
            useBtn->onClicked = [this, serverLine, label] {
                executeMutation(std::string(tr("Switch Mirror")) + ": " + label,
                                {"mirror-set", serverLine});
            };
        }
    }
}

void ReposDialog::startBenchmark()
{
    if (m_benchmarking)
        return;
    m_benchmarking = true;
    m_benchStdout.clear();
    m_benchErrBuf.clear();
    rebuildMirrorPage();

    auto alive = m_alive;
    m_benchProc = std::make_unique<base::Process>(&Application::instance()->loop());
    m_benchProc->onStandardOutput = [this, alive](std::string_view chunk) {
        if (*alive)
            m_benchStdout += chunk;
    };
    m_benchProc->onStandardError = [this, alive](std::string_view chunk) {
        if (*alive)
            handleBenchmarkStderr(chunk);
    };
    m_benchProc->onFinished = [this, alive](int code, bool crashed) {
        if (!*alive)
            return;
        m_benchmarking = false;
        if (!crashed && code == 0 && !m_benchStdout.empty()) {
            try {
                const json j = json::parse(m_benchStdout);
                m_detectedCountry = j.value("country", "");
                m_mirrors.clear();
                for (const auto& item : j.value("mirrors", json::array())) {
                    m_mirrors.push_back({
                        item.value("url", ""),
                        item.value("server_line", item.value("url", "")),
                        item.value("label", ""),
                        item.value("country", ""),
                        item.value("latency_ms", 0.0),
                        item.value("speed_mbps", 0.0),
                        item.value("is_current", false),
                    });
                }
            } catch (...) {
            }
        }
        rebuildMirrorPage();
        if (m_benchStatus && m_mirrors.empty())
            m_benchStatus->setText(tr("Mirror benchmark failed or no reachable mirrors responded."));
    };

    if (!m_benchProc->start(backend::helperPath("run-install.sh"), {"repo-benchmark"})) {
        m_benchmarking = false;
        rebuildMirrorPage();
        if (m_benchStatus)
            m_benchStatus->setText(tr("Failed to launch mirror benchmark helper."));
    }
}

void ReposDialog::handleBenchmarkStderr(std::string_view chunk)
{
    m_benchErrBuf += chunk;
    size_t pos = 0;
    while (true) {
        const size_t nl = m_benchErrBuf.find('\n', pos);
        if (nl == std::string::npos) {
            m_benchErrBuf.erase(0, pos);
            break;
        }
        const std::string line = m_benchErrBuf.substr(pos, nl - pos);
        pos = nl + 1;

        if (line.rfind("PROGRESS\t", 0) == 0 && m_benchStatus) {
            std::istringstream iss(line);
            std::string tag, done, total, host;
            std::getline(iss, tag, '\t');
            std::getline(iss, done, '\t');
            std::getline(iss, total, '\t');
            std::getline(iss, host);
            m_benchStatus->setText(
                std::string(tr("Testing mirror")) + " " + done + "/" + total + " — " + host);
        }
    }
}

void ReposDialog::openAddRepoDialog()
{
    if (!window())
        return;
    const bool isDebian = (m_distro == "debian");
    auto alive = m_alive;
    m_childDialog = std::make_unique<AddRepoModal>(
        *window(), isDebian,
        [this, alive](std::vector<std::string> args) {
            if (*alive)
                executeMutation(tr("Add Repository"), std::move(args));
        });
    m_childDialog->onClosed = [this, alive] {
        if (*alive)
            m_childDialog.reset();
    };
    m_childDialog->show();
}

void ReposDialog::openAddFlatpakRemoteDialog()
{
    if (!window())
        return;
    auto alive = m_alive;
    m_childDialog = std::make_unique<AddFlatpakRemoteModal>(
        *window(),
        [this, alive](std::string name, std::string url) {
            if (*alive) {
                executeMutation(std::string(tr("Add Flatpak Remote")) + ": " + name,
                                {"flatpak-remote-add", name, url});
            }
        });
    m_childDialog->onClosed = [this, alive] {
        if (*alive)
            m_childDialog.reset();
    };
    m_childDialog->show();
}

void ReposDialog::executeMutation(const std::string& title, std::vector<std::string> args)
{
    if (!m_runAction)
        return;
    auto alive = m_alive;
    m_runAction(title, std::move(args), [this, alive](bool ok) {
        if (!*alive)
            return;
        reload();
        if (ok && onRepositoriesChanged)
            onRepositoriesChanged();
    });
}

} // namespace appcenter
