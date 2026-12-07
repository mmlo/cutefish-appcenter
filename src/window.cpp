// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#include "window.h"
#include "backend.h"
#include "packages.h"
#include "repos_dialog.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <unordered_set>

#include <nlohmann/json.hpp>

#include "base/i18n.h"
#include "base/locale.h"
#include "base/paths.h"
#include "base/process.h"
#include "base/settings.h"
#include "base/timer.h"
#include "ui/about_dialog.h"
#include "ui/application.h"
#include "ui/button.h"
#include "ui/cell_layout.h"
#include "ui/dialog_window.h"
#include "ui/header_button.h"
#include "ui/image_view.h"
#include "ui/keys.h"
#include "ui/label.h"
#include "ui/layout.h"
#include "ui/list_view.h"
#include "ui/menu.h"
#include "ui/painter.h"
#include "ui/scroll_bar.h"
#include "ui/scroll_view.h"
#include "ui/segmented_control.h"
#include "ui/text_area.h"
#include "ui/theme.h"
#include "ui/window.h"
#include "ui/window_header.h"
#include "widgets/card.h"
#include "widgets/formdialog.h"
#include "widgets/listrow.h"
#include "widgets/metrics.h"
#include "widgets/searchfield.h"
#include "widgets/sections.h"
#include "widgets/standardbutton.h"

using namespace cutefish;
using namespace cutefish::ui;
using cutefish::i18n::tr;
using json = nlohmann::json;

namespace appcenter {

namespace {

constexpr const char* kSystemCatalog = "/usr/share/cutefish-appcenter/catalog/apps.json";
constexpr const char* kLegacyCatalog = "/usr/share/cutefish-settings/appcenter/apps.json";
constexpr const char* kSystemIconDir = "/usr/share/cutefish-appcenter/icons";
constexpr const char* kLegacyIconDir = "/usr/share/cutefish-settings/appcenter/icons";
constexpr double kHeaderHeight = 40.0;
constexpr double kContentPadding = 24.0;

static std::string userCacheDir()
{
    if (const char* xdg = std::getenv("XDG_CACHE_HOME"); xdg && *xdg)
        return std::string(xdg) + "/cutefish/appcenter";
    if (const char* home = std::getenv("HOME"); home && *home)
        return std::string(home) + "/.cache/cutefish/appcenter";
    return "/tmp/cutefish-appcenter-cache";
}

static std::string remoteCatalogUrl()
{
    if (const char* env = std::getenv("CUTEFISH_APPCENTER_CATALOG_URL"); env && *env)
        return env;
    return backend::defaultRemoteCatalogUrl();
}

static std::string cachedCatalogPath() { return userCacheDir() + "/" + backend::catalogCacheFilename(); }
static std::string cachedIconDir() { return userCacheDir() + "/icons"; }

static std::string readCatalogText()
{
    for (const std::string& candidate : {
             cachedCatalogPath(),
             std::string(backend::systemCatalogPath()),
             std::string(kSystemCatalog),
             std::string(kLegacyCatalog)}) {
        std::ifstream file(candidate);
        if (!file.is_open()) continue;
        std::string text((std::istreambuf_iterator<char>(file)), std::istreambuf_iterator<char>());
        if (text.find("\"categories\"") != std::string::npos)
            return text;
    }
    return {};
}

static std::string repoDisplayLabel(const std::string& repo)
{
    if (repo == "android")  return "Android (Waydroid)";
    if (repo == "windows")  return "Windows (Wine)";
    if (repo == "macos")    return "macOS (Reef)";
    if (repo == "appimage") return "AppImage (Portable)";
    if (repo == "flatpak")  return "Flatpak (Flathub)";
    if (repo == "aur")      return "AUR";
    if (repo == "apt")      return "Debian (APT)";
    if (repo == "deb")      return "Debian (.deb)";
    if (repo == "main" || repo == "contrib" || repo == "non-free" || repo == "non-free-firmware")
        return "Debian (" + repo + ")";
    return repo;
}

static bool isExternalRuntimeRepo(const std::string& repo)
{
    return repo == "android" || repo == "windows" || repo == "macos"
        || repo == "appimage" || repo == "flatpak";
}

// Cached once per process — avoids reading services.conf ~150 times per page load.
static bool isPortugueseLocale()
{
    static const bool cached = []() -> bool {
        base::Settings settings(base::paths::cutefishConfig("services"));
        std::string lang = settings.stringValue("Language/language", "");
        if (lang.empty()) {
            const auto prefs = settings.stringListValue("Language/preferredLanguages", {});
            if (!prefs.empty())
                lang = prefs.front();
        }
        if (lang.empty())
            lang = settings.stringValue("Appearance/Language", "");
        if (lang.empty())
            lang = base::Locale::systemLanguage();
        if (lang.empty()) {
            for (const char* var : {"LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"}) {
                if (const char* val = std::getenv(var); val && *val) {
                    lang = val;
                    break;
                }
            }
        }
        return lang.rfind("pt", 0) == 0;
    }();
    return cached;
}

struct Localized {
    std::string en, pt;
    std::string get() const
    {
        return isPortugueseLocale() ? (pt.empty() ? en : pt) : en;
    }
};

struct App {
    std::string key, name, icon, source, package, meta, launchHint;
    bool launchable = true;
    Localized summary, description;
};

struct Category {
    std::string id;
    Localized name;
    std::string requiresKey;
    Localized requiresMessage;
    std::vector<App> apps;
};

static Localized readLocalized(const json& obj, const char* field)
{
    Localized loc;
    auto it = obj.find(field);
    if (it == obj.end() || !it->is_object())
        return loc;
    loc.en = it->value("en", std::string());
    loc.pt = it->value("pt", std::string());
    return loc;
}

static bool matchesDistroFilter(const json& obj, const std::string& distro)
{
    auto it = obj.find("distros");
    if (it == obj.end() || !it->is_array())
        return true;
    for (const auto& item : *it) {
        if (item.is_string() && item.get<std::string>() == distro)
            return true;
    }
    return false;
}

static void applyLaunchSpec(const json& obj, App& app)
{
    auto it = obj.find("launch");
    if (it == obj.end())
        return;
    if (it->is_boolean()) {
        app.launchable = it->get<bool>();
        if (!app.launchable)
            app.launchHint.clear();
    } else if (it->is_string()) {
        app.launchHint = it->get<std::string>();
        app.launchable = true;
    }
}

static std::vector<Category> parseCategories(const std::string& text)
{
    std::vector<Category> result;
    if (text.empty()) return result;
    const std::string distroKey = backend::isDebian() ? "debian" : "arch";
    try {
        const json root = json::parse(text);
        if (!root.contains("categories") || !root["categories"].is_array())
            return result;
        for (const auto& c : root["categories"]) {
            if (!c.is_object() || !matchesDistroFilter(c, distroKey))
                continue;
            Category cat;
            cat.id = c.value("id", std::string());
            cat.name = readLocalized(c, "name");
            cat.requiresKey = c.value("requires", std::string());
            cat.requiresMessage = readLocalized(c, "requiresMessage");
            if (c.contains("apps") && c["apps"].is_array()) {
                for (const auto& a : c["apps"]) {
                    if (!a.is_object() || !matchesDistroFilter(a, distroKey))
                        continue;
                    App app;
                    app.key = a.value("key", std::string());
                    app.name = a.value("name", std::string());
                    app.icon = a.value("icon", std::string());
                    app.meta = a.value("meta", std::string());
                    app.summary = readLocalized(a, "summary");
                    app.description = readLocalized(a, "description");
                    applyLaunchSpec(a, app);

                    if (a.contains("targets") && a["targets"].is_object()) {
                        const auto& targets = a["targets"];
                        if (!targets.contains(distroKey) || !targets[distroKey].is_object())
                            continue;
                        const auto& tgt = targets[distroKey];
                        app.source = tgt.value("source", std::string());
                        app.package = tgt.value("package", std::string());
                        if (tgt.contains("meta") && tgt["meta"].is_string())
                            app.meta = tgt.value("meta", std::string());
                        applyLaunchSpec(tgt, app);
                    } else {
                        app.source = a.value("source", std::string());
                        app.package = a.value("package", std::string());
                    }

                    if (!app.key.empty())
                        cat.apps.push_back(std::move(app));
                }
            }
            if (!cat.apps.empty())
                result.push_back(std::move(cat));
        }
    } catch (...) {
        // Malformed JSON ignored gracefully
    }
    return result;
}

static bool waydroidInstalledFast()
{
    std::error_code ec;
    return std::filesystem::exists("/usr/bin/waydroid", ec)
        && std::filesystem::exists("/var/lib/waydroid/waydroid.cfg", ec);
}

static bool wineInstalledFast()
{
    std::error_code ec;
    return std::filesystem::exists("/usr/bin/wine", ec);
}

static bool reefInstalledFast()
{
    std::error_code ec;
    return std::filesystem::exists("/usr/bin/reef", ec);
}

static bool flatpakInstalledFast()
{
    std::error_code ec;
    return std::filesystem::exists("/usr/bin/flatpak", ec)
        || std::filesystem::exists("/usr/local/bin/flatpak", ec);
}

static bool appImageInstalledFast()
{
    std::error_code ec;
    const char* home = std::getenv("HOME");
    if (!home || !*home)
        return false;
    const std::string h(home);
    if (std::filesystem::exists(h + "/.local/share/cutefish-appimage/installed.json", ec))
        return true;
    const std::string appsDir = h + "/Applications";
    if (!std::filesystem::is_directory(appsDir, ec))
        return false;
    for (const auto& entry : std::filesystem::directory_iterator(appsDir, ec)) {
        if (entry.path().extension() == ".AppImage")
            return true;
    }
    return false;
}

static std::string localeCode()
{
    return isPortugueseLocale() ? "pt" : "en";
}

static std::string effectiveIconPath(const std::string& path)
{
    std::error_code ec;
    if (!path.empty() && std::filesystem::exists(path, ec))
        return path;
    static constexpr const char* kFallback =
        "/usr/share/icons/Cutefish/mimetypes/scalable/package-x-generic.svg";
    if (std::filesystem::exists(kFallback, ec))
        return kFallback;
    return {};
}

static std::string lowercaseAscii(std::string s)
{
    for (char& c : s)
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

static const std::unordered_set<std::string>& desktopStemCache(bool rebuild = false)
{
    static std::unordered_set<std::string> cache;
    static bool initialized = false;
    if (initialized && !rebuild)
        return cache;

    cache.clear();
    initialized = true;
    std::vector<std::string> dirs = {
        "/usr/share/applications",
        "/usr/local/share/applications",
        "/var/lib/flatpak/exports/share/applications",
    };
    if (const char* home = std::getenv("HOME"); home && *home) {
        dirs.push_back(std::string(home) + "/.local/share/applications");
        dirs.push_back(std::string(home) + "/.local/share/flatpak/exports/share/applications");
    }
    std::error_code ec;
    for (const auto& dir : dirs) {
        if (!std::filesystem::is_directory(dir, ec))
            continue;
        for (const auto& ent : std::filesystem::directory_iterator(dir, ec)) {
            if (ent.path().extension() != ".desktop")
                continue;
            std::ifstream in(ent.path());
            if (!in) continue;
            bool noDisplay = false;
            std::string execBin;
            std::string line;
            while (std::getline(in, line)) {
                if (line.rfind("NoDisplay=", 0) == 0 && line.find("true") != std::string::npos)
                    noDisplay = true;
                else if (line.rfind("Exec=", 0) == 0 && execBin.empty()) {
                    std::istringstream iss(line.substr(5));
                    std::string tok;
                    if (iss >> tok) {
                        const size_t sl = tok.find_last_of('/');
                        execBin = lowercaseAscii(sl != std::string::npos ? tok.substr(sl + 1) : tok);
                    }
                }
            }
            if (noDisplay) continue;
            const std::string stem = lowercaseAscii(ent.path().stem().string());
            if (stem.find("url-handler") != std::string::npos) continue;
            cache.insert(stem);
            if (!execBin.empty())
                cache.insert(execBin);
            const size_t dot = stem.find_last_of('.');
            if (dot != std::string::npos && dot + 1 < stem.size())
                cache.insert(stem.substr(dot + 1));
        }
    }
    return cache;
}

static bool canLaunchPackage(const Package& pkg)
{
    if (!pkg.installed)
        return false;
    if (isExternalRuntimeRepo(pkg.repository))
        return true;

    const std::string id = lowercaseAscii(pkg.id.empty() ? pkg.name : pkg.id);
    if (id.rfind("lib", 0) == 0 || backend::isProtectedPackage(id))
        return false;

    static const std::unordered_map<std::string, std::string> kAliases = {
        {"visual-studio-code-bin", "code"},
        {"google-chrome", "google-chrome"},
        {"google-chrome-stable", "google-chrome"},
        {"brave-bin", "brave-browser"},
        {"microsoft-edge-stable-bin", "microsoft-edge"},
        {"vivaldi-stable", "vivaldi-stable"},
        {"obs-studio", "com.obsproject.studio"},
        {"telegram-desktop", "org.telegram.desktop"},
        {"libreoffice-fresh", "libreoffice-startcenter"},
        {"libreoffice", "libreoffice-startcenter"},
        {"localsend-bin", "localsend_app"},
        {"localsend", "localsend_app"},
        {"firefox-esr", "firefox-esr"},
    };
    const auto& stems = desktopStemCache();
    if (stems.count(id))
        return true;
    if (auto it = kAliases.find(id); it != kAliases.end() && stems.count(it->second))
        return true;

    std::string stripped = id;
    for (const char* suf : {"-bin", "-git", "-stable", "-desktop", "-fresh", "-esr"}) {
        const std::string s(suf);
        if (stripped.size() > s.size()
            && stripped.compare(stripped.size() - s.size(), s.size(), s) == 0) {
            stripped.erase(stripped.size() - s.size());
            if (stems.count(stripped))
                return true;
        }
    }
    return false;
}

// ─── One query at a time per tab; runs off the UI thread ───
class CommandRunner
{
public:
    explicit CommandRunner(size_t tab = 0)
        : m_process(&Application::instance()->loop())
    {
        (void)tab;
        m_process.onStandardOutput = [this](std::string_view text) {
            m_output += text;
            if (onOutput) onOutput(text);
        };
        m_process.onStandardError = [this](std::string_view text) {
            m_error += text;
            if (onOutput) onOutput(text);
        };
        m_process.onFinished = [this](int code, bool crashed) {
            if (onFinished)
                onFinished(m_output, m_error, !crashed && code == 0);
        };
    }

    ~CommandRunner() { cancel(); }

    void run(const std::string& program, const std::vector<std::string>& arguments)
    {
        cancel();
        m_output.clear();
        m_error.clear();
        if (!m_process.start(program, arguments)) {
            if (onStartFailed)
                onStartFailed("Failed to launch " + program);
        }
    }

    void cancel()
    {
        if (m_process.isRunning())
            m_process.kill();
    }

    bool isRunning() const { return m_process.isRunning(); }

    std::function<void(std::string_view)> onOutput;
    std::function<void(const std::string&, const std::string&, bool)> onFinished;
    std::function<void(const std::string&)> onStartFailed;

private:
    base::Process m_process;
    std::string m_output;
    std::string m_error;
};

} // namespace (anonymous)

// ─── Async remote catalog syncer (cache-first, stale-while-revalidate) ───
class CatalogSyncer
{
public:
    CatalogSyncer()
        : m_process(&Application::instance()->loop())
    {
        m_process.onStandardOutput = [this](std::string_view text) { m_output += text; };
        m_process.onStandardError = [this](std::string_view) {};
        m_process.onFinished = [this](int code, bool) {
            if (code == 0 && (m_output.find("SYNC_CHANGED") != std::string::npos
                              || m_output.find("ICONS_DOWNLOADED") != std::string::npos)
                && onUpdated) {
                onUpdated();
            }
        };
    }

