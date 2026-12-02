# Cutefish App Center (Arch Linux)

Standalone native App Center built with `CutefishToolkit` (C++20 / Wayland) for **Cutefish OS — Arch Linux Edition**.

## Features

- **Curated Catalog (Cache-First Remote Sync):** Instant offline load with background sync from `mmlo/cutefish-arch/catalog/apps.json`.
- **Unified Package Management:** Arch Linux official repositories (`pacman`), AUR (`rpc/v5` search + automatic IPv6/git fallback on HTTP 429), global npm CLIs, Android apps (Waydroid), and Windows apps (Wine 11 WoW64).
- **Updates Tab:** Checks Arch, AUR, npm, Android, and Windows updates in one place with single-app or full system update.
- **Installed Tab:** Dynamic conditional filters (`All` · `Android` · `Windows` · `Packages`) covering catalog apps, double-clicked `.apk` files, Aurora/F-Droid installs, and Wine `.exe`/`.msi` programs.
- **Native `.apk` Installer Mode:** `cutefish-appcenter --install-apk <file.apk>` installs local APKs with native Cutefish progress UI and self-healing Waydroid launchers.
- **Performance & Security:**
  - Single-shot `<40 ms` installed-state checker (no per-app shell/Node.js fan-out)
  - Cached locale detection & 80 ms throttled log rendering
  - `nlohmann/json` catalog parsing
  - Hardened privilege boundary (`pacman-wrapper.sh` only)

## Build

```bash
cmake -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr
cmake --build build -j$(nproc)
sudo cmake --install build
```

---

<sub>Maintained by [`@mmlo`](https://github.com/mmlo) for [Cutefish OS (Arch Linux)](https://github.com/mmlo/cutefish-arch).</sub>
