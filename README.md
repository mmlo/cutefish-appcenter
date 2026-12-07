# Cutefish App Center (Arch Linux & Debian)

Standalone native App Center built with `CutefishToolkit` (C++20 / Wayland) for **Cutefish OS** (**Arch Linux Edition** and **Debian 13 Trixie Edition**).

<p align="center">
  <img src="docs/screenshots/appcenter-apps.png" alt="Cutefish App Center — Unified Apps Catalog & One-Click Open" width="820">
</p>

## Unified 7-Tab Experience

| Distro | Tabs | Native Repo | Community Repo | Portable Apps | macOS |
|---|---|---|---|---|---|
| **Arch Linux** | `Apps` · `Updates` · `Installed` · `Pacman` · `AUR` · `AppImage` · `macOS` | `pacman` | `AUR` (`rpc/v5` + git fallback) | `AppImageHub` + `.AppImage` | Cutefish Reef (`reef`) |
| **Debian (Trixie)** | `Apps` · `Updates` · `Installed` · `APT` · `Flatpak` · `AppImage` · `macOS` | `APT` / `.deb` | `Flatpak` (`Flathub` 1-click setup) | `AppImageHub` + `.AppImage` | Cutefish Reef (`cutefish-reef`) |

## Features

- **Unified Multi-Distro Catalog (Cache-First Remote Sync):** Instant offline load and background sync from a single [catalog/apps.json](catalog/apps.json) schema (`targets.arch` / `targets.debian`), with one-click **Open** button beside **Uninstall** for installed apps.
- **Cross-Platform Ecosystem:** Native packages (`pacman`/`AUR` or `APT`/`Flatpak`), portable `.AppImage` integration (`~/Applications/`, `.desktop`/icon extraction, automatic `APPIMAGE_EXTRACT_AND_RUN=1` fallback when `libfuse.so.2` is absent on FUSE3 systems), Android apps via Waydroid (`--install-apk`), Windows apps via Wine, and macOS `.app` bundles via Cutefish Reef.
- **Updates & Installed Tabs:** Unified update checker and conditional filter pills (`Flatpak`, `AppImage`, `Android`, `Windows`, `macOS`, `Packages`).
- **Repositories & Fastest Mirror Manager (`≡` menu):**
  - Toggle official components (`contrib`, `non-free`, `non-free-firmware`, `trixie-backports` on Debian; `multilib` on Arch Linux) while locking protected base repositories.
  - Manage third-party repositories (`.sources`/`.list` on Debian, `pacman.conf` sections on Arch) and Flatpak remotes with **automatic backup & rollback** if verification (`apt-get update -o APT::Update::Error-Mode=any` / `pacman -Sy`) fails.
  - Live **Fastest Mirror Benchmark** testing nearby mirrors against your connection for latency and throughput, applying the fastest Debian mirror (leaving `debian-security` intact) or Top 5 Arch HTTPS mirrors in one click.
- **Hardened Privilege Boundaries:**
  - Arch Linux: `/usr/local/lib/cutefish-extras/pacman-wrapper.sh`
  - Debian: `/usr/libexec/cutefish-appcenter/apt-wrapper.sh` backed by Polkit (`org.cutefish.appcenter.policy`).

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <strong>Curated Apps & One-Click Open</strong><br>
      <sub>Unified catalog across Arch & Debian with <b>Open</b> beside <b>Uninstall</b></sub><br><br>
      <img src="docs/screenshots/appcenter-apps.png" alt="Apps Catalog">
    </td>
    <td align="center" width="50%">
      <strong>Unified System Updates</strong><br>
      <sub>Native, AUR/Flatpak, npm, AppImage, Android, Windows & macOS updates</sub><br><br>
      <img src="docs/screenshots/appcenter-updates.png" alt="Updates Tab">
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Installed Manager</strong><br>
      <sub>Dynamic runtime filters with instant <b>Open</b> & <b>Uninstall</b></sub><br><br>
      <img src="docs/screenshots/appcenter-installed.png" alt="Installed Tab">
    </td>
    <td align="center" width="50%">
      <strong>Official Repositories (Pacman / APT)</strong><br>
      <sub>Featured AppStream desktop apps & full repository search</sub><br><br>
      <img src="docs/screenshots/appcenter-pacman.png" alt="Official Packages Tab">
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>Community Software (AUR / Flathub)</strong><br>
      <sub>90,000+ AUR packages or sandboxed Flathub apps with live votes</sub><br><br>
      <img src="docs/screenshots/appcenter-aur.png" alt="Community Packages Tab">
    </td>
    <td align="center" width="50%">
      <strong>Portable Apps (AppImageHub)</strong><br>
      <sub>1,200+ AppImages with desktop integration & automatic FUSE3 fallback</sub><br><br>
      <img src="docs/screenshots/appcenter-appimage.png" alt="AppImage Tab">
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <strong>macOS Apps via Cutefish Reef</strong><br>
      <sub>Verified Reef & 3,900+ Homebrew Cask apps natively on Linux</sub><br><br>
      <img src="docs/screenshots/appcenter-macos.png" alt="macOS Reef Tab">
    </td>
    <td align="center" width="50%">
      <strong>Repositories Manager (<code>≡</code> Menu)</strong><br>
      <sub>Official components, third-party sources & Flatpak remotes with auto-rollback</sub><br><br>
      <img src="docs/screenshots/appcenter-repos.png" alt="Repositories Manager">
    </td>
  </tr>
</table>

<p align="center">
  <strong>Built-in Fastest Mirror Benchmark</strong><br>
  <sub>Live latency & throughput test ranking regional mirrors for Arch Linux & Debian</sub><br><br>
  <img src="docs/screenshots/appcenter-mirrors.png" alt="Fastest Mirror Benchmark" width="760">
</p>

## Build

### CMake (Arch Linux or Debian)

```bash
# Auto-detects distro backend (or pass -DAPPCENTER_BACKEND=arch|debian)
cmake -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build -j$(nproc)
sudo cmake --install build
```

### Debian Package (`.deb`)

```bash
dpkg-buildpackage -us -uc -b
```

### Arch Linux Package (`.pkg.tar.zst`)

```bash
cp arch/PKGBUILD /tmp/cutefish-pkg/ && cd /tmp/cutefish-pkg
makepkg -si
```

### Pre-built Releases

Download `cutefish-appcenter_1.2.0-1_amd64.deb` (Debian 13 Trixie) or `cutefish-appcenter-1.2.0-1-x86_64.pkg.tar.zst` (Arch Linux) from the [Releases](https://github.com/mmlo/cutefish-appcenter/releases) page:

```bash
# Debian (Cutefish OS 1.0 / Trixie)
sudo apt install ./cutefish-appcenter_1.2.0-1_amd64.deb

# Arch Linux (Cutefish OS Arch)
sudo pacman -U cutefish-appcenter-1.2.0-1-x86_64.pkg.tar.zst
```

---

<sub>Maintained by [`@mmlo`](https://github.com/mmlo) for [Cutefish OS (Arch Linux)](https://github.com/mmlo/cutefish-arch) and Cutefish OS (Debian).</sub>