    void sync()
    {
        if (m_process.isRunning()) return;
        m_output.clear();
        const std::string cache = userCacheDir();
        const std::string url = remoteCatalogUrl();
        const std::string script = R"(
set -e
CACHE="$1"
URL="$2"
SYS_ICONS="$3"
CAT_NAME="$4"
mkdir -p "$CACHE/icons"
TMP="$CACHE/${CAT_NAME}.tmp"
ETAG="$CACHE/${CAT_NAME}.etag"
OLD="$CACHE/${CAT_NAME}"

CURL_ARGS=(-fsSL --connect-timeout 5 --max-time 15 -A "CutefishAppCenter/2.0")
if [ -f "$ETAG" ] && [ -f "$OLD" ]; then
    CURL_ARGS+=(--etag-compare "$ETAG")
fi
CURL_ARGS+=(--etag-save "$ETAG.tmp" -o "$TMP" "$URL")

changed=0
if curl "${CURL_ARGS[@]}" 2>/dev/null; then
    if [ -s "$TMP" ] && python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert isinstance(d.get('categories'), list) and len(d['categories'])>0" "$TMP" 2>/dev/null; then
        if ! cmp -s "$TMP" "$OLD" 2>/dev/null; then
            mv -f "$TMP" "$OLD"
            changed=1
        else
            rm -f "$TMP"
        fi
        [ -f "$ETAG.tmp" ] && mv -f "$ETAG.tmp" "$ETAG"
    else
        rm -f "$TMP" "$ETAG.tmp"
    fi
else
    rm -f "$TMP" "$ETAG.tmp"
fi

if [ -f "$OLD" ]; then
    python3 - "$OLD" "$CACHE/icons" "$SYS_ICONS" <<'PY' 2>/dev/null || true
import json, os, sys, urllib.request
data = json.load(open(sys.argv[1]))
cdir, sdir = sys.argv[2], sys.argv[3]
downloaded = 0
for cat in data.get("categories", []):
    for app in cat.get("apps", []):
        url = app.get("icon", "")
        if not url.startswith("https://"):
            continue
        name = url.rsplit("/", 1)[-1]
        if not name or "/" in name or ".." in name:
            continue
        if (os.path.exists(os.path.join(cdir, name)) and os.path.getsize(os.path.join(cdir, name)) > 0) or \
           (os.path.exists(os.path.join(sdir, name)) and os.path.getsize(os.path.join(sdir, name)) > 0):
            continue
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "CutefishAppCenter/2.0"})
            with urllib.request.urlopen(req, timeout=8) as r:
                raw = r.read()
            if raw:
                with open(os.path.join(cdir, name), "wb") as f:
                    f.write(raw)
                downloaded += 1
        except Exception:
            pass
if downloaded > 0:
    print("ICONS_DOWNLOADED")
PY
fi

if [ "$changed" = "1" ]; then
    echo "SYNC_CHANGED"
fi
)";
        m_process.start("/bin/bash", {"-c", script, "sync", cache, url, kSystemIconDir, backend::catalogCacheFilename()});
    }

    std::function<void()> onUpdated;

private:
    base::Process m_process;
    std::string m_output;
};

// ─── Single-shot fast async InstalledChecker (<40 ms for all 45+ apps) ───
// Runs ONE Python process (inline via -c, zero /tmp files) that reads:
//   - `pacman -Qq` once
//   - Android installed.json + waydroid.*.desktop once
//   - Windows installed.json + wine/Programs/*.desktop once
//   - /usr/lib/node_modules/<pkg>/package.json directly (no slow `npm ls`!)
//   - direct filesystem paths (waydroid.cfg, antigravity, agy, grok)
class InstalledChecker
{
public:
    struct Spec {
        std::string key;
        std::string source;
        std::string package;
    };

    InstalledChecker()
        : m_process(&Application::instance()->loop())
    {
        m_process.onStandardOutput = [this](std::string_view text) { m_output += text; };
        m_process.onStandardError = [this](std::string_view) {};
        m_process.onFinished = [this](int, bool) {
            if (!onResults) return;
            std::unordered_set<std::string> installed;
            std::istringstream stream(m_output);
            std::string line;
            while (std::getline(stream, line)) {
                if (!line.empty() && line.back() == '\r')
                    line.pop_back();
                if (!line.empty())
                    installed.insert(line);
            }
            onResults(std::move(installed));
        };
    }

    void check(const std::vector<Spec>& specs)
    {
        if (m_process.isRunning()) return;
        m_output.clear();

        json arr = json::array();
        for (const auto& s : specs)
            arr.push_back({{"key", s.key}, {"source", s.source}, {"package", s.package}});

        static const std::string pyScript = R"(
import glob, json, os, shutil, subprocess, sys

specs = json.loads(sys.argv[1])
home = os.path.expanduser("~")

# 1. Single native package query (~10 ms): pacman on Arch, dpkg-query on Debian
native_pkgs = set()
is_debian = os.path.exists("/usr/bin/dpkg-query") and not os.path.exists("/usr/bin/pacman")
if os.path.exists("/usr/bin/pacman"):
    try:
        native_pkgs = set(subprocess.run(["pacman", "-Qq"], capture_output=True, text=True, timeout=5).stdout.split())
    except Exception:
        pass
elif os.path.exists("/usr/bin/dpkg-query"):
    try:
        out = subprocess.run(["dpkg-query", "-W", "-f=${Status}\t${Package}\n"], capture_output=True, text=True, timeout=8).stdout
        for line in out.splitlines():
            parts = line.split("\t", 1)
            if len(parts) == 2 and parts[0].strip() == "install ok installed":
                native_pkgs.add(parts[1].strip())
    except Exception:
        pass

# 2. Android installed state (Waydroid)
waydroid_ready = shutil.which("waydroid") is not None and os.path.exists("/var/lib/waydroid/waydroid.cfg")
android_pkgs = set()
if waydroid_ready:
    sf = os.path.join(home, ".local/share/cutefish-android/installed.json")
    if os.path.exists(sf):
        try:
            android_pkgs.update(json.load(open(sf)).keys())
        except Exception:
            pass
    for p in glob.glob(os.path.join(home, ".local/share/applications/waydroid.*.desktop")):
        base = os.path.basename(p)
        android_pkgs.add(base[len("waydroid."):-len(".desktop")])

# 3. Windows installed state (Wine)
win_pkgs = set()
wsf = os.path.join(home, ".local/share/cutefish-windows/installed.json")
if os.path.exists(wsf):
    try:
        win_pkgs.update(json.load(open(wsf)).keys())
    except Exception:
        pass

# 3b. macOS installed state (Reef / Homebrew Cask)
reef_ready = os.path.exists("/usr/bin/reef")
macos_pkgs = set()
if reef_ready:
    msf = os.path.join(home, ".local/share/cutefish-macos/installed.json")
    if os.path.exists(msf):
        try:
            for tok, info in json.load(open(msf)).items():
                apps = info.get("apps") or ([info.get("app_name")] if info.get("app_name") else [])
                if not apps or any(a and os.path.isdir(os.path.join("/Applications", a)) for a in apps):
                    macos_pkgs.add(tok)
        except Exception:
            pass

# 3c. Flatpak installed state
flatpak_ready = shutil.which("flatpak") is not None
flatpak_pkgs = set()
if flatpak_ready:
    try:
        out = subprocess.run(["flatpak", "list", "--app", "--columns=application"], capture_output=True, text=True, timeout=6).stdout
        flatpak_pkgs = set(x.strip() for x in out.splitlines() if x.strip())
    except Exception:
        pass

# 3d. AppImage installed state
appimage_pkgs = set()
aisf = os.path.join(home, ".local/share/cutefish-appimage/installed.json")
if os.path.exists(aisf):
    try:
        for aid, info in json.load(open(aisf)).items():
            fpath = info.get("file", "")
            if not fpath or os.path.exists(fpath):
                appimage_pkgs.add(aid)
    except Exception:
        pass

# 4. Built-in key mappings for script/file keys across distros
SCRIPT_MAP = {
    "ai-grok": ("file", [os.path.join(home, ".grok/bin/grok"), os.path.join(home, ".local/bin/grok")]),
    "ai-agy": ("file", [os.path.join(home, ".local/bin/agy")]),
    "ai-antigravity": ("file", ["/usr/bin/antigravity"]),
    "ai-antigravity-ide": ("file", ["/usr/bin/antigravity-ide"]),
    "ai-codex-gui": ("file", ["/usr/share/applications/codex.desktop"]),
    "compat-waydroid": ("waydroid", ""),
    "compat-flatpak": ("flatpak", ""),
    "compat-reef": ("reef", ""),
    "compat-wine": ("file", ["/usr/bin/wine"]),
}
ARCH_KEY_MAP = {
    "browser-chromium": ("native", "chromium"),
    "browser-firefox": ("native", "firefox"),
    "browser-chrome": ("native", "google-chrome"),
    "browser-brave": ("native", "brave-bin"),
    "browser-opera": ("native", "opera"),
    "browser-edge": ("native", "microsoft-edge-stable-bin"),
    "browser-vivaldi": ("native", "vivaldi"),
    "tools-1password": ("native", "1password"),
    "tools-vscode": ("native", "visual-studio-code-bin"),
    "tools-docker": ("native", "docker"),
    "tools-telegram": ("native", "telegram-desktop"),
    "tools-discord": ("native", "discord"),
    "tools-spotify": ("native", "spotify"),
    "tools-vlc": ("native", "vlc"),
    "tools-libreoffice": ("native", "libreoffice-fresh"),
    "tools-gimp": ("native", "gimp"),
    "tools-obs": ("native", "obs-studio"),
    "tools-steam": ("native", "steam"),
    "tools-localsend": ("native", "localsend-bin"),
    "ai-chatgpt": ("native", "chatgpt-desktop"),
    "ai-claude-desktop": ("native", "claude-desktop"),
    "ai-claude-cli": ("npm", "@anthropic-ai/claude-code"),
    "ai-opencode": ("npm", "opencode-ai"),
    "ai-codex-cli": ("npm", "@openai/codex"),
    "ai-codex-gui": ("native", "chatgpt-bin"),
    "compat-wine": ("native", "wine"),
    "compat-bottles": ("native", "bottles"),
    "compat-winboat": ("native", "winboat-bin"),
}

def npm_installed(pkg):
    for root in ("/usr/lib/node_modules", "/usr/local/lib/node_modules", os.path.join(home, ".npm-global/lib/node_modules")):
        if os.path.exists(os.path.join(root, pkg, "package.json")):
            return True
    return False

for s in specs:
    key = s["key"]
    src = s["source"]
    pkg = s["package"] or key
    ok = False
    if key == "compat-waydroid":
        ok = waydroid_ready
    elif key == "compat-flatpak":
        ok = flatpak_ready
    elif key == "compat-reef":
        ok = reef_ready
    elif src == "android":
        ok = waydroid_ready and (pkg in android_pkgs)
    elif src == "windows":
        ok = pkg in win_pkgs
    elif src == "macos":
        ok = reef_ready and (pkg in macos_pkgs)
    elif src == "flatpak":
        ok = flatpak_ready and (pkg in flatpak_pkgs)
    elif src == "appimage":
        ok = pkg in appimage_pkgs
    elif src == "npm":
        ok = npm_installed(pkg)
    elif key in SCRIPT_MAP and (src == "script" or is_debian):
        kind, target = SCRIPT_MAP[key]
        if kind == "file":
            ok = any(os.path.exists(p) for p in target)
        elif kind == "waydroid":
            ok = waydroid_ready
        elif kind == "flatpak":
            ok = flatpak_ready
        elif kind == "reef":
            ok = reef_ready
    elif not is_debian and key in ARCH_KEY_MAP:
        kind, target = ARCH_KEY_MAP[key]
        if kind == "native":
            ok = target in native_pkgs
        elif kind == "npm":
            ok = npm_installed(target)
    elif not is_debian and key in SCRIPT_MAP:
        kind, target = SCRIPT_MAP[key]
        ok = any(os.path.exists(p) for p in target) if kind == "file" else False
    else:
        ok = pkg in native_pkgs
    if ok:
        print(key)
)";
        m_process.start("/usr/bin/python3", {"-c", pyScript, arr.dump()});
    }

    std::function<void(std::unordered_set<std::string>)> onResults;

