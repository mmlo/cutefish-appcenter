# SPDX-License-Identifier: BSD-3-Clause

cmake_minimum_required(VERSION 3.16)

project(cutefish-appcenter VERSION 1.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(GNUInstallDirs)

set(APPCENTER_BACKEND "auto" CACHE STRING "Target distro backend (auto, arch, debian)")
set_property(CACHE APPCENTER_BACKEND PROPERTY STRINGS auto arch debian)

if(APPCENTER_BACKEND STREQUAL "auto")
    if(EXISTS "/etc/debian_version" AND NOT EXISTS "/usr/bin/pacman")
        set(_APPCENTER_RESOLVED_BACKEND "debian")
    else()
        set(_APPCENTER_RESOLVED_BACKEND "arch")
    endif()
else()
    set(_APPCENTER_RESOLVED_BACKEND "${APPCENTER_BACKEND}")
endif()

if(_APPCENTER_RESOLVED_BACKEND STREQUAL "debian")
    set(APPCENTER_EXTRAS_DIR "/usr/libexec/cutefish-appcenter" CACHE PATH "Helper scripts directory")
    set(_APPCENTER_INSTALL_EXTRAS_DIR "libexec/cutefish-appcenter")
else()
    set(APPCENTER_EXTRAS_DIR "/usr/local/lib/cutefish-extras" CACHE PATH "Helper scripts directory")
    set(_APPCENTER_INSTALL_EXTRAS_DIR "${APPCENTER_EXTRAS_DIR}")
endif()

message(STATUS "Cutefish App Center backend: ${_APPCENTER_RESOLVED_BACKEND} (extras dir: ${APPCENTER_EXTRAS_DIR})")

find_package(CutefishToolkit REQUIRED)
find_package(nlohmann_json REQUIRED)

add_library(appcenter-core STATIC
    src/backend.cpp
    src/packages.cpp
)
target_include_directories(appcenter-core PUBLIC src)
target_link_libraries(appcenter-core PUBLIC Cutefish::ToolkitBase)
target_compile_definitions(appcenter-core PUBLIC
    APPCENTER_EXTRAS_DIR="${APPCENTER_EXTRAS_DIR}"
)
if(_APPCENTER_RESOLVED_BACKEND STREQUAL "debian")
    target_compile_definitions(appcenter-core PUBLIC APPCENTER_BACKEND_DEBIAN=1)
else()
    target_compile_definitions(appcenter-core PUBLIC APPCENTER_BACKEND_ARCH=1)
endif()

add_library(appcenter-ui STATIC
    src/widgets/card.cpp
    src/widgets/colors.cpp
    src/widgets/formdialog.cpp
    src/widgets/listrow.cpp
    src/widgets/metrics.cpp
    src/widgets/searchfield.cpp
    src/widgets/sections.cpp
    src/widgets/standardbutton.cpp
    src/repos_dialog.cpp
    src/window.cpp
)
target_include_directories(appcenter-ui PUBLIC src)
target_link_libraries(appcenter-ui PUBLIC appcenter-core Cutefish::Toolkit Cutefish::ToolkitBase nlohmann_json::nlohmann_json)

add_executable(${PROJECT_NAME} src/main.cpp)
target_link_libraries(${PROJECT_NAME} PRIVATE appcenter-ui)

install(TARGETS ${PROJECT_NAME} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

cutefish_add_translations(cutefish-appcenter SOURCES src DESKTOP_FILES cutefish-appcenter.desktop)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/cutefish-appcenter.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES cutefish-appimage-installer.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES icons/cutefish-appcenter.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
install(FILES icons/cutefish-appcenter.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/Cutefish/apps/scalable)

install(FILES
    catalog/apps.json
    DESTINATION ${CMAKE_INSTALL_DATADIR}/cutefish-appcenter/catalog
)
install(DIRECTORY catalog/icons DESTINATION ${CMAKE_INSTALL_DATADIR}/cutefish-appcenter)

install(PROGRAMS
    scripts/common/waydroid-helper.sh
    scripts/common/wine-helper.sh
    scripts/common/reef-helper.sh
    scripts/common/appimage-helper.sh
    scripts/common/appimage-open.sh
    scripts/common/appmeta-helper.py
    scripts/common/repo-helper.py
    scripts/common/launch-app.py
    scripts/common/apk-open.sh
    scripts/common/exe-open.sh
    DESTINATION ${_APPCENTER_INSTALL_EXTRAS_DIR}
)

if(_APPCENTER_RESOLVED_BACKEND STREQUAL "debian")
    install(PROGRAMS
        scripts/debian/apt-wrapper.sh
        scripts/debian/run-install.sh
        DESTINATION ${_APPCENTER_INSTALL_EXTRAS_DIR}
    )
    install(FILES polkit/org.cutefish.appcenter.policy
        DESTINATION ${CMAKE_INSTALL_DATADIR}/polkit-1/actions
    )
else()
    install(PROGRAMS
        scripts/arch/pacman-wrapper.sh
        scripts/arch/run-install.sh
        DESTINATION ${_APPCENTER_INSTALL_EXTRAS_DIR}
    )
endif()
