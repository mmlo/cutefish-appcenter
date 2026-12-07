#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
"""Detached application launcher for Cutefish App Center (Arch Linux & Debian)."""

import configparser
import glob
import json
import os
import re
import shlex
import shutil
import subprocess
import sys

EXTRAS = os.path.dirname(os.path.abspath(__file__))

DESKTOP_DIRS = [
    os.path.expanduser("~/.local/share/applications"),
    "/usr/local/share/applications",
    "/usr/share/applications",
    os.path.expanduser("~/.local/share/flatpak/exports/share/applications"),
    "/var/lib/flatpak/exports/share/applications",
]

STRIP_SUFFIXES = (
    "-bin", "-git", "-hg", "-svn", "-bzr", "-stable", "-desktop",
    "-fresh", "-still", "-esr", "-appimage",
)

PKG_DESKTOP_ALIASES = {
    "visual-studio-code-bin": ["code", "code-url-handler"],
    "code": ["code"],
    "google-chrome": ["google-chrome"],
    "google-chrome-stable": ["google-chrome"],
    "brave-bin": ["brave-browser", "brave"],
    "microsoft-edge-stable-bin": ["microsoft-edge"],
    "microsoft-edge-stable": ["microsoft-edge"],
    "vivaldi-stable": ["vivaldi-stable", "vivaldi"],
    "obs-studio": ["com.obsproject.Studio", "obs"],
    "telegram-desktop": ["org.telegram.desktop", "telegramdesktop", "telegram"],
    "libreoffice": ["libreoffice-startcenter", "libreoffice-writer"],
    "libreoffice-fresh": ["libreoffice-startcenter", "libreoffice-writer"],
    "xournalpp": ["com.github.xournalpp.xournalpp", "xournalpp"],
    "rnote": ["com.github.flxzt.rnote", "rnote"],
    "1password": ["1password"],
    "localsend-bin": ["localsend_app", "localsend"],
    "localsend": ["localsend_app", "localsend"],
    "obsidian": ["obsidian"],
    "discord": ["discord"],
    "gimp": ["gimp"],
    "vlc": ["vlc"],
    "steam": ["steam"],
    "firefox-esr": ["firefox-esr", "firefox"],
}


def spawn_detached(argv: list[str], env: dict[str, str] | None = None, cwd: str | None = None) -> bool:
    if not argv:
        return False
    try:
        subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            env=env,
            cwd=cwd,
            close_fds=True,
        )
        return True
    except OSError:
        return False


def find_terminal() -> str | None:
    for cand in ("cutefish-terminal", "ghostty", "konsole", "xfce4-terminal", "xterm", "x-terminal-emulator"):
        path = shutil.which(cand)
        if path:
            return path
    return None


def launch_in_terminal(cmd: str) -> bool:
    term = find_terminal()
    if not term:
        return False
    script = f"{cmd}; rc=$?; echo; echo \"[Exited with status $rc]\"; read -rp \"Press Enter to close...\" _"
    if os.path.basename(term) in ("ghostty", "cutefish-terminal", "xterm", "x-terminal-emulator", "konsole", "xfce4-terminal"):
        return spawn_detached([term, "-e", "bash", "-lc", script])
    return spawn_detached([term, "-e", "bash", "-lc", script])


def parse_desktop_file(path: str) -> dict | None:
    cp = configparser.ConfigParser(interpolation=None)
    cp.optionxform = str
    try:
        cp.read(path, encoding="utf-8")
    except Exception:
        return None
    if not cp.has_section("Desktop Entry"):
        return None
    sec = cp["Desktop Entry"]
    if sec.get("Hidden", "").lower() == "true":
        return None
    no_display = sec.get("NoDisplay", "").lower() == "true"
    exec_line = sec.get("Exec", "").strip()
    if not exec_line:
        return None
    return {
        "path": path,
        "base": os.path.basename(path),
        "no_display": no_display,
        "type": sec.get("Type", "Application"),
        "name": sec.get("Name", ""),
        "exec": exec_line,
        "try_exec": sec.get("TryExec", "").strip(),
        "workdir": sec.get("Path", "").strip() or None,
        "terminal": sec.get("Terminal", "").lower() == "true",
        "wmclass": sec.get("StartupWMClass", "").strip(),
    }


def run_desktop_entry(info: dict) -> bool:
    raw_exec = info["exec"]
    try:
        tokens = shlex.split(raw_exec)
    except ValueError:
        tokens = raw_exec.split()
    cleaned: list[str] = []
    for tok in tokens:
        if tok in ("%f", "%F", "%u", "%U", "%d", "%D", "%n", "%N", "%i", "%c", "%k", "%v", "%m"):
            continue
        tok = re.sub(r"%[fFuUdDnNickvm]", "", tok).replace("%%", "%")
        if tok:
            cleaned.append(tok)
    if not cleaned:
        return False

    if info.get("terminal"):
        return launch_in_terminal(" ".join(shlex.quote(t) for t in cleaned))
    cwd = info.get("workdir")
    if cwd and not os.path.isdir(cwd):
        cwd = None
    return spawn_detached(cleaned, cwd=cwd)