private:
    base::Process m_process;
    std::string m_output;
};

// ─── Install / Uninstall / Update dialog with 80 ms throttled log rendering ───
class InstallDialog : public FormDialog
{
public:
    InstallDialog(Window& parent, std::string title)
        : FormDialog(parent, std::move(title), 600)
    {
        setFixedHeight(450);

        auto* headerRow = content()->addChild<ColumnLayout>();
        headerRow->setSpacing(4);
        headerRow->setLayoutHints({.fillWidth = true});

        m_status = headerRow->addChild<Label>(std::string("▶  ") + tr("Running…"));
        m_status->setLayoutHints({.fillWidth = true});

        m_dots = headerRow->addChild<Label>("");
        m_dots->setLayoutHints({.fillWidth = true});

        m_log = content()->addChild<TextArea>();
        m_log->setReadOnly(true);
        m_log->setPlaceholder(tr("Waiting for output…"));
        m_log->setLayoutHints({.fillWidth = true, .fillHeight = true});

        auto buttons = addButtonRow();
        m_cancel = buttons->addChild<DialogButton>(tr("Cancel"));
        m_cancel->setDestructive(true);
        m_cancel->onClicked = [this] { cancel(); };
        m_close = buttons->addChild<DialogButton>(tr("Close"), true);
        m_close->setEnabled(false);
        m_close->onClicked = [this] { requestClose(); };

        canClose = [this] { return !m_runner.isRunning(); };

        m_progressTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
        m_progressTimer->onTimeout = [this] {
            if (!isOpen() || !m_dots) return;
            static const char* kSpinner[] = {"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"};
            m_dotCount = (m_dotCount + 1) % 10;
            m_dots->setText(std::string(kSpinner[m_dotCount]) + "  " + tr("Processing…"));
        };

        // Coalesce rapid stdout chunks to 80 ms frames instead of rebuilding TextArea per byte
        m_flushTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
        m_flushTimer->setSingleShot(true);
        m_flushTimer->onTimeout = [this] {
            m_dirty = false;
            rebuildDisplay();
        };
    }

    ~InstallDialog() override
    {
        if (m_progressTimer) m_progressTimer->stop();
        if (m_flushTimer) m_flushTimer->stop();
        m_runner.onOutput = {};
        m_runner.onFinished = {};
        m_runner.onStartFailed = {};
        onDone = {};
        m_runner.cancel();
    }

    void run(const std::string& program, const std::vector<std::string>& args,
             View* sourceButton, std::function<void(bool)> done)
    {
        m_button = sourceButton;
        onDone = std::move(done);

        std::string cmdLine = "> " + program;
        for (const auto& a : args) cmdLine += " " + a;
        append(cmdLine + "\n\n");
        rebuildDisplay();

        m_runner.onOutput = [this](std::string_view chunk) { append(chunk); };
        m_runner.onFinished = [this](const std::string&, const std::string&, bool ok) { finish(ok); };
        m_runner.onStartFailed = [this](const std::string& msg) {
            if (isOpen() && m_status)
                m_status->setText(std::string("❌  ") + tr("Failed to start") + ": " + msg);
            append("\nERROR: " + msg + "\n");
            finish(false);
        };

        m_progressTimer->start(std::chrono::milliseconds(140));
        m_runner.run(program, args);
        show();
    }

private:
    void stopProgress()
    {
        if (m_progressTimer) m_progressTimer->stop();
        if (m_flushTimer) m_flushTimer->stop();
        if (isOpen() && m_dots) m_dots->setText("");
    }

    static std::string stripAnsi(std::string_view input)
    {
        std::string out;
        out.reserve(input.size());
        for (size_t i = 0; i < input.size(); ++i) {
            if (input[i] == '\x1b' && i + 1 < input.size() && input[i + 1] == '[') {
                i += 2;
                while (i < input.size() && !std::isalpha(static_cast<unsigned char>(input[i])))
                    ++i;
                continue;
            }
            out += input[i];
        }
        return out;
    }

    void append(std::string_view raw)
    {
        const std::string clean = stripAnsi(raw);
        if (m_lines.empty()) m_lines.emplace_back();
        for (char c : clean) {
            if (c == '\r') {
                m_lines.back().clear();
            } else if (c == '\n') {
                m_lines.emplace_back();
            } else {
                m_lines.back() += c;
            }
        }
        constexpr size_t kMaxLines = 220;
        if (m_lines.size() > kMaxLines) {
            m_lines.erase(m_lines.begin(),
                          m_lines.begin() + static_cast<long>(m_lines.size() - kMaxLines));
        }
        m_dirty = true;
        if (m_flushTimer && !m_flushTimer->isActive())
            m_flushTimer->start(std::chrono::milliseconds(80));
    }

    void rebuildDisplay()
    {
        if (!isOpen() || !m_log) return;
        std::string display;
        display.reserve(m_lines.size() * 80);
        for (size_t i = 0; i < m_lines.size(); ++i) {
            if (i > 0) display += '\n';
            display += m_lines[i];
        }
        m_log->setText(display);
    }

    void finish(bool ok)
    {
        stopProgress();
        if (isOpen()) {
            if (ok) {
                if (m_status) m_status->setText(std::string("✅  ") + tr("Finished successfully"));
                append(std::string("\n✅ ") + tr("Done") + "\n");
            } else {
                if (m_status && m_status->text().find("Failed to start") == std::string::npos)
                    m_status->setText(std::string("❌  ") + tr("Failed or cancelled"));
                append(std::string("\n❌ ") + tr("Process exited with errors") + "\n");
            }
            m_dirty = false;
            rebuildDisplay();
            if (m_cancel) m_cancel->setVisible(false);
            if (m_close) {
                m_close->setEnabled(true);
                m_close->setPrimary(true);
            }
            if (window())
                window()->activate();
        }
        if (m_button) m_button->setEnabled(true);
        if (onDone) {
            auto done = std::move(onDone);
            onDone = {};
            done(ok);
        }
    }

    void cancel()
    {
        if (!m_runner.isRunning()) return;
        if (isOpen()) {
            if (m_status) m_status->setText(std::string("⏳  ") + tr("Cancelling…"));
            if (m_cancel) m_cancel->setEnabled(false);
        }
        m_runner.cancel();
    }

    CommandRunner m_runner;
    Label* m_status = nullptr;
    Label* m_dots = nullptr;
    TextArea* m_log = nullptr;
    DialogButton* m_cancel = nullptr;
    DialogButton* m_close = nullptr;
    View* m_button = nullptr;
    std::vector<std::string> m_lines;
    std::function<void(bool)> onDone;
    std::unique_ptr<base::Timer> m_progressTimer;
    std::unique_ptr<base::Timer> m_flushTimer;
    bool m_dirty = false;
    int m_dotCount = 0;
};

namespace {

// ─── Confirm dialog before uninstall ───
class ConfirmDialog : public FormDialog
{
public:
    ConfirmDialog(Window& parent, const std::string& appName)
        : FormDialog(parent, tr("Confirm Uninstall"), 420)
    {
        setFixedHeight(180);
        auto* label = content()->addChild<Label>(
            std::string(tr("Are you sure you want to uninstall")) + " \"" + appName + "\"?");
        label->setLayoutHints({.fillWidth = true, .preferredHeight = 50});

        auto buttons = addButtonRow();
        auto* cancelBtn = buttons->addChild<DialogButton>(tr("Cancel"), true);
        cancelBtn->onClicked = [this] { m_confirmed = false; requestClose(); };
        auto* confirmBtn = buttons->addChild<DialogButton>(tr("Uninstall"));
        confirmBtn->setDestructive(true);
        confirmBtn->onClicked = [this] { m_confirmed = true; requestClose(); };

        onClosed = [this] {
            if (onResult) onResult(m_confirmed);
        };
    }

    std::function<void(bool)> onResult;

private:
    bool m_confirmed = false;
};

// ─── Rich App Details modal with icon, metadata, description & screenshot carousel ───
class AppDetailsDialog : public FormDialog
{
public:
    AppDetailsDialog(Window& parent,
                     std::string source,
                     std::string pkgId,
                     std::string displayName,
                     std::string version,
                     std::string summary,
                     std::string fallbackDescription,
                     std::string initialIcon,
                     bool installed,
                     bool actionEnabled,
                     std::string actionLabel,
                     std::function<void()> onAction,
                     std::function<void()> onOpen = {})
        : FormDialog(parent, displayName, 680)
        , m_source(std::move(source))
        , m_pkgId(std::move(pkgId))
        , m_fallbackDesc(std::move(fallbackDescription))
        , m_onAction(std::move(onAction))
        , m_onOpen(std::move(onOpen))
    {
        setFixedHeight(580);

        // Header: 64x64 icon + title/version/badge + primary Install/Uninstall button
        auto* headerRow = content()->addChild<RowLayout>();
        headerRow->setSpacing(metrics::m);
        headerRow->setLayoutHints({.fillWidth = true});

        m_icon = headerRow->addChild<ImageView>(effectiveIconPath(initialIcon));
        m_icon->setFillMode(ImageView::FillMode::PreserveAspectFit);
        m_icon->setSourceSize({64, 64});
        m_icon->setCornerRadius(14);
        m_icon->setLayoutHints({.preferredWidth = 64, .preferredHeight = 64,
                                .maximumWidth = 64, .maximumHeight = 64,
                                .verticalAlignment = Alignment::Center});

        auto* infoCol = headerRow->addChild<ColumnLayout>();
        infoCol->setSpacing(4);
        infoCol->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});

        m_title = infoCol->addChild<Label>(displayName);
        m_title->setFontSize(17);
        m_title->setWeight(600);
        m_title->setElide(Label::Elide::Right);
        m_title->setLayoutHints({.fillWidth = true});

        std::string sub = version;
        if (!m_source.empty()) {
            const std::string srcNice = repoDisplayLabel(m_source);
            sub = sub.empty() ? srcNice : (sub + "  ·  " + srcNice);
        }
        m_subtitle = infoCol->addChild<Label>(sub);
        m_subtitle->setElide(Label::Elide::Right);
        m_subtitle->setLayoutHints({.fillWidth = true});

