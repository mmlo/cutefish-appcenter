#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Cutefish App Center — Unified metadata, featured highlights, icons & screenshots engine
# Supports Pacman (with Arch AppStream), AUR (rpc/v5), macOS (Reef / Homebrew Cask),
# and Curated catalog apps.

import concurrent.futures
import glob
import gzip
import hashlib
import html
import json
import lzma
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import xml.etree.ElementTree as ET

EXTRAS_DIR = os.path.dirname(os.path.abspath(__file__))
CACHE_DIR = os.path.join(
    os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
    "cutefish", "appcenter"
)
APPSTREAM_CACHE = os.path.join(CACHE_DIR, "appstream-index.json")
DEB_APPSTREAM_CACHE = os.path.join(CACHE_DIR, "deb-appstream-index.json")
AUR_FEATURED_CACHE = os.path.join(CACHE_DIR, "aur-featured.json")
FLATHUB_POPULAR_CACHE = os.path.join(CACHE_DIR, "flathub-popular.json")
APPIMAGEHUB_CACHE = os.path.join(CACHE_DIR, "appimagehub-v1.json")
BREW_ANALYTICS_CACHE = os.path.join(CACHE_DIR, "brew-analytics-30d.json")
ICON_CACHE_DIR = os.path.join(CACHE_DIR, "icons")
SHOT_CACHE_DIR = os.path.join(CACHE_DIR, "screenshots")
SYS_ICON_DIRS = [
    "/usr/share/cutefish-appcenter/icons",
    "/usr/share/cutefish-settings/appcenter/icons",
]
SWCATALOG_XML_DIR = "/usr/share/swcatalog/xml"
SWCATALOG_ICON_DIR = "/usr/share/swcatalog/icons"
REEF_HELPER = os.path.join(EXTRAS_DIR, "reef-helper.sh")

os.makedirs(CACHE_DIR, exist_ok=True)
os.makedirs(ICON_CACHE_DIR, exist_ok=True)
os.makedirs(SHOT_CACHE_DIR, exist_ok=True)

XML_LANG = "{http://www.w3.org/XML/1998/namespace}lang"

# Curated popular GUI Pacman packages (ordered by desktop usefulness & rich AppStream data)
PACMAN_FEATURED = [
    "firefox", "ghostty", "obs-studio", "gimp", "blender", "kdenlive",
    "inkscape", "libreoffice-fresh", "vlc", "audacity", "steam",
    "telegram-desktop", "discord", "krita", "godot", "thunderbird",
    "qbittorrent", "handbrake", "xournalpp", "rnote", "darktable",
    "keepassxc", "zed", "chromium",
]

# Curated pool of popular AUR desktop apps (dynamically sorted by real AUR Popularity + NumVotes!)
AUR_FEATURED_POOL = [
    "visual-studio-code-bin", "google-chrome", "brave-bin", "spotify",
    "1password", "zen-browser-bin", "cursor-bin", "vesktop-bin",
    "localsend-bin", "bottles", "heroic-games-launcher-bin", "postman-bin",
    "anydesk-bin", "zoom", "slack-desktop", "ayugram-desktop-bin",
    "microsoft-edge-stable-bin", "opera", "winboat-bin", "chatgpt-desktop",
    "claude-desktop", "vscodium-bin", "stremio", "onlyoffice-bin",
]

APT_FEATURED = [
    "firefox-esr", "firefox", "chromium", "obs-studio", "gimp", "blender",
    "kdenlive", "inkscape", "libreoffice", "vlc", "audacity",
    "telegram-desktop", "krita", "godot3", "thunderbird", "qbittorrent",
    "handbrake", "xournalpp", "darktable", "keepassxc", "gparted",
    "filezilla", "remmina", "mpv",
]

FLATPAK_FEATURED_FALLBACK = [
    ("com.spotify.Client", "Spotify", "Music streaming service", "https://www.spotify.com"),
    ("com.discordapp.Discord", "Discord", "Voice, video and text communication", "https://discord.com"),
    ("com.valvesoftware.Steam", "Steam", "Manage and play games", "https://store.steampowered.com"),
    ("com.obsproject.Studio", "OBS Studio", "Live streaming and video recording", "https://obsproject.com"),
    ("org.gimp.GIMP", "GIMP", "Create images and edit photographs", "https://www.gimp.org"),
    ("org.blender.Blender", "Blender", "Free and open source 3D creation suite", "https://www.blender.org"),
    ("org.videolan.VLC", "VLC", "Media player for audio and video", "https://www.videolan.org"),
    ("org.mozilla.firefox", "Firefox", "Fast, Private & Safe Web Browser", "https://www.mozilla.org"),
    ("com.brave.Browser", "Brave", "Privacy-focused web browser", "https://brave.com"),
    ("com.visualstudio.code", "Visual Studio Code", "Code editing. Redefined.", "https://code.visualstudio.com"),
    ("org.libreoffice.LibreOffice", "LibreOffice", "Powerful office productivity suite", "https://www.libreoffice.org"),
    ("com.usebottles.bottles", "Bottles", "Run Windows software on Linux with Wine", "https://usebottles.com"),
    ("md.obsidian.Obsidian", "Obsidian", "Markdown knowledge base & notes", "https://obsidian.md"),
    ("org.telegram.desktop", "Telegram", "Fast and secure desktop messaging", "https://desktop.telegram.org"),
    ("com.github.flxzt.rnote", "Rnote", "Sketch and take handwritten notes", "https://rnote.flxzt.net"),
    ("org.kde.kdenlive", "Kdenlive", "Non-linear video editor", "https://kdenlive.org"),
    ("org.inkscape.Inkscape", "Inkscape", "Vector graphics editor", "https://inkscape.org"),
    ("org.localsend.localsend_app", "LocalSend", "Share files to nearby devices", "https://localsend.org"),
]

APPIMAGE_FEATURED = [
    ("obsidian", "Obsidian", "Markdown knowledge base and note-taking app", "https://obsidian.md"),
    ("localsend", "LocalSend", "Share files cleanly over local Wi-Fi (AirDrop alternative)", "https://localsend.org"),
    ("krita", "Krita", "Digital painting and illustration studio", "https://krita.org"),
    ("freecad", "FreeCAD", "Parametric 3D CAD modeler", "https://www.freecad.org"),
    ("shotcut", "Shotcut", "Cross-platform non-linear video editor", "https://shotcut.org"),
    ("audacity", "Audacity", "Multi-track audio editor and recorder", "https://www.audacityteam.org"),
    ("losslesscut", "LosslessCut", "Fast lossless video and audio trimmer", "https://mifi.no/losslesscut"),
    ("beekeeper-studio", "Beekeeper Studio", "Modern SQL editor and database manager", "https://www.beekeeperstudio.io"),
    ("bruno", "Bruno", "Fast, Git-friendly open-source API client", "https://www.usebruno.com"),
    ("logseq", "Logseq", "Privacy-first open-source knowledge graph & outliner", "https://logseq.com"),
    ("appflowy", "AppFlowy", "Open-source Notion alternative workspace", "https://appflowy.io"),
    ("cherry-studio", "Cherry Studio", "Multi-provider desktop AI client", "https://cherry-ai.com"),
    ("nextcloud", "Nextcloud Desktop", "Sync files with your Nextcloud server", "https://nextcloud.com"),
    ("vesktop", "Vesktop", "Custom Discord desktop client with Vencord", "https://github.com/Vencord/Vesktop"),
    ("joplin", "Joplin", "Open-source note-taking and to-do app with sync", "https://joplinapp.org"),
    ("freetube", "FreeTube", "Private YouTube desktop client", "https://freetubeapp.io"),
    ("zen-browser", "Zen Browser", "Privacy-focused, feature-packed Firefox browser", "https://zen-browser.app"),
    ("standardnotes", "Standard Notes", "End-to-end encrypted notes app", "https://standardnotes.com"),
    ("cura", "UltiMaker Cura", "3D printing slicer", "https://ultimaker.com/software/ultimaker-cura"),
    ("superslicer", "SuperSlicer", "G-code generator for 3D printers", "https://github.com/supermerill/SuperSlicer"),
]

