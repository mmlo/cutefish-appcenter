// SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
// SPDX-License-Identifier: BSD-3-Clause

#include <cstdio>
#include <cstdlib>
#include <string>

#include "backend.h"
#include "base/dbus.h"
#include "base/i18n.h"
#include "ui/application.h"
#include "window.h"

using namespace cutefish;

static constexpr const char* kService = "org.cutefish.AppCenter";
static constexpr const char* kPath = "/AppCenter";

static void printHelp(const char* program)
{
    printf("Usage: %s [options]\n"
           "Cutefish App Center (%s Edition)\n"
           "\n"
           "Options:\n"
           "  -h, --help                       Display this help\n"
           "  --tab <name>                     Open tab (apps|updates|installed|pacman|apt|aur|flatpak|appimage|macos)\n"
           "  --repos                          Open Repositories & Mirrors manager\n"
           "  --mirrors                        Open Fastest Mirror benchmark\n"
           "  --install-apk <file.apk>         Install an Android APK via Waydroid\n"
           "  --install-appimage <file>        Install and integrate a portable AppImage\n",
           program, appcenter::backend::isDebian() ? "Debian" : "Arch Linux");
}

int main(int argc, char** argv)
{
    std::string tab;
    std::string apkPath;
    std::string appImagePath;

    for (int i = 1; i < argc; ++i) {
        const std::string arg = argv[i];
        auto value = [&](const std::string& flag, std::string& out) {
            if (arg == flag) {
                if (i + 1 >= argc) {
                    fprintf(stderr, "Missing value after '%s'.\n", arg.c_str());
                    exit(1);
                }
                out = argv[++i];
                return true;
            }
            if (arg.starts_with(flag + "=")) {
                out = arg.substr(flag.size() + 1);
                return true;
            }
            return false;
        };
        if (arg == "-h" || arg == "--help") {
            printHelp(argv[0]);
            return 0;
        } else if (arg == "--repos") {
            tab = "repos";
        } else if (arg == "--mirrors") {
            tab = "mirrors";
        } else if (value("--tab", tab)
                   || value("--install-apk", apkPath)
                   || value("--install-appimage", appImagePath)) {
        } else {
            fprintf(stderr, "Unknown option '%s'.\n", arg.c_str());
            return 1;
        }
    }

    ui::Application application(argc, argv);
    application.setApplicationId("cutefish-appcenter");
    i18n::setDomain("cutefish-appcenter");

    base::dbus::Connection* bus = application.sessionBus();
    if (bus && !bus->requestName(kService)) {
        base::dbus::Proxy existing(bus, kService, kPath, kService);
        const std::string token = application.takeActivationToken();
        if (!apkPath.empty())
            existing.call("installApk", apkPath, token);
        else if (!appImagePath.empty())
            existing.call("installAppImage", appImagePath, token);
        else
            existing.call("switchToTab", tab, token);
        return 0;
    }

    appcenter::AppCenterWindow window;
    base::dbus::Object object(bus, kPath, kService);
    object.addMethod("switchToTab", [&window](const std::string& name, const std::string& token) {
        window.switchToTab(name, token);
    });
    object.addMethod("installApk", [&window](const std::string& path, const std::string& token) {
        window.installLocalApk(path, token);
    });
    object.addMethod("installAppImage", [&window](const std::string& path, const std::string& token) {
        window.installLocalAppImage(path, token);
    });
    if (bus)
        object.publish();

    window.show();
    if (!apkPath.empty())
        window.installLocalApk(apkPath);
    else if (!appImagePath.empty())
        window.installLocalAppImage(appImagePath);
    else if (!tab.empty())
        window.switchToTab(tab);

    return application.run();
}