        m_meta = infoCol->addChild<Label>(m_pkgId);
        m_meta->setElide(Label::Elide::Right);
        m_meta->setLayoutHints({.fillWidth = true});

        if (installed && m_onOpen) {
            m_openBtn = headerRow->addChild<DialogButton>(tr("Open"));
            m_openBtn->setLayoutHints({.preferredWidth = 88, .maximumWidth = 88,
                                       .verticalAlignment = Alignment::Center});
            m_openBtn->onClicked = [this] {
                if (m_onOpen) m_onOpen();
            };
        }

        const std::string resolvedLabel =
            actionLabel.empty() ? (installed ? tr("Uninstall") : tr("Install")) : actionLabel;
        const bool isUpdateAction = (resolvedLabel == tr("Update"));
        const bool isDestructive = actionEnabled && installed && !isUpdateAction;
        const bool isPrimary = actionEnabled && (!installed || isUpdateAction);
        m_actionBtn = headerRow->addChild<DialogButton>(resolvedLabel, isPrimary);
        m_actionBtn->setDestructive(isDestructive);
        m_actionBtn->setEnabled(actionEnabled);
        m_actionBtn->setLayoutHints({.preferredWidth = 128, .maximumWidth = 128,
                                     .verticalAlignment = Alignment::Center});
        m_actionBtn->onClicked = [this] {
            m_pendingAction = true;
            requestClose();
        };

        // Loading / status indicator
        m_loadingLabel = content()->addChild<Label>(tr("Loading details and previews…"));
        m_loadingLabel->setLayoutHints({.fillWidth = true});

        // Screenshot carousel (hidden until screenshots arrive)
        m_shotBox = content()->addChild<ColumnLayout>();
        m_shotBox->setSpacing(metrics::xs);
        m_shotBox->setLayoutHints({.fillWidth = true});
        m_shotBox->setVisible(false);

        m_shotView = m_shotBox->addChild<ImageView>();
        m_shotView->setFillMode(ImageView::FillMode::PreserveAspectFit);
        m_shotView->setSourceSize({620, 240});
        m_shotView->setCornerRadius(10);
        m_shotView->setLayoutHints({.fillWidth = true, .preferredHeight = 240, .maximumHeight = 240});

        m_shotNav = m_shotBox->addChild<RowLayout>();
        m_shotNav->setSpacing(metrics::s);
        m_shotNav->setLayoutHints({.fillWidth = true});
        m_shotNav->setVisible(false);

        m_prevBtn = m_shotNav->addChild<Button>("◀");
        m_prevBtn->setLayoutHints({.preferredWidth = 44, .maximumWidth = 44});
        m_prevBtn->onClicked = [this] { stepShot(-1); };

        m_shotCounter = m_shotNav->addChild<Label>();
        m_shotCounter->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});

        m_nextBtn = m_shotNav->addChild<Button>("▶");
        m_nextBtn->setLayoutHints({.preferredWidth = 44, .maximumWidth = 44});
        m_nextBtn->onClicked = [this] { stepShot(1); };

        // Scrollable full description
        m_desc = content()->addChild<TextArea>(
            !m_fallbackDesc.empty() ? m_fallbackDesc : summary);
        m_desc->setReadOnly(true);
        m_desc->setWrapMode(TextArea::WrapMode::WordWrap);
        m_desc->setFrameVisible(false);
        m_desc->setLayoutHints({.fillWidth = true, .fillHeight = true, .minimumHeight = 110});

        auto* buttons = addButtonRow();
        m_webBtn = buttons->addChild<DialogButton>(tr("Website"));
        m_webBtn->setVisible(false);
        m_webBtn->onClicked = [this] {
            if (!m_homepage.empty()) {
                if (!m_openRunner) m_openRunner = std::make_unique<CommandRunner>();
                m_openRunner->run("/usr/bin/xdg-open", {m_homepage});
            }
        };
        auto* closeBtn = buttons->addChild<DialogButton>(tr("Close"), true);
        closeBtn->onClicked = [this] { requestClose(); };

        m_deferTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
        m_deferTimer->setSingleShot(true);
        onClosed = [this] {
            if (m_runner) m_runner->cancel();
            if (m_pendingAction && m_onAction) {
                m_pendingAction = false;
                auto cb = m_onAction;
                m_deferTimer->onTimeout = [cb = std::move(cb)] { cb(); };
                m_deferTimer->start(std::chrono::milliseconds(0));
            }
        };

        // Kick off async metadata & screenshot fetch
        if (m_source != "android" && m_source != "windows" && m_source != "curated" && !m_source.empty()) {
            m_runner = std::make_unique<CommandRunner>();
            m_runner->onFinished = [this](const std::string& output, const std::string&, bool ok) {
                m_loadingLabel->setVisible(false);
                if (!ok || output.empty())
                    return;
                applyDetailsJson(output);
            };
            m_runner->run(backend::helperPath("run-install.sh"),
                          {"app-details", m_source, m_pkgId, localeCode()});
        } else {
            m_loadingLabel->setVisible(false);
        }
    }

private:
    void stepShot(int delta)
    {
        if (m_screenshots.empty()) return;
        const int n = static_cast<int>(m_screenshots.size());
        m_shotIdx = (m_shotIdx + delta + n) % n;
        m_shotView->setSource(m_screenshots[m_shotIdx]);
        m_shotCounter->setText(
            std::string(tr("Preview")) + " " + std::to_string(m_shotIdx + 1) + " / " + std::to_string(n));
    }

    void applyDetailsJson(const std::string& raw)
    {
        try {
            const json d = json::parse(raw);
            const std::string name = d.value("name", std::string());
            if (!name.empty()) {
                m_title->setText(name);
                setTitle(name);
            }
            const std::string ver = d.value("version", std::string());
            const std::string repo = d.value("repo_label", std::string());
            const std::string badge = d.value("badge", std::string());
            std::string sub = ver;
            if (!repo.empty()) sub = sub.empty() ? repo : (sub + "  ·  " + repo);
            if (!badge.empty()) sub = sub.empty() ? badge : (sub + "  ·  " + badge);
            if (!sub.empty()) m_subtitle->setText(sub);

            std::vector<std::string> metaParts;
            if (!m_pkgId.empty()) metaParts.push_back(m_pkgId);
            const std::string lic = d.value("license", std::string());
            if (!lic.empty()) metaParts.push_back(lic);
            const std::string sz = d.value("size", std::string());
            if (!sz.empty()) metaParts.push_back(sz);
            const std::string maint = d.value("maintainer", std::string());
            if (!maint.empty()) metaParts.push_back(maint);
            if (!metaParts.empty()) {
                std::string joined;
                for (size_t i = 0; i < metaParts.size(); ++i) {
                    if (i) joined += "  ·  ";
                    joined += metaParts[i];
                }
                m_meta->setText(joined);
            }

            const std::string ic = d.value("icon_path", std::string());
            if (!ic.empty())
                m_icon->setSource(effectiveIconPath(ic));

            const std::string desc = d.value("description", std::string());
            if (!desc.empty())
                m_desc->setText(desc);

            const std::string hp = d.value("homepage", std::string());
            if (hp.rfind("https://", 0) == 0 || hp.rfind("http://", 0) == 0) {
                m_homepage = hp;
                m_webBtn->setVisible(true);
            }

            if (d.contains("screenshots") && d["screenshots"].is_array()) {
                m_screenshots.clear();
                std::error_code ec;
                for (const auto& s : d["screenshots"]) {
                    if (s.is_string()) {
                        const std::string p = s.get<std::string>();
                        if (!p.empty() && std::filesystem::exists(p, ec))
                            m_screenshots.push_back(p);
                    }
                }
                if (!m_screenshots.empty()) {
                    m_shotIdx = 0;
                    m_shotView->setSource(m_screenshots[0]);
                    m_shotBox->setVisible(true);
                    if (m_screenshots.size() > 1) {
                        m_shotCounter->setText(
                            std::string(tr("Preview")) + " 1 / " + std::to_string(m_screenshots.size()));
                        m_shotNav->setVisible(true);
                    }
                }
            }
        } catch (...) {
            // Ignore malformed JSON gracefully
        }
    }

    std::string m_source;
    std::string m_pkgId;
    std::string m_fallbackDesc;
    std::string m_homepage;
    std::function<void()> m_onAction;
    std::function<void()> m_onOpen;
    ImageView* m_icon = nullptr;
    Label* m_title = nullptr;
    Label* m_subtitle = nullptr;
    Label* m_meta = nullptr;
    Label* m_loadingLabel = nullptr;
    DialogButton* m_openBtn = nullptr;
    DialogButton* m_actionBtn = nullptr;
    ColumnLayout* m_shotBox = nullptr;
    ImageView* m_shotView = nullptr;
    RowLayout* m_shotNav = nullptr;
    Button* m_prevBtn = nullptr;
    Button* m_nextBtn = nullptr;
    Label* m_shotCounter = nullptr;
    TextArea* m_desc = nullptr;
    DialogButton* m_webBtn = nullptr;
    std::vector<std::string> m_screenshots;
    int m_shotIdx = 0;
    bool m_pendingAction = false;
    std::unique_ptr<base::Timer> m_deferTimer;
    std::unique_ptr<CommandRunner> m_runner;
    std::unique_ptr<CommandRunner> m_openRunner;
};

class CuratedRow : public ListRow
{
public:
    void syncInstalled(bool installed) { m_installed = installed; refresh(); }
    void setLocked(bool locked) { m_locked = locked; refresh(); }
    void setUpdateInfo(const std::string& versionTransition)
    {
        m_updateInfo = versionTransition;
        refresh();
    }

    CuratedRow(Window& window, const App& app, bool installed,
               std::function<void()> onUpdated = {},
               std::function<void()> onStateChanged = {})
        : m_window(window)
        , m_app(app)
        , m_installed(installed)
        , m_onUpdated(std::move(onUpdated))
        , m_onStateChanged(std::move(onStateChanged))
    {
        setInteractive(true);
        setHighlightOnPress(true);
        setMinimumRowHeight(metrics::twoLineRowHeight);
        auto icon = setLeading<ImageView>(effectiveIconPath(iconPath(app.icon)));
        icon->setFillMode(ImageView::FillMode::PreserveAspectFit);
        icon->setSourceSize({36, 36});
        icon->setCornerRadius(8);
        icon->setLayoutHints({.preferredWidth = 36, .preferredHeight = 36,
                              .maximumWidth = 36, .maximumHeight = 36});

        auto texts = addContent<ColumnLayout>();
        texts->setSpacing(metrics::textSpacing);
        texts->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});
        auto name = texts->addChild<Label>(app.name);
        name->setElide(Label::Elide::Right);
        name->setLayoutHints({.fillWidth = true});
        m_summary = texts->addChild<Label>(app.summary.get());
        m_summary->setElide(Label::Elide::Right);
        m_summary->setLayoutHints({.fillWidth = true});

        m_openBtn = addContent<DialogButton>(tr("Open"));
        m_openBtn->setLayoutHints({.preferredWidth = 84, .maximumWidth = 84,
                                   .verticalAlignment = Alignment::Center});
        m_openBtn->onClicked = [this] { launchApp(); };

        m_button = addContent<DialogButton>();
        m_button->setLayoutHints({.preferredWidth = 116, .maximumWidth = 116,
                                  .verticalAlignment = Alignment::Center});
        m_button->onClicked = [this] { run(); };
        onClicked = [this] { openDetails(); };
        refresh();
    }