def find_desktop_by_name(desktop_name: str) -> dict | None:
    for d in DESKTOP_DIRS:
        p = os.path.join(d, desktop_name)
        if os.path.isfile(p):
            parsed = parse_desktop_file(p)
            if parsed:
                return parsed
    return None


def norm_candidates(pkg_id: str) -> list[str]:
    low = pkg_id.lower().strip()
    cands = [low]
    for alias in PKG_DESKTOP_ALIASES.get(low, []):
        if alias not in cands:
            cands.append(alias)
    stripped = low
    changed = True
    while changed:
        changed = False
        for suf in STRIP_SUFFIXES:
            if stripped.endswith(suf) and len(stripped) > len(suf):
                stripped = stripped[:-len(suf)]
                if stripped not in cands:
                    cands.append(stripped)
                changed = True
    return cands


def package_owned_desktops(pkg_id: str) -> list[dict]:
    files: list[str] = []
    if shutil.which("pacman"):
        p = subprocess.run(["pacman", "-Qlq", pkg_id], capture_output=True, text=True)
        if p.returncode == 0:
            files = p.stdout.splitlines()
    elif shutil.which("dpkg-query"):
        p = subprocess.run(["dpkg-query", "-L", pkg_id], capture_output=True, text=True)
        if p.returncode == 0:
            files = p.stdout.splitlines()

    desktops: list[dict] = []
    for f in files:
        if f.endswith(".desktop") and "/applications/" in f and os.path.isfile(f):
            parsed = parse_desktop_file(f)
            if parsed:
                desktops.append(parsed)

    if not desktops:
        return []
    visible = [d for d in desktops if not d["no_display"] and "url-handler" not in d["base"].lower()]
    pool = visible or desktops
    cands = norm_candidates(pkg_id)

    def score(d: dict) -> tuple[int, int]:
        stem = d["base"][:-8].lower()
        for idx, c in enumerate(cands):
            if stem == c:
                return (0, idx)
            if c in stem:
                return (1, idx)
        return (2, len(stem))

    pool.sort(key=score)
    return pool


def scan_desktops_for_package(pkg_id: str) -> dict | None:
    cands = norm_candidates(pkg_id)
    best: tuple[int, dict] | None = None
    for d in DESKTOP_DIRS:
        if not os.path.isdir(d):
            continue
        for p in sorted(glob.glob(os.path.join(d, "*.desktop"))):
            parsed = parse_desktop_file(p)
            if not parsed or parsed["no_display"]:
                continue
            stem = parsed["base"][:-8].lower()
            if "url-handler" in stem:
                continue
            exec_bin = os.path.basename(shlex.split(parsed["exec"])[0]).lower() if parsed["exec"] else ""
            wm = parsed["wmclass"].lower()
            name = parsed["name"].lower()

            s = None
            for idx, c in enumerate(cands):
                if stem == c or stem.endswith("." + c):
                    s = idx
                    break
                if exec_bin == c or wm == c:
                    s = 20 + idx
                    break
                if name == c:
                    s = 40 + idx
                    break
                if len(c) >= 4 and (c in stem or c == exec_bin):
                    s = 60 + idx
                    break
            if s is not None and (best is None or s < best[0]):
                best = (s, parsed)
    return best[1] if best else None


def has_fuse2() -> bool:
    p = subprocess.run(["ldconfig", "-p"], capture_output=True, text=True)
    if p.returncode == 0 and "libfuse.so.2" in p.stdout:
        return True
    for cand in (
        "/lib/x86_64-linux-gnu/libfuse.so.2",
        "/usr/lib/x86_64-linux-gnu/libfuse.so.2",
        "/usr/lib/libfuse.so.2",
        "/lib/libfuse.so.2",
    ):
        if os.path.exists(cand):
            return True
    return False


def launch_appimage(pkg_id: str) -> bool:
    sf = os.path.expanduser("~/.local/share/cutefish-appimage/installed.json")
    env = dict(os.environ)
    if not has_fuse2():
        env["APPIMAGE_EXTRACT_AND_RUN"] = "1"

    if os.path.isfile(sf):
        try:
            data = json.load(open(sf, encoding="utf-8"))
            info = data.get(pkg_id) or {}
            desk = info.get("desktop", "")
            if desk and os.path.isfile(desk):
                parsed = parse_desktop_file(desk)
                if parsed:
                    return run_desktop_entry(parsed)
            fpath = info.get("file", "")
            if fpath and os.path.isfile(fpath):
                os.chmod(fpath, 0o755)
                return spawn_detached([fpath], env=env)
        except Exception:
            pass

    for p in glob.glob(os.path.expanduser("~/Applications/*.AppImage")):
        if pkg_id.lower() in os.path.basename(p).lower():
            os.chmod(p, 0o755)
            return spawn_detached([p], env=env)
    return False