# Official Reef tested apps (https://cutefish.org/reef/apps) + verified in Cutefish Arch
REEF_VERIFIED = {
    "ghostty":     ("★ Platinum", 0),
    "netnewswire": ("★ Platinum", 1),
    "keka":        ("★ Gold",     2),
    "iina":        ("★ Gold",     3),
    "hex-fiend":   ("★ Verified", 4),
    "itsycal":     ("★ Silver",   5),
    "sloth":       ("★ Silver",   6),
    "telegram":    ("★ Bronze",   7),
    "omnifocus":   ("★ Bronze",   8),
}

# Known local icon filename aliases (in /usr/share/cutefish-appcenter/icons/)
LOCAL_ICON_MAP = {
    "firefox": "firefox.png",
    "chromium": "chromium.png",
    "google-chrome": "google-chrome.png",
    "brave-bin": "brave.png",
    "opera": "opera.png",
    "microsoft-edge-stable-bin": "microsoft-edge.png",
    "vivaldi": "vivaldi.png",
    "visual-studio-code-bin": "vscode.png",
    "spotify": "spotify.png",
    "1password": "1password.png",
    "telegram-desktop": "telegram.png",
    "telegram": "telegram.png",
    "discord": "discord.png",
    "vlc": "vlc.png",
    "gimp": "gimp.png",
    "obs-studio": "obs-studio.png",
    "libreoffice-fresh": "libreoffice.png",
    "steam": "steam.png",
    "xournalpp": "xournalpp.png",
    "rnote": "rnote.png",
    "localsend-bin": "localsend.png",
    "chatgpt-desktop": "chatgpt.png",
    "chatgpt": "chatgpt.png",
    "claude-desktop": "claude.png",
    "claude": "claude.png",
    "visual-studio-code": "vscode.png",
    "docker": "docker.png",
    "netnewswire": "netnewswire.png",
    "keka": "keka.png",
    "iina": "iina.png",
    "hex-fiend": "hex-fiend.png",
    "itsycal": "itsycal.png",
    "sloth": "sloth.png",
    "omnifocus": "omnifocus.png",
    "zen-browser-bin": "zen-browser.png",
    "zen": "zen-browser.png",
    "vesktop-bin": "vesktop.png",
    "cursor-bin": "cursor.png",
    "cursor": "cursor.png",
    "bottles": "bottles.svg",
    "heroic-games-launcher-bin": "heroic.png",
    "heroic": "heroic.png",
    "firefox-esr": "firefox.png",
    "com.spotify.Client": "spotify.png",
    "com.discordapp.Discord": "discord.png",
    "com.valvesoftware.Steam": "steam.png",
    "com.obsproject.Studio": "obs-studio.png",
    "org.gimp.GIMP": "gimp.png",
    "org.videolan.VLC": "vlc.png",
    "org.mozilla.firefox": "firefox.png",
    "com.brave.Browser": "brave.png",
    "com.opera.Opera": "opera.png",
    "com.visualstudio.code": "vscode.png",
    "code": "vscode.png",
    "org.libreoffice.LibreOffice": "libreoffice.png",
    "libreoffice": "libreoffice.png",
    "com.usebottles.bottles": "bottles.svg",
    "org.telegram.desktop": "telegram.png",
    "com.github.flxzt.rnote": "rnote.png",
    "org.localsend.localsend_app": "localsend.png",
    "localsend": "localsend.png",
    "vesktop": "vesktop.png",
    "zen-browser": "zen-browser.png",
    "cherry-studio": "chatgpt.png",
}


def is_pt(lang):
    return (lang or "").lower().startswith("pt")


def find_local_icon(pkg):
    fname = LOCAL_ICON_MAP.get(pkg)
    if fname:
        for d in [ICON_CACHE_DIR] + SYS_ICON_DIRS:
            p = os.path.join(d, fname)
            if os.path.isfile(p) and os.path.getsize(p) > 0:
                return p
    # Check cached fetched icon by sanitized package name
    safe = re.sub(r"[^a-zA-Z0-9._-]", "_", pkg)
    for ext in ("png", "svg", "jpg", "webp", "ico", "icns"):
        p = os.path.join(ICON_CACHE_DIR, f"meta_{safe}.{ext}")
        if os.path.isfile(p) and os.path.getsize(p) > 0:
            return p
    return ""


def resolve_swcatalog_icon(repo_dir, icon_name):
    if not icon_name:
        return ""
    for size in ("128x128", "64x64", "48x48"):
        p = os.path.join(SWCATALOG_ICON_DIR, repo_dir, size, icon_name)
        if os.path.isfile(p):
            return p
    return ""


def xml_pick_lang(parent, tag, want_pt=False):
    default_val = ""
    pt_val = ""
    for el in parent.findall(tag):
        lang = el.attrib.get(XML_LANG)
        txt = (el.text or "").strip()
        if not txt:
            continue
        if not lang and not default_val:
            default_val = txt
        elif lang in ("pt_BR", "pt") and not pt_val:
            pt_val = txt
    if want_pt and pt_val:
        return pt_val
    return default_val or pt_val


def xml_extract_description(parent):
    desc_en = []
    desc_pt = []
    for desc in parent.findall("description"):
        lang = desc.attrib.get(XML_LANG)
        if lang and lang not in ("pt_BR", "pt"):
            continue
        parts = []
        for child in desc:
            if child.tag == "p":
                t = "".join(child.itertext()).strip()
                if t:
                    parts.append(re.sub(r"\s+", " ", t))
            elif child.tag in ("ul", "ol"):
                for li in child.findall("li"):
                    t = "".join(li.itertext()).strip()
                    if t:
                        parts.append("• " + re.sub(r"\s+", " ", t))
        if not parts:
            t = "".join(desc.itertext()).strip()
            if t:
                parts.append(re.sub(r"\s+", " ", t))
        text = "\n\n".join(parts)
        if not lang and not desc_en:
            desc_en.append(text)
        elif lang in ("pt_BR", "pt") and not desc_pt:
            desc_pt.append(text)
    return (desc_en[0] if desc_en else ""), (desc_pt[0] if desc_pt else "")