private:
    void launchApp()
    {
        if (!m_openRunner)
            m_openRunner = std::make_unique<CommandRunner>();
        const std::string src = m_app.source.empty() ? "curated" : m_app.source;
        const std::string pkg = m_app.package.empty() ? m_app.key : m_app.package;
        m_openRunner->run(backend::helperPath("run-install.sh"),
                          {"launch", src, pkg, m_app.launchHint});
    }

    void openDetails()
    {
        if (m_dialogOpen) return;
        const std::string pkg = m_app.package.empty() ? m_app.key : m_app.package;
        const std::string src = m_app.source.empty() ? "curated" : m_app.source;
        const std::string btnText = m_locked ? std::string(tr("Locked"))
                                  : (m_installed && !m_updateInfo.empty()) ? std::string(tr("Update"))
                                  : (m_installed ? std::string(tr("Uninstall")) : std::string(tr("Install")));
        m_detailsDialog.reset();
        std::function<void()> openCb;
        if (m_installed && !m_locked && m_app.launchable)
            openCb = [this] { launchApp(); };
        m_detailsDialog = std::make_unique<AppDetailsDialog>(
            m_window, src, pkg, m_app.name, "",
            m_app.summary.get(), m_app.description.get(), iconPath(m_app.icon),
            m_installed, !m_locked, btnText, [this] { run(); }, std::move(openCb));
        m_detailsDialog->show();
    }
    static std::string iconBasename(const std::string& url)
    {
        const size_t slash = url.find_last_of('/');
        return (slash != std::string::npos) ? url.substr(slash + 1) : url;
    }

    static std::string iconPath(const std::string& url)
    {
        const std::string name = iconBasename(url);
        if (name.empty()) return {};
        std::error_code ec;
        for (const std::string& candidate : {
                 cachedIconDir() + "/" + name,
                 std::string(kSystemIconDir) + "/" + name,
                 std::string(kLegacyIconDir) + "/" + name}) {
            if (std::filesystem::exists(candidate, ec))
                return candidate;
        }
        return {};
    }

    void refresh()
    {
        if (m_locked) {
            m_summary->setText(m_app.summary.get());
            m_openBtn->setVisible(false);
            m_button->setText(tr("Locked"));
            m_button->setPrimary(false);
            m_button->setDestructive(false);
            m_button->setEnabled(false);
            return;
        }
        if (!m_dialogOpen)
            m_button->setEnabled(true);
        m_openBtn->setVisible(m_installed && m_app.launchable);
        if (m_installed && !m_updateInfo.empty()) {
            m_summary->setText(std::string("⬆ ") + tr("Update available") + ": " + m_updateInfo);
            m_button->setText(tr("Update"));
            m_button->setDestructive(false);
            m_button->setPrimary(true);
        } else {
            m_summary->setText(m_app.summary.get());
            m_button->setText(m_installed ? tr("Uninstall") : tr("Install"));
            m_button->setPrimary(!m_installed);
            m_button->setDestructive(m_installed);
        }
    }

    void run()
    {
        if (m_dialogOpen || m_locked) return;

        if (m_installed && !m_updateInfo.empty()) {
            doUpdateAction();
            return;
        }

        if (m_installed) {
            if (!m_confirmTimer) {
                m_confirmTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
                m_confirmTimer->setSingleShot(true);
            }
            m_confirmDialog.reset();
            m_confirmDialog = std::make_unique<ConfirmDialog>(m_window, m_app.name);
            m_confirmDialog->onResult = [this](bool confirmed) {
                if (confirmed) {
                    m_confirmTimer->onTimeout = [this] { doInstallAction(); };
                    m_confirmTimer->start(std::chrono::milliseconds(0));
                }
            };
            m_confirmDialog->show();
            return;
        }
        doInstallAction();
    }

    void doUpdateAction()
    {
        m_dialogOpen = true;
        m_button->setEnabled(false);
        m_dialog.reset();
        m_dialog = std::make_unique<InstallDialog>(m_window, m_app.name);
        m_dialog->onClosed = [this] {
            m_dialogOpen = false;
            refresh();
            if (m_onStateChanged) m_onStateChanged();
        };
        const std::string pkg = m_app.package.empty() ? m_app.key : m_app.package;
        const std::string src = m_app.source.empty() ? backend::nativeRepoKey() : m_app.source;
        m_dialog->run(backend::helperPath("run-install.sh"),
                      {"update-pkg", src, pkg}, m_button, [this](bool ok) {
                          if (ok) {
                              m_updateInfo.clear();
                              if (m_onUpdated) m_onUpdated();
                          }
                          if (m_onStateChanged) m_onStateChanged();
                          refresh();
                      });
    }

    void doInstallAction()
    {
        m_dialogOpen = true;
        m_button->setEnabled(false);
        m_dialog.reset();
        m_dialog = std::make_unique<InstallDialog>(m_window, m_app.name);
        const bool wasInstalled = m_installed;
        m_dialog->onClosed = [this] {
            m_dialogOpen = false;
            refresh();
            if (m_onStateChanged) m_onStateChanged();
        };
        std::vector<std::string> args;
        if (m_app.source == "android" && !m_app.package.empty()) {
            if (wasInstalled) {
                args = {"remove-pkg", "android", m_app.package};
            } else {
                args = {"install-pkg", "android", m_app.package, m_app.meta, m_app.name, iconBasename(m_app.icon)};
            }
        } else if (m_app.source == "windows" && !m_app.package.empty()) {
            if (wasInstalled) {
                args = {"remove-pkg", "windows", m_app.package};
            } else {
                args = {"install-pkg", "windows", m_app.package, m_app.meta, m_app.name, iconBasename(m_app.icon)};
            }
        } else if (m_app.source == "deb" && !m_app.package.empty()) {
            args = {wasInstalled ? (m_app.key + "-remove") : m_app.key};
        } else if (m_app.source == "script" || m_app.source.empty() || m_app.package.empty()) {
            args = {wasInstalled ? (m_app.key + "-remove") : m_app.key};
        } else {
            args = {wasInstalled ? "remove-pkg" : "install-pkg", m_app.source, m_app.package};
        }
        m_dialog->run(backend::helperPath("run-install.sh"),
                      args, m_button, [this, wasInstalled](bool ok) {
                          if (ok) {
                              m_installed = !wasInstalled;
                              if (!m_installed) m_updateInfo.clear();
                              desktopStemCache(true);
                          }
                          refresh();
                          if (m_onStateChanged) m_onStateChanged();
                      });
    }

    Window& m_window;
    App m_app;
    bool m_installed = false;
    bool m_locked = false;
    bool m_dialogOpen = false;
    std::string m_updateInfo;
    Label* m_summary = nullptr;
    DialogButton* m_openBtn = nullptr;
    DialogButton* m_button = nullptr;
    std::unique_ptr<CommandRunner> m_openRunner;
    std::unique_ptr<InstallDialog> m_dialog;
    std::unique_ptr<ConfirmDialog> m_confirmDialog;
    std::unique_ptr<base::Timer> m_confirmTimer;
    std::unique_ptr<AppDetailsDialog> m_detailsDialog;
    std::function<void()> m_onUpdated;
    std::function<void()> m_onStateChanged;
};

static std::string resolveActionSource(const Package& pkg, bool isCommunityTab)
{
    if (isExternalRuntimeRepo(pkg.repository))
        return pkg.repository;
    if (pkg.repository == "aur" || isCommunityTab)
        return backend::communityRepoKey();
    return backend::nativeRepoKey();
}

class PackageRow : public ListRow
{
public:
    explicit PackageRow(Window& window)
        : m_window(window)
    {
        setInteractive(true);
        setHighlightOnPress(true);
        setMinimumRowHeight(metrics::twoLineRowHeight);
        m_icon = setLeading<ImageView>(effectiveIconPath({}));
        m_icon->setFillMode(ImageView::FillMode::PreserveAspectFit);
        m_icon->setSourceSize({36, 36});
        m_icon->setCornerRadius(8);
        m_icon->setLayoutHints({.preferredWidth = 36, .preferredHeight = 36,
                                .maximumWidth = 36, .maximumHeight = 36});

        auto texts = addContent<ColumnLayout>();
        texts->setSpacing(metrics::textSpacing);
        texts->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});
        m_name = texts->addChild<Label>();
        m_name->setElide(Label::Elide::Right);
        m_name->setLayoutHints({.fillWidth = true});
        m_detail = texts->addChild<Label>();
        m_detail->setElide(Label::Elide::Right);
        m_detail->setLayoutHints({.fillWidth = true});
        m_description = texts->addChild<Label>();
        m_description->setElide(Label::Elide::Right);
        m_description->setLayoutHints({.fillWidth = true});
        m_openBtn = addContent<DialogButton>(tr("Open"));
        m_openBtn->setLayoutHints({.preferredWidth = 84, .maximumWidth = 84,
                                   .verticalAlignment = Alignment::Center});
        m_openBtn->onClicked = [this] { launchPkg(); };

        m_button = addContent<DialogButton>();
        m_button->setLayoutHints({.preferredWidth = 116, .maximumWidth = 116,
                                  .verticalAlignment = Alignment::Center});
        m_button->onClicked = [this] { run(); };
        onClicked = [this] {
            if (onOpenDetails) onOpenDetails();
        };
    }

    void setPackage(const Package& package, bool community,
                    std::function<void(bool)> onChanged,
                    std::function<void()> onDetails = {})
    {
        m_package = package;
        m_community = community;
        this->onChanged = std::move(onChanged);
        this->onOpenDetails = std::move(onDetails);
        m_icon->setSource(effectiveIconPath(package.iconPath));
        m_name->setText(package.name);
        m_detail->setText(package.version + "  ·  " + repoDisplayLabel(package.repository));
        m_description->setText(package.description);
        m_description->setVisible(!package.description.empty());
        refresh();
    }

    void triggerAction() { run(); }

    std::function<void(bool)> onChanged;
    std::function<void()> onOpenDetails;

private:
    std::string canonicalId() const
    {
        return m_package.id.empty() ? m_package.name : m_package.id;
    }

    bool isSystemProtected() const
    {
        return !isExternalRuntimeRepo(m_package.repository)
            && backend::isProtectedPackage(canonicalId());
    }

    void refresh()
    {
        if (isSystemProtected()) {
            m_openBtn->setVisible(false);
            m_button->setText(tr("System"));
            m_button->setPrimary(false);
            m_button->setDestructive(false);
            m_button->setEnabled(false);
        } else {
            m_openBtn->setVisible(canLaunchPackage(m_package));
            m_button->setText(m_package.installed ? tr("Uninstall") : tr("Install"));
            m_button->setPrimary(!m_package.installed);
            m_button->setDestructive(m_package.installed);
            m_button->setEnabled(true);
        }
    }

    void launchPkg()
    {
        if (!m_openRunner)
            m_openRunner = std::make_unique<CommandRunner>();
        const std::string src = resolveActionSource(m_package, m_community);
        m_openRunner->run(backend::helperPath("run-install.sh"),
                          {"launch", src, canonicalId(), ""});
    }

    void run()
    {
        if (isSystemProtected())
            return;
        if (m_dialogOpen) return;

        if (m_package.installed) {
            if (!m_confirmTimer) {
                m_confirmTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
                m_confirmTimer->setSingleShot(true);
            }
            m_confirmDialog.reset();
            m_confirmDialog = std::make_unique<ConfirmDialog>(m_window, m_package.name);
            m_confirmDialog->onResult = [this](bool confirmed) {
                if (confirmed) {
                    m_confirmTimer->onTimeout = [this] { doInstallAction(); };
                    m_confirmTimer->start(std::chrono::milliseconds(0));
                }
            };
            m_confirmDialog->show();
            return;
        }
        doInstallAction();
    }

    void doInstallAction()
    {
        m_dialogOpen = true;
        m_button->setEnabled(false);
        m_dialog.reset();
        m_dialog = std::make_unique<InstallDialog>(m_window, m_package.name);
        const std::string targetId = canonicalId();
        const bool wasInstalled = m_package.installed;

        m_dialog->onClosed = [this] {
            m_dialogOpen = false;
            refresh();
            if (onChanged) onChanged(m_package.installed);
        };

        const std::string src = resolveActionSource(m_package, m_community);
        const std::vector<std::string> args = {
            wasInstalled ? "remove-pkg" : "install-pkg", src, targetId};
        m_dialog->run(backend::helperPath("run-install.sh"), args, m_button,
                      [this, wasInstalled](bool ok) {
                          if (ok) {
                              m_package.installed = !wasInstalled;
                              desktopStemCache(true);
                          }
                          refresh();
                          if (onChanged) onChanged(m_package.installed);
                      });
    }

    Window& m_window;
    Package m_package;
    bool m_community = false;
    ImageView* m_icon = nullptr;
    Label* m_name = nullptr;
    Label* m_detail = nullptr;
    Label* m_description = nullptr;
    DialogButton* m_openBtn = nullptr;
    DialogButton* m_button = nullptr;
    bool m_dialogOpen = false;
    std::unique_ptr<CommandRunner> m_openRunner;
    std::unique_ptr<InstallDialog> m_dialog;
    std::unique_ptr<ConfirmDialog> m_confirmDialog;
    std::unique_ptr<base::Timer> m_confirmTimer;
};

enum class PackageTabMode { Installed, Native, Community, AppImage, MacOS };