def launch_windows(pkg_id: str) -> bool:
    if pkg_id.startswith("win:"):
        rel = pkg_id[4:]
        p = os.path.expanduser(f"~/.local/share/applications/wine/Programs/{rel}.desktop")
        if os.path.isfile(p):
            parsed = parse_desktop_file(p)
            if parsed:
                return run_desktop_entry(parsed)

    desk = os.path.expanduser(f"~/.local/share/applications/cutefish-win-{pkg_id}.desktop")
    if os.path.isfile(desk):
        parsed = parse_desktop_file(desk)
        if parsed:
            return run_desktop_entry(parsed)

    sf = os.path.expanduser("~/.local/share/cutefish-windows/installed.json")
    prefix = os.path.expanduser("~/.local/share/cutefish-windows/prefix")
    if os.path.isfile(sf):
        try:
            info = json.load(open(sf, encoding="utf-8")).get(pkg_id) or {}
            rel_exe = info.get("exe", "")
            full_exe = os.path.join(prefix, "drive_c", rel_exe)
            if rel_exe and os.path.isfile(full_exe):
                env = dict(os.environ)
                env["WINEPREFIX"] = prefix
                env["WINEDEBUG"] = "-all"
                return spawn_detached(["wine", full_exe], env=env)
        except Exception:
            pass
    return False


def launch_macos(pkg_id: str) -> bool:
    reef_bin = "/usr/bin/reef"
    if not os.path.exists(reef_bin):
        return False
    apps_dir = "/Applications"
    app_name = ""
    if pkg_id.startswith("app:"):
        app_name = pkg_id[4:]
    else:
        sf = os.path.expanduser("~/.local/share/cutefish-reef/installed.json")
        if os.path.isfile(sf):
            try:
                info = json.load(open(sf, encoding="utf-8")).get(pkg_id) or {}
                apps = info.get("apps") or []
                if apps:
                    app_name = apps[0]
            except Exception:
                pass
    if app_name:
        target = os.path.join(apps_dir, app_name)
        if os.path.isdir(target):
            return spawn_detached([reef_bin, target])

    if os.path.isdir(apps_dir):
        pl = pkg_id.lower().replace("-", " ")
        for entry in sorted(os.listdir(apps_dir)):
            if entry.endswith(".app"):
                stem = entry[:-4].lower()
                if stem == pkg_id.lower() or stem == pl or pkg_id.lower() in stem:
                    return spawn_detached([reef_bin, os.path.join(apps_dir, entry)])
    return False


def main() -> int:
    source = (sys.argv[1] if len(sys.argv) > 1 else "").strip().lower()
    pkg_id = (sys.argv[2] if len(sys.argv) > 2 else "").strip()
    hint = (sys.argv[3] if len(sys.argv) > 3 else "").strip()

    if hint.startswith("terminal:"):
        return 0 if launch_in_terminal(hint[len("terminal:"):]) else 1
    if hint.startswith("cmd:"):
        return 0 if spawn_detached(shlex.split(hint[len("cmd:"):])) else 1
    if hint.startswith("desktop:"):
        info = find_desktop_by_name(hint[len("desktop:"):])
        if info and run_desktop_entry(info):
            return 0

    if source == "android":
        return 0 if spawn_detached([os.path.join(EXTRAS, "waydroid-helper.sh"), "launch", pkg_id]) else 1
    if source == "flatpak":
        return 0 if spawn_detached(["flatpak", "run", pkg_id]) else 1
    if source == "appimage":
        return 0 if launch_appimage(pkg_id) else 1
    if source == "windows":
        return 0 if launch_windows(pkg_id) else 1
    if source == "macos":
        return 0 if launch_macos(pkg_id) else 1

    # Native Linux package / curated app
    if pkg_id:
        owned = package_owned_desktops(pkg_id)
        for info in owned:
            if run_desktop_entry(info):
                return 0
        matched = scan_desktops_for_package(pkg_id)
        if matched and run_desktop_entry(matched):
            return 0
        for cand in norm_candidates(pkg_id):
            exe = shutil.which(cand)
            if exe and spawn_detached([exe]):
                return 0

    sys.stderr.write(f"Could not find launcher for {source}:{pkg_id}\n")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