def load_appstream():
    xml_files = sorted(glob.glob(os.path.join(SWCATALOG_XML_DIR, "*.xml.gz")))
    if not xml_files:
        return {}
    newest_src = max(os.path.getmtime(p) for p in xml_files)
    if os.path.isfile(APPSTREAM_CACHE) and os.path.getmtime(APPSTREAM_CACHE) >= newest_src:
        try:
            with open(APPSTREAM_CACHE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass

    index = {}
    for xfile in xml_files:
        base = os.path.basename(xfile).replace(".xml.gz", "")
        repo_dir = f"archlinux-arch-{base}"
        try:
            with gzip.open(xfile, "rb") as f:
                root = ET.parse(f).getroot()
        except Exception:
            continue
        for comp in root.findall("component"):
            ctype = comp.attrib.get("type", "")
            if ctype not in ("desktop-application", "desktop", "console-application"):
                continue
            pkg = (comp.findtext("pkgname") or "").strip()
            if not pkg:
                continue
            # Prefer desktop-application over console-application if duplicate
            if pkg in index and index[pkg].get("_t") == "desktop-application" and ctype != "desktop-application":
                continue

            name_en = xml_pick_lang(comp, "name", False) or pkg
            name_pt = xml_pick_lang(comp, "name", True) or name_en
            sum_en = xml_pick_lang(comp, "summary", False)
            sum_pt = xml_pick_lang(comp, "summary", True) or sum_en
            desc_en, desc_pt = xml_extract_description(comp)

            icon_path = ""
            for ic in comp.findall("icon"):
                if ic.attrib.get("type") == "cached" and ic.text:
                    icon_path = resolve_swcatalog_icon(repo_dir, ic.text.strip())
                    if icon_path:
                        break

            shots = []
            for sc in comp.findall("screenshots/screenshot"):
                best = ""
                for img in sc.findall("image"):
                    u = (img.text or "").strip()
                    if not u.startswith(("http://", "https://")):
                        continue
                    if img.attrib.get("type") == "source" or not best:
                        best = u
                if best and best not in shots:
                    shots.append(best)
                if len(shots) >= 4:
                    break

            homepage = ""
            for u in comp.findall("url"):
                if u.attrib.get("type") == "homepage" and u.text:
                    homepage = u.text.strip()
                    break
            lic = (comp.findtext("project_license") or "").strip()

            index[pkg] = {
                "_t": ctype,
                "n": name_en,
                "np": name_pt,
                "s": sum_en,
                "sp": sum_pt,
                "d": desc_en,
                "dp": desc_pt,
                "i": icon_path,
                "u": homepage,
                "l": lic,
                "sc": shots,
            }

    tmp = APPSTREAM_CACHE + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(index, f, separators=(",", ":"))
        os.replace(tmp, APPSTREAM_CACHE)
    except Exception:
        pass
    return index


def get_installed_pacman():
    try:
        out = subprocess.run(["pacman", "-Qq"], capture_output=True, text=True, timeout=5).stdout
        return set(out.split())
    except Exception:
        return set()


def emit_rich(repo, pkg_id, display_name, version, installed, icon_path, desc):
    # Clean tabs/newlines
    def clean(s):
        return str(s or "").replace("\t", " ").replace("\r", " ").replace("\n", " ").strip()
    print(f"RICH\t{clean(repo)}\t{clean(pkg_id)}\t{clean(display_name)}\t{clean(version)}\t{'1' if installed else '0'}\t{clean(icon_path)}\t{clean(desc)}")


def cmd_featured_pacman(lang):
    pt = is_pt(lang)
    appstream = load_appstream()
    installed = get_installed_pacman()

    # Single pacman -Si call for all featured packages (~40ms)
    p = subprocess.run(["pacman", "-Si"] + PACMAN_FEATURED, capture_output=True, text=True, timeout=10)
    info = {}
    cur = {}
    for line in p.stdout.splitlines():
        if not line.strip():
            if cur.get("Name"):
                info[cur["Name"]] = cur
            cur = {}
            continue
        if ":" in line and not line[0].isspace():
            k, v = line.split(":", 1)
            cur[k.strip()] = v.strip()
    if cur.get("Name"):
        info[cur["Name"]] = cur

    for pkg in PACMAN_FEATURED:
        if pkg not in info:
            continue
        pi = info[pkg]
        meta = appstream.get(pkg) or {}
        name = (meta.get("np") if pt else meta.get("n")) or pkg
        desc = (meta.get("sp") if pt else meta.get("s")) or pi.get("Description", "")
        icon = meta.get("i") or find_local_icon(pkg)
        repo = pi.get("Repository") or "extra"
        ver = pi.get("Version") or ""
        emit_rich(repo, pkg, name, ver, pkg in installed, icon, desc)


def cmd_search_pacman(query, lang):
    q = query.strip()
    if len(q) < 2:
        return
    pt = is_pt(lang)
    appstream = load_appstream()
    installed = get_installed_pacman()

    p = subprocess.run(["pacman", "-Ss", q], capture_output=True, text=True, timeout=15)
    lines = p.stdout.splitlines()
    results = []
    i = 0
    ql = q.lower()
    while i < len(lines):
        line = lines[i]
        if not line or line[0].isspace() or "/" not in line:
            i += 1
            continue
        repo, rest = line.split("/", 1)
        parts = rest.split()
        if len(parts) < 2:
            i += 1
            continue
        pkg = parts[0]
        ver = parts[1]
        desc = ""
        if i + 1 < len(lines) and lines[i + 1].startswith((" ", "\t")):
            desc = lines[i + 1].strip()
            i += 2
        else:
            i += 1
        meta = appstream.get(pkg) or {}
        name = (meta.get("np") if pt else meta.get("n")) or pkg
        summary = (meta.get("sp") if pt else meta.get("s")) or desc
        icon = meta.get("i") or find_local_icon(pkg)
        has_as = 0 if meta else 1
        exact = 0 if pkg.lower() == ql else (1 if pkg.lower().startswith(ql) else (2 if ql in pkg.lower() else 3))
        results.append((exact, has_as, pkg.lower(), repo, pkg, name, ver, pkg in installed, icon, summary))

    results.sort(key=lambda r: (r[0], r[1], r[2]))
    for _, _, _, repo, pkg, name, ver, inst, icon, summary in results[:200]:
        display = f"{name} ({pkg})" if name.lower() != pkg.lower() else pkg
        emit_rich(repo, pkg, display, ver, inst, icon, summary)


def fetch_aur_featured_data():
    if os.path.isfile(AUR_FEATURED_CACHE) and (time.time() - os.path.getmtime(AUR_FEATURED_CACHE)) < 21600:
        try:
            with open(AUR_FEATURED_CACHE, "r", encoding="utf-8") as f:
                data = json.load(f)
                if data:
                    return data
        except Exception:
            pass
    qs = "&".join("arg[]=" + urllib.parse.quote(n) for n in AUR_FEATURED_POOL)
    url = f"https://aur.archlinux.org/rpc/v5/info?{qs}"
    p = subprocess.run(["curl", "-fsSL", "--connect-timeout", "8", "--max-time", "20", url],
                       capture_output=True, text=True)
    if p.returncode != 0 or not p.stdout.strip():
        return []
    res = json.loads(p.stdout).get("results") or []
    res.sort(key=lambda r: (-float(r.get("Popularity") or 0), -int(r.get("NumVotes") or 0)))
    try:
        with open(AUR_FEATURED_CACHE + ".tmp", "w", encoding="utf-8") as f:
            json.dump(res, f)
        os.replace(AUR_FEATURED_CACHE + ".tmp", AUR_FEATURED_CACHE)
    except Exception:
        pass
    return res


def cmd_featured_aur(lang):
    pt = is_pt(lang)
    installed = get_installed_pacman()
    appstream = load_appstream()
    items = fetch_aur_featured_data()
    for r in items:
        name = r.get("Name") or ""
        if not name:
            continue
        ver = r.get("Version") or ""
        votes = int(r.get("NumVotes") or 0)
        desc = (r.get("Description") or "").replace("\n", " ").strip()
        icon = find_local_icon(name) or (appstream.get(name.removesuffix("-bin")) or {}).get("i", "")
        vlabel = f"★ {votes} votos" if pt else f"★ {votes} votes"
        emit_rich("aur", name, name, ver, name in installed, icon, f"[{vlabel}] {desc}")


def cmd_search_aur(query, lang):
    q = query.strip()
    if len(q) < 2:
        return
    pt = is_pt(lang)
    url = "https://aur.archlinux.org/rpc/v5/search/" + urllib.parse.quote(q, safe="")
    p = subprocess.run(
        ["curl", "-sS", "--connect-timeout", "6", "--max-time", "15", "-w", "\n%{http_code}", url],
        capture_output=True, text=True
    )
    if p.returncode != 0:
        sys.stderr.write("Could not reach AUR (check your internet connection).\n")
        sys.exit(1)
    body, _, code = p.stdout.rpartition("\n")
    code = code.strip()
    if code == "429":
        sys.stderr.write("AUR rate limit reached (HTTP 429). Please try again shortly.\n")
        sys.exit(1)
    if code != "200":
        sys.stderr.write(f"AUR search failed (HTTP {code}).\n")
        sys.exit(1)

    results = json.loads(body).get("results") or []
    installed = get_installed_pacman()
    appstream = load_appstream()
    ql = q.lower()
    results.sort(key=lambda r: (
        0 if (r.get("Name") or "").lower() == ql else (
            1 if (r.get("Name") or "").lower().startswith(ql) else (
                2 if ql in (r.get("Name") or "").lower() else 3
            )
        ),
        -float(r.get("Popularity") or 0.0),
        -int(r.get("NumVotes") or 0),
        (r.get("Name") or "").lower()
    ))
    for r in results[:200]:
        name = r.get("Name") or ""
        if not name:
            continue
        ver = r.get("Version") or ""
        votes = int(r.get("NumVotes") or 0)
        desc = (r.get("Description") or "").replace("\n", " ").strip()
        icon = find_local_icon(name) or (appstream.get(name.removesuffix("-bin")) or {}).get("i", "")
        vtag = f"[★ {votes}] " if votes > 0 else ""
        emit_rich("aur", name, name, ver, name in installed, icon, f"{vtag}{desc}")


def fetch_brew_analytics_top():
    if os.path.isfile(BREW_ANALYTICS_CACHE) and (time.time() - os.path.getmtime(BREW_ANALYTICS_CACHE)) < 86400:
        try:
            with open(BREW_ANALYTICS_CACHE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    url = "https://formulae.brew.sh/api/analytics/cask-install/30d.json"
    p = subprocess.run(["curl", "-fsSL", "--compressed", "--connect-timeout", "8", "--max-time", "20", url],
                       capture_output=True, text=True)
    if p.returncode != 0 or not p.stdout.strip():
        return []
    try:
        items = json.loads(p.stdout).get("items") or []
        top = [it.get("cask") for it in items[:80] if it.get("cask")]
        with open(BREW_ANALYTICS_CACHE + ".tmp", "w", encoding="utf-8") as f:
            json.dump(top, f)
        os.replace(BREW_ANALYTICS_CACHE + ".tmp", BREW_ANALYTICS_CACHE)
        return top
    except Exception:
        return []


def find_macos_bundle_icon(app_names):
    for a in app_names or []:
        app_path = os.path.join("/Applications", a)
        plist_path = os.path.join(app_path, "Contents", "Info.plist")
        if not os.path.isfile(plist_path):
            continue
        try:
            with open(plist_path, "rb") as f:
                pl = plistlib.load(f)
            ic = pl.get("CFBundleIconFile") or ""
            if ic and not ic.endswith(".icns"):
                ic += ".icns"
            cand = os.path.join(app_path, "Contents", "Resources", ic) if ic else ""
            if cand and os.path.isfile(cand):
                return cand
            for fn in glob.glob(os.path.join(app_path, "Contents", "Resources", "*.icns")):
                return fn
        except Exception:
            pass
    return ""


def cmd_search_macos(query, lang):
    # Ensure compact Homebrew Cask index exists via reef-helper.sh
    compact_idx = os.path.join(CACHE_DIR, "brew-casks-index-v2.json")
    if not os.path.isfile(compact_idx) or (time.time() - os.path.getmtime(compact_idx)) > 86400:
        subprocess.run([REEF_HELPER, "search", "hex-fiend"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not os.path.isfile(compact_idx):
        sys.stderr.write("Could not load Homebrew Cask catalog (check your internet connection).\n")
        sys.exit(1)

    with open(compact_idx, "r", encoding="utf-8") as f:
        casks = json.load(f)

    state_path = os.path.expanduser("~/.local/share/cutefish-macos/installed.json")
    installed_tokens = set()
    if os.path.isfile(state_path):
        try:
            installed_tokens.update(json.load(open(state_path)).keys())
        except Exception:
            pass
    installed_apps = set()
    if os.path.isdir("/Applications"):
        for e in os.listdir("/Applications"):
            if e.endswith(".app"):
                installed_apps.add(e.lower())

    q = query.strip().lower()
    by_tok = {c["t"]: c for c in casks}
    results = []

    if not q:
        seen = set()
        # 1. Official Reef-verified apps first
        for tok, (badge, _) in sorted(REEF_VERIFIED.items(), key=lambda kv: kv[1][1]):
            if tok in by_tok:
                c = dict(by_tok[tok])
                c["_badge"] = badge
                results.append(c)
                seen.add(tok)
        # 2. Top popular Intel/Universal macOS apps from Homebrew 30-day analytics
        # Skip tools that make no sense under Reef (virtualization, mac-only drivers, etc.)
        skip_pop = {"docker", "docker-desktop", "orbstack", "utm", "parallels", "vmware-fusion",
                    "karabiner-elements", "macfuse", "alt-tab", "raycast", "alfred", "cleanmymac",
                    "bartender", "1password-cli", "gcloud-cli", "aws-vault", "font-"}
        for tok in fetch_brew_analytics_top():
            if len(results) >= 20:
                break
            if tok in seen or tok in skip_pop or tok.startswith("font-"):
                continue
            if tok in by_tok:
                c = dict(by_tok[tok])
                c["_badge"] = "↑ Popular"
                results.append(c)
                seen.add(tok)
    else:
        if len(q) < 2:
            return
        matches = []
        for c in casks:
            tok, name, desc = c["t"], c["n"], c["d"]
            tl, nl, dl = tok.lower(), name.lower(), desc.lower()
            score = None
            if tl == q or nl == q:
                score = 0
            elif tl.startswith(q) or nl.startswith(q):
                score = 1
            elif q in tl or q in nl:
                score = 2
            elif q in dl:
                score = 3
            if score is not None:
                matches.append((score, len(tok), tl, c))
        matches.sort(key=lambda x: (x[0], x[1], x[2]))
        for _, _, _, c in matches[:150]:
            cc = dict(c)
            if c["t"] in REEF_VERIFIED:
                cc["_badge"] = REEF_VERIFIED[c["t"]][0]
            results.append(cc)

    for c in results:
        tok = c["t"]
        name = c["n"]
        ver = c["v"]
        desc = c["d"]
        badge = c.get("_badge", "")
        is_inst = (tok in installed_tokens) or any(a.lower() in installed_apps for a in c.get("a", []))
        as_idx = load_appstream()
        icon = (
            find_macos_bundle_icon(c.get("a"))
            or (as_idx.get(tok) or as_idx.get(f"{tok}-desktop") or {}).get("i", "")
            or find_local_icon(tok)
        )
        prefix = f"[{badge}] " if badge else ""
        summary = f"{prefix}{desc}" if desc else badge
        display = f"{name} ({tok})" if name.lower() != tok.lower() else name
        emit_rich("macos", tok, display, ver, is_inst, icon, summary)


def download_image(url, dest_prefix, max_bytes=4_000_000):
    if not url or not url.startswith(("http://", "https://")):
        return ""
    h = hashlib.sha1(url.encode("utf-8")).hexdigest()[:16]
    for ext in ("png", "jpg", "jpeg", "webp", "svg", "ico"):
        cand = f"{dest_prefix}_{h}.{ext}"
        if os.path.isfile(cand) and os.path.getsize(cand) > 200:
            return cand

    parsed_ext = os.path.splitext(urllib.parse.urlparse(url).path)[1].lower().lstrip(".")
    if parsed_ext not in ("png", "jpg", "jpeg", "webp", "svg", "ico"):
        parsed_ext = "png"
    tmp = f"{dest_prefix}_{h}.tmp"
    p = subprocess.run(
        ["curl", "-fsSL", "--connect-timeout", "5", "--max-time", "12",
         "--max-filesize", str(max_bytes), "-A", "CutefishAppCenter/2.0", "-o", tmp, url],
        capture_output=True
    )
    if p.returncode != 0 or not os.path.isfile(tmp) or os.path.getsize(tmp) < 100:
        try:
            os.remove(tmp)
        except OSError:
            pass
        return ""
    with open(tmp, "rb") as f:
        magic = f.read(16)
    if magic.startswith(b"\x89PNG"):
        ext = "png"
    elif magic.startswith(b"\xff\xd8\xff"):
        ext = "jpg"
    elif magic.startswith(b"RIFF") and b"WEBP" in magic:
        ext = "webp"
    elif b"<svg" in magic.lower() or magic.lstrip().startswith(b"<?xml"):
        ext = "svg"
    elif magic.startswith(b"\x00\x00\x01\x00"):
        ext = "ico"
    else:
        try:
            os.remove(tmp)
        except OSError:
            pass
        return ""
    final = f"{dest_prefix}_{h}.{ext}"
    os.replace(tmp, final)
    return final


def scrape_homepage_media(homepage):
    """Best-effort fetch of og:image (screenshot preview) and icon from an app's homepage."""
    icon_url = ""
    shot_url = ""
    if not homepage or not homepage.startswith(("http://", "https://")):
        return icon_url, shot_url
    p = subprocess.run(
        ["curl", "-fsSL", "--compressed", "--connect-timeout", "4", "--max-time", "8",
         "--max-filesize", "500000", "-A", "Mozilla/5.0 CutefishAppCenter/2.0", homepage],
        capture_output=True, text=True, errors="ignore"
    )
    if p.returncode != 0 or not p.stdout:
        return icon_url, shot_url
    body = p.stdout[:120000]
    for pat in (
        r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']',
        r'<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']',
        r'<meta[^>]+name=["\']twitter:image["\'][^>]+content=["\']([^"\']+)["\']',
    ):
        m = re.search(pat, body, re.I)
        if m:
            shot_url = urllib.parse.urljoin(homepage, html.unescape(m.group(1).strip()))
            break
    for pat in (
        r'<link[^>]+rel=["\'][^"\']*apple-touch-icon[^"\']*["\'][^>]+href=["\']([^"\']+)["\']',
        r'<link[^>]+href=["\']([^"\']+)["\'][^>]+rel=["\'][^"\']*apple-touch-icon[^"\']*["\']',
        r'<link[^>]+rel=["\'][^"\']*icon[^"\']*["\'][^>]+href=["\']([^"\']+)["\']',
    ):
        m = re.search(pat, body, re.I)
        if m:
            icon_url = urllib.parse.urljoin(homepage, html.unescape(m.group(1).strip()))
            break
    return icon_url, shot_url


def find_hicolor_icon(pkg):
    """Best-effort icon lookup on Debian/Arch desktop icon themes & pixmaps."""
    base = pkg.removesuffix("-esr").removesuffix("-bin")
    for cand_name in (pkg, base):
        for size in ("128x128", "64x64", "48x48", "scalable"):
            ext = "svg" if size == "scalable" else "png"
            p = f"/usr/share/icons/hicolor/{size}/apps/{cand_name}.{ext}"
            if os.path.isfile(p):
                return p
        for ext in ("png", "svg", "xpm"):
            p = f"/usr/share/pixmaps/{cand_name}.{ext}"
            if os.path.isfile(p):
                return p
    return ""


def load_debian_appstream():
    """Lightweight parser for Debian DEP-11 AppStream catalogs (/var/lib/apt/lists/*dep11* and /usr/share/swcatalog)."""
    files = sorted(
        glob.glob("/var/lib/apt/lists/*dep11*Components-*.yml*")
        + glob.glob("/usr/share/swcatalog/yaml/*.yml*")
        + glob.glob("/usr/share/app-info/yaml/*.yml*")
    )
    if not files:
        return {}
    newest = max(os.path.getmtime(p) for p in files)
    if os.path.isfile(DEB_APPSTREAM_CACHE) and os.path.getmtime(DEB_APPSTREAM_CACHE) >= newest:
        try:
            with open(DEB_APPSTREAM_CACHE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass

    index = {}
    for path in files:
        try:
            if path.endswith(".gz"):
                fobj = gzip.open(path, "rt", encoding="utf-8", errors="ignore")
            elif path.endswith(".xz"):
                fobj = lzma.open(path, "rt", encoding="utf-8", errors="ignore")
            else:
                fobj = open(path, "rt", encoding="utf-8", errors="ignore")
        except Exception:
            continue

        with fobj:
            cur = None
            section = ""
            subsec = ""
            for raw in fobj:
                line = raw.rstrip("\n")
                if line.startswith("---"):
                    if cur and cur.get("pkg"):
                        pkg = cur["pkg"]
                        if pkg not in index or cur.get("type") == "desktop-application":
                            index[pkg] = cur
                    cur = {"pkg": "", "type": "", "n": "", "np": "", "s": "", "sp": "", "d": "", "dp": "", "u": "", "l": "", "sc": []}
                    section = ""
                    subsec = ""
                    continue
                if cur is None or not line.strip():
                    continue
                indent = len(line) - len(line.lstrip(" "))
                s = line.strip()
                if indent == 0:
                    section = s.split(":", 1)[0]
                    subsec = ""
                    val = s.split(":", 1)[1].strip().strip("'\"") if ":" in s else ""
                    if section == "Type":
                        cur["type"] = val
                    elif section == "Package":
                        cur["pkg"] = val
                    elif section == "ProjectLicense":
                        cur["l"] = val
                elif indent <= 2 and ":" in s:
                    k, v = s.split(":", 1)
                    v = v.strip().strip("'\"")
                    if section == "Name":
                        if k == "C" and not cur["n"]: cur["n"] = v
                        elif k in ("pt_BR", "pt") and not cur["np"]: cur["np"] = v
                    elif section == "Summary":
                        if k == "C" and not cur["s"]: cur["s"] = v
                        elif k in ("pt_BR", "pt") and not cur["sp"]: cur["sp"] = v
                    elif section == "Description":
                        clean_d = re.sub(r"<[^>]+>", " ", v)
                        clean_d = re.sub(r"\s+", " ", clean_d).strip()
                        if k == "C" and not cur["d"]: cur["d"] = clean_d
                        elif k in ("pt_BR", "pt") and not cur["dp"]: cur["dp"] = clean_d
                    elif section == "Url" and k == "homepage":
                        cur["u"] = v
                    elif section == "Screenshots":
                        subsec = k
                elif section == "Screenshots" and "url:" in s:
                    m = re.search(r"url:\s*(\S+)", s)
                    if m:
                        u = m.group(1).strip("'\"")
                        if u.startswith(("http://", "https://")) and u not in cur["sc"] and len(cur["sc"]) < 3:
                            cur["sc"].append(u)
            if cur and cur.get("pkg"):
                pkg = cur["pkg"]
                if pkg not in index or cur.get("type") == "desktop-application":
                    index[pkg] = cur

    try:
        with open(DEB_APPSTREAM_CACHE + ".tmp", "w", encoding="utf-8") as f:
            json.dump(index, f, separators=(",", ":"))
        os.replace(DEB_APPSTREAM_CACHE + ".tmp", DEB_APPSTREAM_CACHE)
    except Exception:
        pass
    return index


def get_installed_dpkg():
    installed = set()
    try:
        out = subprocess.run(
            ["dpkg-query", "-W", "-f=${Status}\t${Package}\n"],
            capture_output=True, text=True, timeout=8
        ).stdout
        for line in out.splitlines():
            parts = line.split("\t", 1)
            if len(parts) == 2 and parts[0].strip() == "install ok installed":
                installed.add(parts[1].strip())
    except Exception:
        pass
    return installed


def apt_parse_records(pkg_names):
    if not pkg_names:
        return {}
    p = subprocess.run(
        ["apt-cache", "show", "--"] + pkg_names,
        capture_output=True, text=True, timeout=15,
        env={"LANG": "C", "LC_ALL": "C", "PATH": os.environ.get("PATH", "/usr/bin:/bin")}
    )
    records = {}
    cur = {}
    in_desc = False
    for line in p.stdout.splitlines():
        if not line.strip():
            pkg = cur.get("Package")
            if pkg and pkg not in records:
                records[pkg] = cur
            cur = {}
            in_desc = False
            continue
        if line[0].isspace():
            if in_desc:
                txt = line.strip()
                if txt == ".":
                    cur["LongDesc"] = cur.get("LongDesc", "") + "\n"
                else:
                    cur["LongDesc"] = (cur.get("LongDesc", "") + " " + txt).strip()
            continue
        in_desc = False
        if ":" in line:
            k, v = line.split(":", 1)
            k, v = k.strip(), v.strip()
            if k in ("Description", "Description-en"):
                cur["Summary"] = v
                in_desc = True
            else:
                cur[k] = v
    if cur.get("Package") and cur["Package"] not in records:
        records[cur["Package"]] = cur
    return records


def cmd_featured_apt(lang):
    pt = is_pt(lang)
    installed = get_installed_dpkg()
    deb_as = load_debian_appstream()
    records = apt_parse_records(APT_FEATURED)
    for pkg in APT_FEATURED:
        rec = records.get(pkg)
        if not rec:
            continue
        meta = deb_as.get(pkg) or {}
        name = (meta.get("np") if pt else meta.get("n")) or pkg
        desc = (meta.get("sp") if pt else meta.get("s")) or rec.get("Summary", "")
        icon = find_local_icon(pkg) or find_hicolor_icon(pkg)
        ver = rec.get("Version", "")
        sec = rec.get("Section", "apt").split("/")[0]
        emit_rich("apt", pkg, name, ver, pkg in installed, icon, desc or sec)


def cmd_search_apt(query, lang):
    q = query.strip()
    if len(q) < 2:
        return
    pt = is_pt(lang)
    installed = get_installed_dpkg()
    deb_as = load_debian_appstream()
    p = subprocess.run(
        ["apt-cache", "search", q], capture_output=True, text=True, timeout=15,
        env={"LANG": "C", "LC_ALL": "C", "PATH": os.environ.get("PATH", "/usr/bin:/bin")}
    )
    ql = q.lower()
    raw_hits = []
    for line in p.stdout.splitlines():
        if " - " not in line:
            continue
        pkg, summary = line.split(" - ", 1)
        pkg = pkg.strip()
        if not pkg:
            continue
        meta = deb_as.get(pkg) or {}
        has_as = 0 if meta else 1
        exact = 0 if pkg.lower() == ql else (1 if pkg.lower().startswith(ql) else (2 if ql in pkg.lower() else 3))
        raw_hits.append((exact, has_as, pkg.lower(), pkg, summary.strip()))
    raw_hits.sort()
    top = raw_hits[:80]
    records = apt_parse_records([r[3] for r in top])
    for _, _, _, pkg, summary in top:
        rec = records.get(pkg) or {}
        meta = deb_as.get(pkg) or {}
        name = (meta.get("np") if pt else meta.get("n")) or pkg
        display = f"{name} ({pkg})" if name.lower() != pkg.lower() else pkg
        desc = (meta.get("sp") if pt else meta.get("s")) or rec.get("Summary") or summary
        ver = rec.get("Version", "")
        icon = find_local_icon(pkg) or find_hicolor_icon(pkg)
        emit_rich("apt", pkg, display, ver, pkg in installed, icon, desc)


def get_installed_flatpaks():
    if not shutil.which("flatpak"):
        return set()
    try:
        out = subprocess.run(
            ["flatpak", "list", "--app", "--columns=application"],
            capture_output=True, text=True, timeout=6
        ).stdout
        return {x.strip() for x in out.splitlines() if x.strip()}
    except Exception:
        return set()


def batch_download_icons(items):
    """Downloads missing remote icons concurrently (capped at ~1.5s total) into ICON_CACHE_DIR."""
    tasks = []
    for pkg_id, url in items:
        if not url or not url.startswith(("http://", "https://")) or find_local_icon(pkg_id):
            continue
        safe = re.sub(r"[^a-zA-Z0-9._-]", "_", pkg_id)
        tasks.append((pkg_id, url, os.path.join(ICON_CACHE_DIR, f"meta_{safe}")))
    if not tasks:
        return
    def worker(t):
        _, url, prefix = t
        download_image(url, prefix, max_bytes=300_000)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        futs = [ex.submit(worker, t) for t in tasks[:24]]
        concurrent.futures.wait(futs, timeout=2.5)


def fetch_flathub_popular():
    if os.path.isfile(FLATHUB_POPULAR_CACHE) and (time.time() - os.path.getmtime(FLATHUB_POPULAR_CACHE)) < 43200:
        try:
            data = json.load(open(FLATHUB_POPULAR_CACHE, encoding="utf-8"))
            if data:
                return data
        except Exception:
            pass
    url = "https://flathub.org/api/v2/collection/popular?page=1&per_page=24"
    p = subprocess.run(
        ["curl", "-fsSL", "--compressed", "--connect-timeout", "6", "--max-time", "12",
         "-A", "CutefishAppCenter/2.0", url],
        capture_output=True, text=True
    )
    if p.returncode == 0 and p.stdout.strip():
        try:
            hits = json.loads(p.stdout).get("hits") or []
            if hits:
                with open(FLATHUB_POPULAR_CACHE + ".tmp", "w", encoding="utf-8") as f:
                    json.dump(hits, f)
                os.replace(FLATHUB_POPULAR_CACHE + ".tmp", FLATHUB_POPULAR_CACHE)
                return hits
        except Exception:
            pass
    return []


def cmd_featured_flatpak(lang):
    installed = get_installed_flatpaks()
    hits = fetch_flathub_popular()
    if hits:
        batch_download_icons([(h.get("app_id", ""), h.get("icon", "")) for h in hits])
        for h in hits[:24]:
            aid = h.get("app_id") or ""
            if not aid:
                continue
            name = h.get("name") or aid
            summary = h.get("summary") or ""
            icon = find_local_icon(aid)
            emit_rich("flatpak", aid, name, "Flathub", aid in installed, icon, summary)
        return
    for aid, name, summary, _ in FLATPAK_FEATURED_FALLBACK:
        emit_rich("flatpak", aid, name, "Flathub", aid in installed, find_local_icon(aid), summary)


def cmd_search_flatpak(query, lang):
    q = query.strip()
    if len(q) < 2:
        return
    installed = get_installed_flatpaks()
    loc = "pt" if is_pt(lang) else "en"
    payload = json.dumps({"query": q})
    url = f"https://flathub.org/api/v2/search?locale={loc}"
    p = subprocess.run(
        ["curl", "-fsSL", "--compressed", "--connect-timeout", "6", "--max-time", "15",
         "-H", "Content-Type: application/json", "-A", "CutefishAppCenter/2.0",
         "-d", payload, url],
        capture_output=True, text=True
    )
    if p.returncode == 0 and p.stdout.strip():
        try:
            hits = json.loads(p.stdout).get("hits") or []
            batch_download_icons([(h.get("app_id", ""), h.get("icon", "")) for h in hits[:24]])
            for h in hits[:100]:
                aid = h.get("app_id") or ""
                if not aid:
                    continue
                name = h.get("name") or aid
                summary = h.get("summary") or ""
                icon = find_local_icon(aid)
                emit_rich("flatpak", aid, name, "Flathub", aid in installed, icon, summary)
            return
        except Exception:
            pass
    if shutil.which("flatpak"):
        p2 = subprocess.run(
            ["flatpak", "search", "--columns=application,name,version,description", q],
            capture_output=True, text=True, timeout=15
        )
        for line in p2.stdout.splitlines()[:100]:
            cols = line.split("\t")
            if len(cols) >= 2 and cols[0].strip():
                aid = cols[0].strip()
                name = cols[1].strip() or aid
                ver = cols[2].strip() if len(cols) > 2 else "Flathub"
                desc = cols[3].strip() if len(cols) > 3 else ""
                emit_rich("flatpak", aid, name, ver or "Flathub", aid in installed, find_local_icon(aid), desc)


def fetch_appimagehub_feed():
    if os.path.isfile(APPIMAGEHUB_CACHE) and (time.time() - os.path.getmtime(APPIMAGEHUB_CACHE)) < 86400:
        try:
            data = json.load(open(APPIMAGEHUB_CACHE, encoding="utf-8"))
            if data:
                return data
        except Exception:
            pass
    url = "https://appimage.github.io/feed.json"
    p = subprocess.run(
        ["curl", "-fsSL", "--compressed", "--connect-timeout", "6", "--max-time", "15",
         "-A", "CutefishAppCenter/2.0", url],
        capture_output=True, text=True
    )
    if p.returncode == 0 and p.stdout.strip():
        try:
            raw = json.loads(p.stdout)
            items = raw.get("items") if isinstance(raw, dict) else raw
            if isinstance(items, list) and items:
                compact = []
                for it in items:
                    if not isinstance(it, dict) or not it.get("name"):
                        continue
                    compact.append({
                        "n": it.get("name"),
                        "d": it.get("description") or "",
                        "ic": it.get("icons") or [],
                        "l": it.get("links") or [],
                        "sc": it.get("screenshots") or [],
                    })
                with open(APPIMAGEHUB_CACHE + ".tmp", "w", encoding="utf-8") as f:
                    json.dump(compact, f, separators=(",", ":"))
                os.replace(APPIMAGEHUB_CACHE + ".tmp", APPIMAGEHUB_CACHE)
                return compact
        except Exception:
            pass
    return []


def get_installed_appimages():
    sf = os.path.expanduser("~/.local/share/cutefish-appimage/installed.json")
    out = set()
    if os.path.isfile(sf):
        try:
            for aid, info in json.load(open(sf, encoding="utf-8")).items():
                fp = info.get("file", "")
                if fp and os.path.isfile(fp):
                    out.add(aid.lower())
        except Exception:
            pass
    return out


def appimage_slug(name):
    return re.sub(r"[^a-z0-9._-]+", "-", str(name).lower()).strip("-")


def strip_html(text):
    clean = html.unescape(str(text or ""))
    clean = re.sub(r"<[^>]+>", " ", clean)
    return re.sub(r"\s+", " ", clean).strip()


def cmd_search_appimage(query, lang):
    q = query.strip().lower()
    installed = get_installed_appimages()
    feed = fetch_appimagehub_feed()

    if not q:
        by_slug = {appimage_slug(it["n"]): it for it in feed} if feed else {}
        icon_jobs = []
        for aid, name, summary, _ in APPIMAGE_FEATURED:
            it = by_slug.get(aid) or {}
            ics = it.get("ic") or []
            if ics and isinstance(ics[0], str):
                u = ics[0] if ics[0].startswith("http") else f"https://appimage.github.io/database/{ics[0].lstrip('/')}"
                icon_jobs.append((aid, u))
        batch_download_icons(icon_jobs)
        for aid, name, summary, _ in APPIMAGE_FEATURED:
            it = by_slug.get(aid) or {}
            desc = strip_html(it.get("d") or summary)
            emit_rich("appimage", aid, name, "AppImage", aid in installed, find_local_icon(aid), desc)
        return

    if len(q) < 2:
        return
    matches = []
    seen = set()
    for aid, name, summary, _ in APPIMAGE_FEATURED:
        if q in aid or q in name.lower() or q in summary.lower():
            score = 0 if (aid == q or name.lower() == q) else (1 if aid.startswith(q) or name.lower().startswith(q) else 2)
            matches.append((score, aid, name, summary, ""))
            seen.add(aid)

    for it in feed:
        name = str(it.get("n") or "")
        aid = appimage_slug(name)
        if not aid or aid in seen:
            continue
        desc = str(it.get("d") or "")
        nl, dl = name.lower(), desc.lower()
        # Only include entries that carry a GitHub or Download link so installs actually resolve!
        has_link = any(isinstance(l, dict) and l.get("type") in ("GitHub", "Download") for l in (it.get("l") or []))
        if not has_link:
            continue
        if q in nl or q in dl:
            score = 0 if nl == q else (1 if nl.startswith(q) else (2 if q in nl else 3))
            ics = it.get("ic") or []
            iu = ""
            if ics and isinstance(ics[0], str):
                iu = ics[0] if ics[0].startswith("http") else f"https://appimage.github.io/database/{ics[0].lstrip('/')}"
            matches.append((score, aid, name, desc, iu))
            seen.add(aid)

    matches.sort(key=lambda x: (x[0], x[1]))
    top = matches[:80]
    batch_download_icons([(m[1], m[4]) for m in top[:24] if m[4]])
    for _, aid, name, desc, _ in top:
        emit_rich("appimage", aid, name, "AppImage", aid in installed, find_local_icon(aid), strip_html(desc))


def cmd_details(source, pkg_id, lang):
    pt = is_pt(lang)
    appstream = load_appstream()
    out = {
        "id": pkg_id,
        "name": pkg_id,
        "version": "",
        "source": source,
        "repo_label": source,
        "badge": "",
        "summary": "",
        "description": "",
        "homepage": "",
        "license": "",
        "size": "",
        "maintainer": "",
        "icon_path": "",
        "screenshots": [],
    }
    shot_urls = []

    if source in ("pacman", "extra", "core", "multilib", "installed") and shutil.which("pacman"):
        p = subprocess.run(["pacman", "-Si", pkg_id], capture_output=True, text=True, timeout=10)
        if p.returncode != 0:
            p = subprocess.run(["pacman", "-Qi", pkg_id], capture_output=True, text=True, timeout=10)
        pi = {}
        for line in p.stdout.splitlines():
            if ":" in line and not line[0].isspace():
                k, v = line.split(":", 1)
                pi[k.strip()] = v.strip()
        meta = appstream.get(pkg_id) or {}
        out["name"] = (meta.get("np") if pt else meta.get("n")) or pi.get("Name") or pkg_id
        out["version"] = pi.get("Version", "")
        out["repo_label"] = pi.get("Repository") or "Arch Linux"
        out["summary"] = (meta.get("sp") if pt else meta.get("s")) or pi.get("Description", "")
        out["description"] = (meta.get("dp") if pt else meta.get("d")) or meta.get("d") or pi.get("Description", "")
        out["homepage"] = meta.get("u") or pi.get("URL", "")
        out["license"] = meta.get("l") or pi.get("Licenses", "")
        dl_sz = pi.get("Download Size", "")
        inst_sz = pi.get("Installed Size", "")
        out["size"] = f"{dl_sz} / {inst_sz}" if dl_sz and inst_sz else (inst_sz or dl_sz)
        out["icon_path"] = meta.get("i") or find_local_icon(pkg_id)
        shot_urls = list(meta.get("sc") or [])[:3]

    elif source in ("apt", "main", "contrib", "non-free", "non-free-firmware", "deb") or (
            source == "installed" and shutil.which("apt-cache")):
        deb_as = load_debian_appstream()
        rec = apt_parse_records([pkg_id]).get(pkg_id) or {}
        meta = deb_as.get(pkg_id) or {}
        out["name"] = (meta.get("np") if pt else meta.get("n")) or pkg_id
        out["version"] = rec.get("Version", "")
        out["repo_label"] = f"Debian ({rec.get('Section', 'apt').split('/')[0]})" if rec.get("Section") else "Debian (APT)"
        out["summary"] = (meta.get("sp") if pt else meta.get("s")) or rec.get("Summary", "")
        out["description"] = (meta.get("dp") if pt else meta.get("d")) or rec.get("LongDesc") or out["summary"]
        out["homepage"] = meta.get("u") or rec.get("Homepage", "")
        out["license"] = meta.get("l") or ""
        out["maintainer"] = rec.get("Maintainer", "")
        sz_kb = rec.get("Installed-Size", "")
        if sz_kb.isdigit():
            out["size"] = f"{int(sz_kb) / 1024.0:.1f} MB" if int(sz_kb) >= 1024 else f"{sz_kb} KB"
        out["icon_path"] = find_local_icon(pkg_id) or find_hicolor_icon(pkg_id)
        shot_urls = list(meta.get("sc") or [])[:3]

    elif source == "flatpak":
        out["repo_label"] = "Flatpak (Flathub)"
        url = f"https://flathub.org/api/v2/appstream/{urllib.parse.quote(pkg_id, safe='')}"
        p = subprocess.run(["curl", "-fsSL", "--compressed", "--connect-timeout", "6", "--max-time", "12",
                            "-A", "CutefishAppCenter/2.0", url], capture_output=True, text=True)
        if p.returncode == 0 and p.stdout.strip():
            try:
                fd = json.loads(p.stdout)
                out["name"] = fd.get("name") or pkg_id
                out["summary"] = fd.get("summary") or ""
                out["description"] = re.sub(r"<[^>]+>", " ", fd.get("description") or out["summary"]).strip()
                out["license"] = fd.get("project_license") or ""
                out["maintainer"] = fd.get("developer_name") or ""
                urls = fd.get("urls") or {}
                out["homepage"] = urls.get("homepage") or ""
                rels = fd.get("releases") or []
                if rels and isinstance(rels[0], dict):
                    out["version"] = rels[0].get("version") or ""
                ic_u = fd.get("icon") or ""
                out["icon_path"] = find_local_icon(pkg_id)
                if not out["icon_path"] and ic_u:
                    safe = re.sub(r"[^a-zA-Z0-9._-]", "_", pkg_id)
                    out["icon_path"] = download_image(ic_u, os.path.join(ICON_CACHE_DIR, f"meta_{safe}"), max_bytes=400_000)
                for sc in (fd.get("screenshots") or [])[:3]:
                    if not isinstance(sc, dict): continue
                    sizes = sc.get("sizes") or []
                    if sizes and isinstance(sizes[0], dict) and sizes[0].get("src"):
                        shot_urls.append(sizes[0]["src"])
            except Exception:
                pass
        if not out["icon_path"]:
            out["icon_path"] = find_local_icon(pkg_id)

    elif source == "appimage":
        out["repo_label"] = "AppImage (Portable)"
        feed = fetch_appimagehub_feed()
        by_slug = {appimage_slug(it["n"]): it for it in feed} if feed else {}
        it = by_slug.get(pkg_id.removeprefix("local:").lower()) or {}
        for aid, name, summary, hp in APPIMAGE_FEATURED:
            if aid == pkg_id:
                out["name"] = name
                out["summary"] = summary
                out["homepage"] = hp
                break
        if it:
            out["name"] = it.get("n") or out["name"]
            out["description"] = it.get("d") or out["summary"]
            for link in (it.get("l") or []):
                if isinstance(link, dict) and link.get("type") in ("Home", "GitHub") and not out["homepage"]:
                    out["homepage"] = link.get("url") or ""
            for sc in (it.get("sc") or [])[:3]:
                if isinstance(sc, str):
                    shot_urls.append(sc if sc.startswith("http") else f"https://appimage.github.io/database/{sc.lstrip('/')}")
        if not out["description"]:
            out["description"] = out["summary"] or "Portable Linux AppImage application (installed into ~/Applications)."
        out["icon_path"] = find_local_icon(pkg_id)

    elif source == "aur":
        url = "https://aur.archlinux.org/rpc/v5/info?arg[]=" + urllib.parse.quote(pkg_id)
        p = subprocess.run(["curl", "-fsSL", "--connect-timeout", "6", "--max-time", "15", url],
                           capture_output=True, text=True)
        res = (json.loads(p.stdout).get("results") or [{}])[0] if p.returncode == 0 and p.stdout.strip() else {}
        base_pkg = pkg_id.removesuffix("-bin").removesuffix("-git")
        meta = appstream.get(pkg_id) or appstream.get(base_pkg) or {}
        out["name"] = res.get("Name") or pkg_id
        out["version"] = res.get("Version") or ""
        out["repo_label"] = "AUR"
        votes = int(res.get("NumVotes") or 0)
        pop = float(res.get("Popularity") or 0.0)
        out["badge"] = (f"★ {votes} votos · pop {pop:.1f}" if pt else f"★ {votes} votes · pop {pop:.1f}") if votes else ""
        out["summary"] = res.get("Description") or (meta.get("sp") if pt else meta.get("s")) or ""
        out["description"] = (meta.get("dp") if pt else meta.get("d")) or out["summary"]
        out["homepage"] = res.get("URL") or meta.get("u") or ""
        lics = res.get("License") or []
        out["license"] = ", ".join(lics) if isinstance(lics, list) else str(lics)
        out["maintainer"] = res.get("Maintainer") or ""
        out["icon_path"] = find_local_icon(pkg_id) or meta.get("i") or ""
        shot_urls = list(meta.get("sc") or [])[:3]

    elif source == "macos":
        tok = pkg_id[4:] if pkg_id.startswith("app:") else pkg_id
        out["repo_label"] = "macOS (Reef · Homebrew Cask)"
        if tok in REEF_VERIFIED:
            out["badge"] = f"Reef {REEF_VERIFIED[tok][0]}"
        if not pkg_id.startswith("app:"):
            url = f"https://formulae.brew.sh/api/cask/{urllib.parse.quote(tok, safe='')}.json"
            p = subprocess.run(["curl", "-fsSL", "--compressed", "--connect-timeout", "6", "--max-time", "15", url],
                               capture_output=True, text=True)
            if p.returncode == 0 and p.stdout.strip():
                cask = json.loads(p.stdout)
                eff = dict(cask)
                variations = cask.get("variations") or {}
                picked = False
                if isinstance(variations, dict) and variations:
                    for rel in ("golden_gate", "tahoe"):
                        v = variations.get(rel)
                        if not isinstance(v, dict):
                            continue
                        arm_v = variations.get("arm64_" + rel)
                        if isinstance(arm_v, dict) and arm_v.get("url") == v.get("url") and arm_v.get("version") == v.get("version"):
                            continue
                        for k in ("url", "version", "artifacts"):
                            if k in v:
                                eff[k] = v[k]
                        picked = True
                        break
                    u = str(cask.get("url") or "").lower()
                    dep = cask.get("depends_on") or {}
                    arch = dep.get("arch") if isinstance(dep, dict) else None
                    arm_dep = (isinstance(arch, list) and bool(arch) and
                               "intel" not in {a.get("type") if isinstance(a, dict) else a for a in arch} and
                               "x86_64" not in {a.get("type") if isinstance(a, dict) else a for a in arch})
                    arm_url = (any(t in u for t in ("arm64", "aarch64", "apple-silicon", "apple_silicon"))
                               and not any(t in u for t in ("universal", "x86_64", "x64", "intel")))
                    if not picked and (arm_dep or arm_url):
                        for rel in ("golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur"):
                            v = variations.get(rel)
                            if isinstance(v, dict):
                                for k in ("url", "version", "artifacts"):
                                    if k in v:
                                        eff[k] = v[k]
                                break
                names = cask.get("name") or []
                out["name"] = names[0] if names else tok
                out["version"] = str(eff.get("version") or cask.get("version") or "")
                out["summary"] = str(cask.get("desc") or "")
                out["description"] = out["summary"]
                out["homepage"] = str(cask.get("homepage") or "")
                apps = []
                for art in (eff.get("artifacts") or []):
                    if isinstance(art, dict) and isinstance(art.get("app"), list):
                        for it in art["app"]:
                            if isinstance(it, str) and it.endswith(".app"):
                                apps.append(os.path.basename(it))
                as_m = appstream.get(tok) or appstream.get(f"{tok}-desktop") or {}
                out["icon_path"] = find_macos_bundle_icon(apps) or as_m.get("i") or find_local_icon(tok)
                if as_m.get("sc"):
                    shot_urls = list(as_m["sc"])[:3]
                if not out["description"] and as_m.get("d"):
                    out["description"] = (as_m.get("dp") if pt else as_m.get("d")) or as_m.get("d")
        else:
            app_name = pkg_id[4:]
            out["name"] = app_name[:-4] if app_name.endswith(".app") else app_name
            out["icon_path"] = find_macos_bundle_icon([app_name])
            out["description"] = "macOS application bundle installed in /Applications (runs natively via Cutefish Reef)."

    # If no AppStream screenshots or no icon yet, try lightweight homepage OpenGraph preview
    if out["homepage"] and (not shot_urls or not out["icon_path"]):
        ic_u, sh_u = scrape_homepage_media(out["homepage"])
        if not out["icon_path"] and ic_u:
            safe = re.sub(r"[^a-zA-Z0-9._-]", "_", pkg_id)
            ic_local = download_image(ic_u, os.path.join(ICON_CACHE_DIR, f"meta_{safe}"), max_bytes=500_000)
            if ic_local:
                out["icon_path"] = ic_local
        if not shot_urls and sh_u:
            shot_urls.append(sh_u)

    # Download up to 3 screenshots into local cache
    safe = re.sub(r"[^a-zA-Z0-9._-]", "_", pkg_id)
    local_shots = []
    for u in shot_urls[:3]:
        lp = download_image(u, os.path.join(SHOT_CACHE_DIR, safe))
        if lp:
            local_shots.append(lp)
    out["screenshots"] = local_shots

    print(json.dumps(out, ensure_ascii=False))


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "featured-pacman":
        cmd_featured_pacman(sys.argv[2] if len(sys.argv) > 2 else "en")
    elif cmd == "search-pacman":
        cmd_search_pacman(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "featured-aur":
        cmd_featured_aur(sys.argv[2] if len(sys.argv) > 2 else "en")
    elif cmd == "search-aur":
        cmd_search_aur(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "featured-apt":
        cmd_featured_apt(sys.argv[2] if len(sys.argv) > 2 else "en")
    elif cmd == "search-apt":
        cmd_search_apt(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "featured-flatpak":
        cmd_featured_flatpak(sys.argv[2] if len(sys.argv) > 2 else "en")
    elif cmd == "search-flatpak":
        cmd_search_flatpak(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "search-appimage":
        cmd_search_appimage(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "search-macos":
        cmd_search_macos(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "details":
        cmd_details(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else "en")
    else:
        sys.stderr.write("Usage: appmeta-helper.py {featured-pacman|search-pacman|featured-aur|search-aur|featured-apt|search-apt|featured-flatpak|search-flatpak|search-appimage|search-macos|details} ...\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