class PackageTab : public ColumnLayout
{
public:
    PackageTab(Window& window, std::string title, PackageTabMode mode)
        : m_window(window)
        , m_title(std::move(title))
        , m_mode(mode)
    {
        setSpacing(metrics::xs);
        std::string placeholder;
        switch (m_mode) {
        case PackageTabMode::MacOS:
            placeholder = tr("Search 3,900+ macOS apps (Homebrew Cask)…");
            break;
        case PackageTabMode::AppImage:
            placeholder = tr("Search 1,200+ portable AppImage apps…");
            break;
        case PackageTabMode::Community:
            placeholder = backend::isDebian()
                ? tr("Search 2,500+ Flatpak apps (Flathub)…")
                : tr("Search 90,000+ AUR packages…");
            break;
        case PackageTabMode::Native:
            placeholder = backend::isDebian()
                ? tr("Search official Debian APT packages…")
                : tr("Search official Arch Linux packages…");
            break;
        case PackageTabMode::Installed:
            placeholder = tr("Filter installed apps and packages…");
            break;
        }
        m_search = addChild<cutefish::ui::SearchField>(std::move(placeholder));
        m_search->setLayoutHints({.fillWidth = true, .minimumWidth = 420});
        auto schedule = [this] {
            m_debounce->start(std::chrono::milliseconds(
                m_mode == PackageTabMode::Installed ? 150 : 450));
        };
        m_search->onTextEdited = schedule;
        m_search->onTextChanged = schedule;
        m_debounce = std::make_unique<base::Timer>(&Application::instance()->loop());
        m_debounce->setSingleShot(true);
        m_debounce->onTimeout = [this] { query(); };

        if (m_mode == PackageTabMode::Installed) {
            m_filterBar = addChild<SegmentedControl>(std::vector<std::string>{tr("All"), tr("Packages")});
            m_filterBar->setLayoutHints({.fillWidth = true});
            m_filterBar->setVisible(false);
            m_filterBar->onCurrentChanged = [this](int index) {
                if (index >= 0 && static_cast<size_t>(index) < m_filterKeys.size()) {
                    m_activeFilter = m_filterKeys[index];
                    present(applyFilters(m_cache, m_search->text()));
                }
            };
        } else {
            // Explicit Featured header banner (only shown while search box is empty)
            m_featuredBanner = addChild<Card>(Card::Style::Padded);
            m_featuredBanner->setLayoutHints({.fillWidth = true});
            auto* fCol = m_featuredBanner->addChild<ColumnLayout>();
            fCol->setSpacing(3);
            fCol->setLayoutHints({.fillWidth = true});

            std::string fTitle, fSub;
            if (m_mode == PackageTabMode::Native) {
                if (backend::isDebian()) {
                    fTitle = tr("★ Featured — Official Debian Apps");
                    fSub = tr("Popular desktop apps from Debian repositories · Type above to search all APT packages, or click any app for details.");
                } else {
                    fTitle = tr("★ Featured — Official Arch Linux Apps");
                    fSub = tr("Popular desktop apps with AppStream icons & previews · Type above to search all Arch repositories, or click any app for details.");
                }
            } else if (m_mode == PackageTabMode::Community) {
                if (backend::isDebian()) {
                    fTitle = tr("★ Featured — Popular Flatpak Apps (Flathub)");
                    fSub = tr("Sandboxed Linux desktop apps from Flathub · Flatpak & Flathub are configured automatically on your first install.");
                } else {
                    fTitle = tr("★ Featured — Most Popular on AUR");
                    fSub = tr("Ranked by live AUR votes & popularity · Type above to search 90,000+ community packages, or click any app for details.");
                }
            } else if (m_mode == PackageTabMode::AppImage) {
                fTitle = tr("★ Featured — Portable AppImage Apps");
                fSub = tr("Self-contained apps from AppImageHub with automatic desktop integration · Double-click any .AppImage or search above.");
            } else {
                fTitle = tr("★ Featured — macOS Apps (Reef)");
                fSub = tr("Verified Reef apps + top Homebrew Cask installs (30d) · Type above to search 3,900+ macOS apps, or click any app for details.");
            }
            auto* titleLbl = fCol->addChild<Label>(fTitle);
            titleLbl->setWeight(600);
            titleLbl->setLayoutHints({.fillWidth = true});
            auto* subLbl = fCol->addChild<Label>(fSub);
            subLbl->setElide(Label::Elide::Right);
            subLbl->setLayoutHints({.fillWidth = true});
        }

        m_list = addChild<ListView>();
        m_list->setLayoutHints({.fillWidth = true, .fillHeight = true});
        m_list->setRowHeight(metrics::twoLineRowHeight);
        m_list->setSpacing(0);
        m_list->createItem = [this] { return std::make_unique<PackageRow>(m_window); };
        m_list->bindItem = [this](View* item, size_t row) {
            if (row < m_packages.size()) {
                auto* pkgRow = static_cast<PackageRow*>(item);
                pkgRow->setPackage(
                    m_packages[row], m_mode == PackageTabMode::Community,
                    [this, row](bool nowInstalled) {
                        if (m_mode == PackageTabMode::Installed) {
                            m_cacheLoaded = false;
                            query();
                        } else {
                            if (row < m_packages.size())
                                m_packages[row].installed = nowInstalled;
                            m_list->reload();
                        }
                    },
                    [this, row] { openDetailsForRow(row); });
            }
        };

        m_status = addChild<Label>();
        m_status->setLayoutHints({.fillWidth = true});
    }

    void activate()
    {
        if (m_mode == PackageTabMode::Installed) {
            refreshFilterBar();
            m_cacheLoaded = false;
        }
        query();
    }

private:
    void refreshFilterBar()
    {
        if (!m_filterBar) return;
        const bool hasFlatpak = flatpakInstalledFast();
        const bool hasAppImage = appImageInstalledFast();
        const bool hasAndroid = waydroidInstalledFast();
        const bool hasWindows = wineInstalledFast();
        const bool hasMacOS = reefInstalledFast();
        if (!hasFlatpak && !hasAppImage && !hasAndroid && !hasWindows && !hasMacOS) {
            m_filterBar->setVisible(false);
            m_activeFilter = "all";
            m_filterKeys = {"all"};
            return;
        }
        std::vector<std::string> labels = {tr("All")};
        m_filterKeys = {"all"};
        if (hasFlatpak) {
            labels.push_back("Flatpak");
            m_filterKeys.push_back("flatpak");
        }
        if (hasAppImage) {
            labels.push_back("AppImage");
            m_filterKeys.push_back("appimage");
        }
        if (hasAndroid) {
            labels.push_back("Android");
            m_filterKeys.push_back("android");
        }
        if (hasWindows) {
            labels.push_back("Windows");
            m_filterKeys.push_back("windows");
        }
        if (hasMacOS) {
            labels.push_back("macOS");
            m_filterKeys.push_back("macos");
        }
        labels.push_back(tr("Packages"));
        m_filterKeys.push_back("installed");

        int keepIdx = 0;
        for (size_t i = 0; i < m_filterKeys.size(); ++i) {
            if (m_filterKeys[i] == m_activeFilter) {
                keepIdx = static_cast<int>(i);
                break;
            }
        }
        m_activeFilter = m_filterKeys[keepIdx];
        m_filterBar->setItems(std::move(labels));
        m_filterBar->setCurrentIndex(keepIdx, false);
        m_filterBar->setVisible(true);
    }

    std::vector<Package> applyFilters(const std::vector<Package>& source,
                                      const std::string& text) const
    {
        std::vector<Package> base;
        if (m_activeFilter == "all") {
            base = source;
        } else {
            for (const auto& pkg : source) {
                if (pkg.repository == m_activeFilter)
                    base.push_back(pkg);
            }
        }
        return filter(base, text);
    }

    void clearResults()
    {
        m_packages.clear();
        m_list->setRowCount(0);
        m_list->reload();
    }

    void query()
    {
        const std::string text = m_search->text();
        if (m_featuredBanner)
            m_featuredBanner->setVisible(text.empty());

        if (m_mode != PackageTabMode::Installed && text.size() == 1) {
            clearResults();
            m_status->setText(
                m_mode == PackageTabMode::MacOS
                    ? tr("Type at least two characters to search Homebrew Cask (runs via Reef).")
                    : tr("Type at least two characters to search."));
            return;
        }
        if (m_mode != PackageTabMode::Installed && text.empty()) {
            m_status->setText(tr("Loading featured apps…"));
        }
        if (m_mode == PackageTabMode::Installed && m_cacheLoaded) {
            present(applyFilters(m_cache, text));
            return;
        }
        if (m_runner && m_runner->isRunning())
            return;
        m_activeQuery = text;
        if (!m_runner) m_runner = std::make_unique<CommandRunner>(m_mode == PackageTabMode::Community ? 3 : 2);
        m_runner->onFinished = [this](const std::string& output, const std::string& error, bool ok) {
            const std::string used = m_activeQuery;
            if (!ok) {
                clearResults();
                m_status->setText(error.empty() ? tr("The query failed.") : error);
            } else if (m_mode == PackageTabMode::Installed) {
                m_cache = parseInstalled(output);
                m_cacheLoaded = true;
                present(applyFilters(m_cache, m_search->text()));
            } else {
                const std::string defRepo =
                    (m_mode == PackageTabMode::Community) ? backend::communityRepoKey()
                  : (m_mode == PackageTabMode::AppImage)  ? "appimage"
                  : (m_mode == PackageTabMode::MacOS)     ? "macos"
                                                          : backend::nativeRepoKey();
                present(parseSearch(output, defRepo));
            }
            if (m_search->text() != used)
                m_debounce->start(std::chrono::milliseconds(0));
        };
        const std::string lang = localeCode();
        const std::string runner = backend::helperPath("run-install.sh");
        if (m_mode == PackageTabMode::Installed) {
            m_runner->run(runner, {"list-installed"});
        } else if (m_mode == PackageTabMode::Community) {
            if (text.empty())
                m_runner->run(runner, {"featured-community", lang});
            else
                m_runner->run(runner, {"search-community", text, lang});
        } else if (m_mode == PackageTabMode::AppImage) {
            m_runner->run(runner, {"search-appimage", text, lang});
        } else if (m_mode == PackageTabMode::MacOS) {
            m_runner->run(runner, {"search-macos", text, lang});
        } else {
            if (text.empty())
                m_runner->run(runner, {"featured-native", lang});
            else
                m_runner->run(runner, {"search-native", text, lang});
        }
    }

    void present(std::vector<Package> packages)
    {
        m_packages = std::move(packages);
        if (m_mode == PackageTabMode::MacOS && m_search->text().empty()) {
            m_status->setText(
                std::to_string(m_packages.size()) + " "
                + tr("featured apps · type above to search 3,900+ Homebrew Cask apps"));
        } else if (m_mode == PackageTabMode::AppImage && m_search->text().empty()) {
            m_status->setText(
                std::to_string(m_packages.size()) + " "
                + tr("featured apps · type above to search 1,200+ AppImageHub apps"));
        } else if (m_mode == PackageTabMode::Community && m_search->text().empty()) {
            m_status->setText(
                std::to_string(m_packages.size()) + " "
                + (backend::isDebian()
                       ? tr("featured apps · type above to search 2,500+ Flathub apps")
                       : tr("featured apps · type above to search 90,000+ AUR packages")));
        } else if (m_mode == PackageTabMode::Native && m_search->text().empty()) {
            m_status->setText(
                std::to_string(m_packages.size()) + " "
                + (backend::isDebian()
                       ? tr("featured apps · type above to search all Debian APT repositories")
                       : tr("featured apps · type above to search all Arch repositories")));
        } else {
            m_status->setText(std::to_string(m_packages.size()) + " " + tr("packages"));
        }
        m_list->setRowCount(m_packages.size());
        m_list->reload();
    }

    void openDetailsForRow(size_t row)
    {
        if (row >= m_packages.size()) return;
        const Package pkg = m_packages[row];
        const std::string id = pkg.id.empty() ? pkg.name : pkg.id;
        const std::string src = resolveActionSource(pkg, m_mode == PackageTabMode::Community);
        const bool prot = !isExternalRuntimeRepo(pkg.repository)
                       && backend::isProtectedPackage(id);
        const std::string btnText = prot ? std::string(tr("System"))
                                         : (pkg.installed ? std::string(tr("Uninstall"))
                                                          : std::string(tr("Install")));
        m_detailsDialog.reset();
        std::function<void()> openCb;
        if (!prot && canLaunchPackage(pkg)) {
            openCb = [this, src, id] {
                if (!m_openRunner)
                    m_openRunner = std::make_unique<CommandRunner>();
                m_openRunner->run(backend::helperPath("run-install.sh"),
                                  {"launch", src, id, ""});
            };
        }
        m_detailsDialog = std::make_unique<AppDetailsDialog>(
            m_window, src, id, pkg.name, pkg.version,
            pkg.description, pkg.description, pkg.iconPath,
            pkg.installed, !prot, btnText,
            [this, pkg, id] { runActionForPackage(pkg, id); },
            std::move(openCb));
        m_detailsDialog->show();
    }

    void runActionForPackage(const Package& pkg, const std::string& targetId)
    {
        if (pkg.installed) {
            if (!m_confirmTimer) {
                m_confirmTimer = std::make_unique<base::Timer>(&Application::instance()->loop());
                m_confirmTimer->setSingleShot(true);
            }
            m_confirmDialog.reset();
            m_confirmDialog = std::make_unique<ConfirmDialog>(m_window, pkg.name);
            m_confirmDialog->onResult = [this, pkg, targetId](bool confirmed) {
                if (confirmed) {
                    m_confirmTimer->onTimeout = [this, pkg, targetId] {
                        executePackageInstall(pkg, targetId);
                    };
                    m_confirmTimer->start(std::chrono::milliseconds(0));
                }
            };
            m_confirmDialog->show();
            return;
        }
        executePackageInstall(pkg, targetId);
    }

