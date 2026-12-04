#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Cutefish App Center — Unified metadata, featured highlights, icons & screenshots engine
# Supports Pacman (with Arch AppStream), AUR (rpc/v5), macOS (Reef / Homebrew Cask),
# and Curated catalog apps.

import glob
import gzip
import hashlib
import html
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import xml.etree.ElementTree as ET

CACHE_DIR = os.path.join(
    os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache"),
    "cutefish", "appcenter"
)
APPSTREAM_CACHE = os.path.join(CACHE_DIR, "appstream-index.json")
AUR_FEATURED_CACHE = os.path.join(CACHE_DIR, "aur-featured.json")
BREW_ANALYTICS_CACHE = os.path.join(CACHE_DIR, "brew-analytics-30d.json")
ICON_CACHE_DIR = os.path.join(CACHE_DIR, "icons")
SHOT_CACHE_DIR = os.path.join(CACHE_DIR, "screenshots")
SYS_ICON_DIRS = [
    "/usr/share/cutefish-appcenter/icons",
    "/usr/share/cutefish-settings/appcenter/icons",
]
SWCATALOG_XML_DIR = "/usr/share/swcatalog/xml"
SWCATALOG_ICON_DIR = "/usr/share/swcatalog/icons"
REEF_HELPER = "/usr/local/lib/cutefish-extras/reef-helper.sh"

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

    if source in ("pacman", "extra", "core", "multilib", "installed"):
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
    elif cmd == "search-macos":
        cmd_search_macos(sys.argv[2] if len(sys.argv) > 2 else "", sys.argv[3] if len(sys.argv) > 3 else "en")
    elif cmd == "details":
        cmd_details(sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) > 4 else "en")
    else:
        sys.stderr.write("Usage: appmeta-helper.py {featured-pacman|search-pacman|featured-aur|search-aur|search-macos|details} ...\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
