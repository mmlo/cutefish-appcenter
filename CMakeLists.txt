# SPDX-License-Identifier: BSD-3-Clause

cmake_minimum_required(VERSION 3.16)

project(cutefish-appcenter VERSION 1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(GNUInstallDirs)

find_package(CutefishToolkit REQUIRED)
find_package(nlohmann_json REQUIRED)

add_library(appcenter-core STATIC
    src/packages.cpp
)
target_include_directories(appcenter-core PUBLIC src)

add_library(appcenter-ui STATIC
    src/widgets/card.cpp
    src/widgets/colors.cpp
    src/widgets/formdialog.cpp
    src/widgets/listrow.cpp
    src/widgets/metrics.cpp
    src/widgets/searchfield.cpp
    src/widgets/sections.cpp
    src/widgets/standardbutton.cpp
    src/window.cpp
)
target_include_directories(appcenter-ui PUBLIC src)
target_link_libraries(appcenter-ui PUBLIC appcenter-core Cutefish::Toolkit Cutefish::ToolkitBase nlohmann_json::nlohmann_json)

add_executable(${PROJECT_NAME} src/main.cpp)
target_link_libraries(${PROJECT_NAME} PRIVATE appcenter-ui)

install(TARGETS ${PROJECT_NAME} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

cutefish_add_translations(cutefish-appcenter SOURCES src DESKTOP_FILES cutefish-appcenter.desktop)
install(FILES ${CMAKE_CURRENT_BINARY_DIR}/cutefish-appcenter.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES icons/cutefish-appcenter.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
install(FILES icons/cutefish-appcenter.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/Cutefish/apps/scalable)

install(FILES catalog/apps.json DESTINATION ${CMAKE_INSTALL_DATADIR}/cutefish-appcenter/catalog)
install(DIRECTORY catalog/icons DESTINATION ${CMAKE_INSTALL_DATADIR}/cutefish-appcenter)
install(PROGRAMS
    scripts/pacman-wrapper.sh
    scripts/run-install.sh
    scripts/waydroid-helper.sh
    scripts/wine-helper.sh
    scripts/reef-helper.sh
    scripts/appmeta-helper.py
    scripts/apk-open.sh
    scripts/exe-open.sh
    DESTINATION /usr/local/lib/cutefish-extras
)