    void executePackageInstall(const Package& pkg, const std::string& targetId)
    {
        const bool wasInstalled = pkg.installed;
        m_installDialog.reset();
        m_installDialog = std::make_unique<InstallDialog>(m_window, pkg.name);
        const std::string src = resolveActionSource(pkg, m_mode == PackageTabMode::Community);
        const std::vector<std::string> args = {
            wasInstalled ? "remove-pkg" : "install-pkg", src, targetId};
        m_installDialog->run(backend::helperPath("run-install.sh"), args, nullptr,
                             [this, targetId, wasInstalled](bool ok) {
                                 if (!ok) return;
                                 desktopStemCache(true);
                                 if (m_mode == PackageTabMode::Installed) {
                                     m_cacheLoaded = false;
                                     query();
                                 } else {
                                     for (auto& p : m_packages) {
                                         const std::string pid = p.id.empty() ? p.name : p.id;
                                         if (pid == targetId)
                                             p.installed = !wasInstalled;
                                     }
                                     m_list->reload();
                                 }
                             });
    }

    Window& m_window;
    std::string m_title;
    PackageTabMode m_mode = PackageTabMode::Native;
    bool m_cacheLoaded = false;
    std::string m_activeQuery;
    std::string m_activeFilter = "all";
    std::vector<std::string> m_filterKeys = {"all"};
    std::vector<Package> m_cache;
    std::vector<Package> m_packages;
    cutefish::ui::SearchField* m_search = nullptr;
    SegmentedControl* m_filterBar = nullptr;
    Card* m_featuredBanner = nullptr;
    ListView* m_list = nullptr;
    Label* m_status = nullptr;
    std::unique_ptr<CommandRunner> m_runner;
    std::unique_ptr<CommandRunner> m_openRunner;
    std::unique_ptr<base::Timer> m_debounce;
    std::unique_ptr<AppDetailsDialog> m_detailsDialog;
    std::unique_ptr<ConfirmDialog> m_confirmDialog;
    std::unique_ptr<base::Timer> m_confirmTimer;
    std::unique_ptr<InstallDialog> m_installDialog;
};

// ─── Updates tab: official Arch, AUR, npm, Android & Windows ───
class UpdateRow : public ListRow
{
public:
    explicit UpdateRow(Window& window)
        : m_window(window)
    {
        setInteractive(false);
        setMinimumRowHeight(metrics::twoLineRowHeight);
        auto texts = addContent<ColumnLayout>();
        texts->setSpacing(metrics::textSpacing);
        texts->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});
        m_name = texts->addChild<Label>();
        m_name->setElide(Label::Elide::Right);
        m_name->setLayoutHints({.fillWidth = true});
        m_detail = texts->addChild<Label>();
        m_detail->setElide(Label::Elide::Right);
        m_detail->setLayoutHints({.fillWidth = true});

        m_button = addContent<DialogButton>(tr("Update"), true);
        m_button->setLayoutHints({.preferredWidth = 116, .maximumWidth = 116,
                                  .verticalAlignment = Alignment::Center});
        m_button->onClicked = [this] { run(); };
    }

    void setUpdate(const UpdateItem& item, std::function<void()> onDone)
    {
        m_item = item;
        m_onDone = std::move(onDone);
        m_name->setText(item.name);
        m_detail->setText(item.oldVersion + "  →  " + item.newVersion + "  ·  " + repoDisplayLabel(item.source));
        m_button->setText(tr("Update"));
        m_button->setEnabled(!m_dialogOpen);
    }

private:
    void run()
    {
        if (m_dialogOpen) return;
        m_dialogOpen = true;
        m_button->setEnabled(false);
        m_dialog.reset();
        m_dialog = std::make_unique<InstallDialog>(m_window, m_item.name);
        m_dialog->onClosed = [this] {
            m_dialogOpen = false;
            m_button->setEnabled(true);
        };
        m_dialog->run(backend::helperPath("run-install.sh"),
                      {"update-pkg", m_item.source, m_item.name}, m_button,
                      [this](bool ok) {
                          m_dialogOpen = false;
                          if (ok && m_onDone) m_onDone();
                      });
    }

    Window& m_window;
    UpdateItem m_item;
    Label* m_name = nullptr;
    Label* m_detail = nullptr;
    DialogButton* m_button = nullptr;
    bool m_dialogOpen = false;
    std::unique_ptr<InstallDialog> m_dialog;
    std::function<void()> m_onDone;
};

class UpdatesTab : public ColumnLayout
{
public:
    explicit UpdatesTab(Window& window)
        : m_window(window)
    {
        setSpacing(metrics::s);

        auto* bar = addChild<RowLayout>();
        bar->setSpacing(metrics::s);
        bar->setLayoutHints({.fillWidth = true});

        m_status = bar->addChild<Label>(tr("Checking for updates…"));
        m_status->setLayoutHints({.fillWidth = true, .verticalAlignment = Alignment::Center});

        m_checkBtn = bar->addChild<Button>(tr("Check again"));
        m_checkBtn->setLayoutHints({.preferredWidth = 132, .maximumWidth = 132});
        m_checkBtn->onClicked = [this] { check(); };

        m_updateAllBtn = bar->addChild<DialogButton>(tr("Update all"), true);
        m_updateAllBtn->setLayoutHints({.preferredWidth = 136, .maximumWidth = 136,
                                        .verticalAlignment = Alignment::Center});
        m_updateAllBtn->setEnabled(false);
        m_updateAllBtn->onClicked = [this] { updateAll(); };

        m_list = addChild<ListView>();
        m_list->setLayoutHints({.fillWidth = true, .fillHeight = true});
        m_list->setRowHeight(metrics::twoLineRowHeight);
        m_list->setSpacing(0);
        m_list->createItem = [this] { return std::make_unique<UpdateRow>(m_window); };
        m_list->bindItem = [this](View* item, size_t row) {
            if (row < m_updates.size())
                static_cast<UpdateRow*>(item)->setUpdate(m_updates[row], [this] { check(); });
        };
    }

    void check()
    {
        if (m_runner && m_runner->isRunning()) return;
        m_checkBtn->setEnabled(false);
        m_status->setText(tr("Checking for updates…"));
        if (!m_runner) m_runner = std::make_unique<CommandRunner>(2);
        m_runner->onFinished = [this](const std::string& output, const std::string&, bool) {
            m_checkBtn->setEnabled(true);
            m_updates = parseUpdates(output);
            m_list->setRowCount(m_updates.size());
            m_list->reload();
            m_updateAllBtn->setEnabled(!m_updates.empty());

            if (m_updates.empty()) {
                m_status->setText(std::string("✅  ") + tr("Everything is up to date"));
            } else {
                m_status->setText(std::string("⬆  ") + std::to_string(m_updates.size()) + " " + tr("updates available"));
            }

            if (onUpdatesChanged) {
                std::unordered_map<std::string, std::string> map;
                for (const auto& u : m_updates)
                    map[u.name] = u.oldVersion + " → " + u.newVersion;
                onUpdatesChanged(std::move(map));
            }
        };
        m_runner->run(backend::helperPath("run-install.sh"), {"check-updates"});
    }

    std::function<void(std::unordered_map<std::string, std::string>)> onUpdatesChanged;

private:
    void updateAll()
    {
        if (m_dialogOpen || m_updates.empty()) return;
        m_dialogOpen = true;
        m_updateAllBtn->setEnabled(false);
        m_dialog.reset();
        m_dialog = std::make_unique<InstallDialog>(m_window, tr("System Update"));
        m_dialog->onClosed = [this] {
            m_dialogOpen = false;
            m_updateAllBtn->setEnabled(!m_updates.empty());
        };
        m_dialog->run(backend::helperPath("run-install.sh"), {"system-update"},
                      m_updateAllBtn, [this](bool) {
                          m_dialogOpen = false;
                          check();
                      });
    }

    Window& m_window;
    Label* m_status = nullptr;
    Button* m_checkBtn = nullptr;
    DialogButton* m_updateAllBtn = nullptr;
    ListView* m_list = nullptr;
    std::vector<UpdateItem> m_updates;
    std::unique_ptr<CommandRunner> m_runner;
    bool m_dialogOpen = false;
    std::unique_ptr<InstallDialog> m_dialog;
};

// ─── Header title bar inside WindowHeader (title + subtle About button on the right) ───
class HeaderTitle : public View
{
public:
    explicit HeaderTitle(std::string title, std::function<void(View*)> onMenu)
    {
        m_label = addChild<Label>(std::move(title));
        m_label->setFontSize(metrics::points(metrics::headerTitlePointSize));
        m_label->setWeight(600);

        m_aboutBtn = addChild<HeaderButton>("menu", 32);
        m_aboutBtn->setToolTip(tr("Menu"));
        m_aboutBtn->onClicked = [this, cb = std::move(onMenu)] {
            if (cb)
                cb(m_aboutBtn);
        };
    }

protected:
    void layout() override
    {
        const Theme& theme = Theme::current();
        const Window* win = window();
        m_label->setColor(!win || win->isActive() ? theme.text : theme.disabledText);
        const double w = geometry().width;
        const double h = geometry().height;
        const double btnSize = 32.0;
        const double btnX = std::max(0.0, w - btnSize - 6.0);
        const double btnY = std::max(0.0, (h - btnSize) / 2.0);
        m_aboutBtn->setGeometry({btnX, btnY, btnSize, btnSize});

        const SizeF hint = m_label->sizeHint();
        const double y = std::max(0.0, (h - hint.height) / 2.0);
        m_label->setGeometry({8.0, y, std::max(0.0, btnX - 16.0), hint.height});
    }

private:
    Label* m_label = nullptr;
    HeaderButton* m_aboutBtn = nullptr;
};

// ─── Scrollable wrapper for the Apps catalog column ───
class CatalogContent : public View
{
public:
    CatalogContent()
    {
        column = addChild<ColumnLayout>();
        column->setSpacing(metrics::sectionSpacing);
    }

    SizeF sizeHint() const override
    {
        const SizeF size = column->sizeHint();
        return {size.width, size.height + 16.0};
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

// ─── Root window layout: Header + pinned TabBar + active tab body ───
class AppCenterRoot : public View
{
public:
    explicit AppCenterRoot(std::function<void(View*)> onMenu)
    {
        header = addChild<WindowHeader>(kHeaderHeight);
        header->setButtonsCentered(true);
        header->setContent<HeaderTitle>(tr("App Center"), std::move(onMenu));

        tabBar = addChild<TabBar>(std::vector<std::string>{
            tr("Apps"), tr("Updates"), tr("Installed"),
            tr(backend::nativeTabLabel()), tr(backend::communityTabLabel()),
            tr("AppImage"), tr("macOS")});
    }

    WindowHeader* header = nullptr;
    TabBar* tabBar = nullptr;
    std::array<View*, 7> tabs{};

protected:
    void paint(Painter& painter) override
    {
        painter.fillRect(localRect(), Theme::current().background);
    }

    void layout() override
    {
        const double w = geometry().width;
        const double h = geometry().height;
        header->setGeometry({0.0, 0.0, w, kHeaderHeight});

        const double tabH = tabBar->sizeHint().height;
        const double bodyW = std::max(0.0, w - 2.0 * kContentPadding);
        const double tabY = kHeaderHeight + 8.0;
        tabBar->setGeometry({kContentPadding, tabY, bodyW, tabH});

        const double bodyY = tabY + tabH + 14.0;
        const double bodyH = std::max(0.0, h - bodyY - 16.0);
        for (View* tab : tabs) {
            if (tab)
                tab->setGeometry({kContentPadding, bodyY, bodyW, bodyH});
        }
    }
};

} // namespace (anonymous)

AppCenterWindow::AppCenterWindow()
    : m_window(std::make_unique<Window>())
{
    m_window->setTitle(tr("App Center"));
    m_window->setMinimumSize({820, 520});
    m_window->resize({980, 680});
    m_window->setRestoreId("cutefish-appcenter");

    auto rootPtr = std::make_unique<AppCenterRoot>([this](View* anchor) { showHeaderMenu(anchor); });
    auto* root = rootPtr.get();
    m_window->setContentView(std::move(rootPtr));
    m_tabBar = root->tabBar;

    // Tab 0: Scrollable Curated Apps catalog
    m_curatedScroll = root->addChild<ScrollView>();
    m_curatedScroll->setVerticalBarPadding(ScrollBar::inset, ScrollBar::inset);
    m_curatedScroll->setBottomCornerRadius(Theme::current().windowRadius);
    auto* catalogContent = m_curatedScroll->setContent<CatalogContent>();
    m_curated = catalogContent->column;

    m_updateBanner = catalogContent->column->addChild<Label>();
    m_updateBanner->setLayoutHints({.fillWidth = true});
    m_updateBanner->setVisible(false);

    // Tab 1: Updates
    auto* updatesTab = root->addChild<UpdatesTab>(*m_window);
    updatesTab->onUpdatesChanged = [this](std::unordered_map<std::string, std::string> updates) {
        onUpdatesAvailable(std::move(updates));
    };

    // Tab 2..6: Installed, Native (Pacman/APT), Community (AUR/Flatpak), AppImage, macOS (Reef)
    auto* installedTab = root->addChild<PackageTab>(*m_window, tr("Installed"), PackageTabMode::Installed);
    auto* nativeTab = root->addChild<PackageTab>(*m_window, tr(backend::nativeTabLabel()), PackageTabMode::Native);
    auto* communityTab = root->addChild<PackageTab>(*m_window, tr(backend::communityTabLabel()), PackageTabMode::Community);
    auto* appImageTab = root->addChild<PackageTab>(*m_window, tr("AppImage"), PackageTabMode::AppImage);
    auto* macosTab = root->addChild<PackageTab>(*m_window, tr("macOS"), PackageTabMode::MacOS);

    m_tabs = {m_curatedScroll, updatesTab, installedTab, nativeTab, communityTab, appImageTab, macosTab};
    root->tabs = m_tabs;

    m_tabBar->onCurrentChanged = [this](int index) {
        showTab(index);
        if (index == 0)
            refreshCurated();
        if (auto* tab = dynamic_cast<PackageTab*>(m_tabs[index]))
            tab->activate();
    };

    m_window->addShortcut(ControlModifier, 0x0071, [] { Application::instance()->quit(); });

    buildCurated();
    showTab(0);
    m_tabBar->setCurrentIndex(0, false);

    // Kick off non-blocking background tasks
    refreshCurated();
    syncCatalog();
    updatesTab->check();
}

AppCenterWindow::~AppCenterWindow() = default;

void AppCenterWindow::show()
{
    m_window->show();
}

void AppCenterWindow::activate(const std::string& activationToken)
{
    m_window->show();
    if (!activationToken.empty())
        m_window->activate(activationToken);
    else
        m_window->activate();
}

void AppCenterWindow::switchToTab(const std::string& name, const std::string& activationToken)
{
    activate(activationToken);
    if (name == "repos" || name == "repositories") {
        showRepositories(0, false);
        return;
    }
    if (name == "mirrors") {
        showRepositories(1, true);
        return;
    }
    int idx = 0;
    if (name == "updates") idx = 1;
    else if (name == "installed") idx = 2;
    else if (name == "pacman" || name == "apt" || name == "native") idx = 3;
    else if (name == "aur" || name == "flatpak" || name == "community") idx = 4;
    else if (name == "appimage") idx = 5;
    else if (name == "macos" || name == "reef" || name == "brew") idx = 6;
    m_tabBar->setCurrentIndex(idx, false);
    showTab(idx);
    if (idx == 0)
        refreshCurated();
    if (auto* tab = dynamic_cast<PackageTab*>(m_tabs[idx]))
        tab->activate();
}

void AppCenterWindow::installLocalApk(const std::string& apkPath, const std::string& activationToken)
{
    activate(activationToken);
    if (apkPath.empty()) return;
    const std::string fname = std::filesystem::path(apkPath).filename().string();
    m_apkDialog.reset();
    m_apkDialog = std::make_unique<InstallDialog>(
        *m_window, std::string(tr("Install Android App")) + " — " + fname);
    m_apkDialog->onClosed = [this] {
        refreshCurated();
        if (auto* tab = dynamic_cast<PackageTab*>(m_tabs[2]))
            tab->activate();
    };
    m_apkDialog->run(backend::helperPath("waydroid-helper.sh"),
                     {"install-local", apkPath}, nullptr, [this](bool) {
                         refreshCurated();
                     });
}

void AppCenterWindow::installLocalAppImage(const std::string& appImagePath, const std::string& activationToken)
{
    activate(activationToken);
    if (appImagePath.empty()) return;
    const std::string fname = std::filesystem::path(appImagePath).filename().string();
    m_appImageDialog.reset();
    m_appImageDialog = std::make_unique<InstallDialog>(
        *m_window, std::string(tr("Install AppImage")) + " — " + fname);
    m_appImageDialog->onClosed = [this] {
        refreshCurated();
        if (auto* tab = dynamic_cast<PackageTab*>(m_tabs[2]))
            tab->activate();
    };
    m_appImageDialog->run(backend::helperPath("appimage-helper.sh"),
                          {"install-local", appImagePath}, nullptr, [this](bool) {
                              refreshCurated();
                          });
}

void AppCenterWindow::buildCurated()
{
    auto* curated = static_cast<ColumnLayout*>(m_curated);
    for (View* section : m_curatedSections)
        curated->takeChild(section);
    m_curatedSections.clear();
    m_curatedEntries.clear();
    m_gatedCategories.clear();

    m_loadedCatalogText = readCatalogText();
    const auto categories = parseCategories(m_loadedCatalogText);

    auto* updatesTab = dynamic_cast<UpdatesTab*>(m_tabs[1]);
    for (const auto& category : categories) {
        auto* section = curated->addChild<Section>(category.name.get());
        m_curatedSections.push_back(section);

        const bool isGated = !category.requiresKey.empty();
        GatedCategory gated;
        if (isGated) {
            gated.requiresKey = category.requiresKey;
            std::string noticeText = category.requiresMessage.get();
            if (noticeText.empty())
                noticeText = tr("Install the required runtime above before installing apps in this category.");
            auto* notice = section->addChild<Footnote>(std::string("⚠  ") + noticeText);
            notice->setLayoutHints({.fillWidth = true});
            gated.notice = notice;
        }

        auto* card = section->addChild<Card>(Card::Style::List);
        for (const auto& app : category.apps) {
            auto* row = card->addChild<CuratedRow>(
                *m_window, app, false,
                [updatesTab] { if (updatesTab) updatesTab->check(); },
                [this] { refreshCurated(); });
            if (isGated) {
                row->setLocked(true);
                gated.setLockedCallbacks.push_back([row](bool locked) { row->setLocked(locked); });
            }
            CuratedEntry entry;
            entry.key = app.key;
            entry.source = app.source;
            entry.package = app.package;
            entry.setInstalled = [row](bool installed) { row->syncInstalled(installed); };
            entry.setUpdate = [row](const std::string& ver) { row->setUpdateInfo(ver); };
            if (!app.package.empty()) {
                auto it = m_pendingUpdates.find(app.package);
                if (it != m_pendingUpdates.end())
                    row->setUpdateInfo(it->second);
            }
            m_curatedEntries.push_back(std::move(entry));
        }

        if (isGated)
            m_gatedCategories.push_back(std::move(gated));
    }
}

void AppCenterWindow::syncCatalog()
{
    if (!m_catalogSyncer)
        m_catalogSyncer = std::make_unique<CatalogSyncer>();
    m_catalogSyncer->onUpdated = [this] {
        const std::string fresh = readCatalogText();
        if (!fresh.empty() && fresh != m_loadedCatalogText) {
            buildCurated();
            refreshCurated();
        }
    };
    m_catalogSyncer->sync();
}

void AppCenterWindow::onUpdatesAvailable(std::unordered_map<std::string, std::string> updates)
{
    m_pendingUpdates = std::move(updates);
    updateTabLabels(m_pendingUpdates.size());

    if (m_updateBanner) {
        if (m_pendingUpdates.empty()) {
            m_updateBanner->setVisible(false);
        } else {
            m_updateBanner->setText(
                std::string("⬆  ") + std::to_string(m_pendingUpdates.size()) + " "
                + tr("updates available — open the Updates tab to install"));
            m_updateBanner->setVisible(true);
        }
    }

    for (const auto& entry : m_curatedEntries) {
        if (entry.package.empty()) continue;
        auto it = m_pendingUpdates.find(entry.package);
        entry.setUpdate(it != m_pendingUpdates.end() ? it->second : std::string());
    }
}

void AppCenterWindow::updateTabLabels(size_t updateCount)
{
    if (!m_tabBar) return;
    const int current = m_tabBar->currentIndex();
    std::string updatesLabel = tr("Updates");
    if (updateCount > 0)
        updatesLabel += " (" + std::to_string(updateCount) + ")";
    m_tabBar->setItems({tr("Apps"), updatesLabel, tr("Installed"),
                        tr(backend::nativeTabLabel()), tr(backend::communityTabLabel()),
                        tr("AppImage"), tr("macOS")});
    m_tabBar->setCurrentIndex(current, false);
}

void AppCenterWindow::refreshCurated()
{
    if (!m_checker)
        m_checker = std::make_unique<InstalledChecker>();

    std::vector<InstalledChecker::Spec> specs;
    specs.reserve(m_curatedEntries.size());
    for (const auto& entry : m_curatedEntries)
        specs.push_back({entry.key, entry.source, entry.package});

    m_checker->onResults = [this](std::unordered_set<std::string> installed) {
        for (const auto& entry : m_curatedEntries)
            entry.setInstalled(installed.count(entry.key) != 0);
        for (auto& gated : m_gatedCategories) {
            const bool unlocked = installed.count(gated.requiresKey) != 0;
            if (gated.notice)
                gated.notice->setVisible(!unlocked);
            for (auto& setLocked : gated.setLockedCallbacks)
                setLocked(!unlocked);
        }
    };
    m_checker->check(specs);
}

void AppCenterWindow::showTab(int index)
{
    for (int i = 0; i < static_cast<int>(m_tabs.size()); ++i) {
        if (m_tabs[i])
            m_tabs[i]->setVisible(i == index);
    }
}

void AppCenterWindow::showHeaderMenu(View* anchor)
{
    auto* btn = dynamic_cast<HeaderButton*>(anchor);
    if (!m_headerMenu) {
        m_headerMenu = std::make_unique<Menu>();
        m_headerMenu->addItem(tr("Repositories & Mirrors…"), [this] { showRepositories(); });
        m_headerMenu->addItem(tr("Sync Package Databases"), [this] { syncDatabases(); });
        m_headerMenu->addSeparator();
        m_headerMenu->addItem(tr("About App Center"), [this] { showAbout(); });
    }
    if (btn)
        btn->setChecked(true);
    m_headerMenu->onClosed = [btn] {
        if (btn)
            btn->setChecked(false);
    };
    if (anchor)
        m_headerMenu->popupFor(anchor, 4);
    else
        m_headerMenu->popup(m_window.get(), {m_window->contentView()->geometry().width - 40.0, kHeaderHeight});
}

void AppCenterWindow::showRepositories(int initialSection, bool autoBenchmark)
{
    if (!m_reposDialog || !m_reposDialog->isOpen()) {
        m_reposDialog = std::make_unique<ReposDialog>(
            *m_window,
            [this](std::string title, std::vector<std::string> args, std::function<void(bool)> done) {
                Window* hostWin = (m_reposDialog && m_reposDialog->isOpen())
                    ? m_reposDialog->window()
                    : m_window.get();
                m_syncDialog = std::make_unique<InstallDialog>(*hostWin, std::move(title));
                m_syncDialog->run(backend::helperPath("run-install.sh"), args, nullptr,
                                  [done = std::move(done)](bool ok) {
                                      if (done)
                                          done(ok);
                                  });
            });
        m_reposDialog->onRepositoriesChanged = [this] {
            refreshCurated();
            if (auto* upd = dynamic_cast<UpdatesTab*>(m_tabs[1]))
                upd->check();
        };
    }
    m_reposDialog->openSection(initialSection, autoBenchmark);
    m_reposDialog->show();
}

void AppCenterWindow::syncDatabases()
{
    m_syncDialog = std::make_unique<InstallDialog>(*m_window, tr("Sync Package Databases"));
    m_syncDialog->run(backend::helperPath("run-install.sh"), {"repo-sync"}, nullptr,
                      [this](bool ok) {
                          if (ok) {
                              refreshCurated();
                              if (auto* upd = dynamic_cast<UpdatesTab*>(m_tabs[1]))
                                  upd->check();
                          }
                      });
}

void AppCenterWindow::showAbout()
{
    if (!m_about) {
        m_about = std::make_unique<AboutDialog>(m_window.get());
        m_about->setName(tr("App Center"));
        m_about->setDescription(backend::aboutDescription());
        m_about->setIconSource("cutefish-appcenter");
        m_about->setLink("https://github.com/mmlo/cutefish-appcenter");
    }
    m_about->show();
}

} // namespace appcenter
