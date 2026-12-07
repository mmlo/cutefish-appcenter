#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
"""Software sources & fastest mirror helper for Cutefish App Center (Arch Linux & Debian)."""

from concurrent.futures import ThreadPoolExecutor, as_completed
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.parse
import urllib.request

UA = "cutefish-appcenter/1.1"


def detect_distro() -> str:
    env = os.environ.get("CUTEFISH_APPCENTER_BACKEND", "").strip().lower()
    if env in ("debian", "apt"):
        return "debian"
    if env in ("arch", "pacman"):
        return "arch"
    if os.path.exists("/usr/bin/apt-get") and not os.path.exists("/usr/bin/pacman"):
        return "debian"
    return "arch"


def debian_codename() -> str:
    try:
        with open("/etc/os-release", encoding="utf-8") as f:
            for line in f:
                if line.startswith("VERSION_CODENAME="):
                    val = line.split("=", 1)[1].strip().strip('"').strip("'")
                    if val:
                        return val
    except OSError:
        pass
    return "trixie"


def host_from_url(url: str) -> str:
    try:
        return urllib.parse.urlparse(url).netloc or url
    except Exception:
        return url


def parse_deb822_stanzas(path: str) -> list[dict[str, str]]:
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return []
    stanzas: list[dict[str, str]] = []
    cur: dict[str, str] = {}
    last_key = ""
    for raw in text.splitlines():
        line = raw.rstrip("\r\n")
        if not line.strip():
            if cur:
                stanzas.append(cur)
                cur = {}
                last_key = ""
            continue
        if line.lstrip().startswith("#"):
            continue
        if line[0].isspace() and last_key:
            cur[last_key] = (cur[last_key] + " " + line.strip()).strip()
            continue
        if ":" in line:
            k, v = line.split(":", 1)
            k = k.strip().lower()
            v = v.strip()
            cur[k] = v
            last_key = k
    if cur:
        stanzas.append(cur)
    return stanzas


def parse_debian_sources() -> tuple[list[dict], list[dict], dict]:
    codename = debian_codename()
    official_components: set[str] = set()
    backports_enabled = False
    current_url = ""

    deb_sources = "/etc/apt/sources.list.d/debian.sources"
    if os.path.isfile(deb_sources):
        for st in parse_deb822_stanzas(deb_sources):
            enabled = st.get("enabled", "yes").strip().lower() not in ("no", "false", "0")
            if not enabled:
                continue
            suites = st.get("suites", "").split()
            comps = st.get("components", "").split()
            uris = st.get("uris", "").split()
            if f"{codename}-backports" in suites:
                backports_enabled = True
            is_security = any("security" in s or "security" in u for s in suites for u in uris)
            if not is_security and (codename in suites or "stable" in suites or f"{codename}-updates" in suites):
                official_components.update(comps)
                if uris and not current_url:
                    current_url = uris[0]

    sources_list = "/etc/apt/sources.list"
    if os.path.isfile(sources_list):
        try:
            for raw in open(sources_list, encoding="utf-8", errors="replace"):
                s = raw.strip()
                if not s or s.startswith("#") or not s.startswith("deb "):
                    continue
                parts = s.split()
                # skip [arch=...] options token if present
                idx = 1
                while idx < len(parts) and parts[idx].startswith("["):
                    idx += 1
                if idx + 1 >= len(parts):
                    continue
                uri, suite, comps = parts[idx], parts[idx + 1], parts[idx + 2:]
                if suite == f"{codename}-backports":
                    backports_enabled = True
                if "security" not in uri and "security" not in suite and (suite == codename or suite.startswith(codename + "-")):
                    official_components.update(comps)
                    if not current_url and ("debian" in uri or len(official_components) > 0):
                        current_url = uri
        except OSError:
            pass

    if not official_components:
        official_components.add("main")

    official = [
        {
            "id": "main",
            "name": "main (DFSG-compliant)",
            "description": "Official free software packages supported by Debian.",
            "enabled": True,
            "protected": True,
        },
        {
            "id": "contrib",
            "name": "contrib",
            "description": "DFSG-free packages that depend on non-free software or firmware.",
            "enabled": "contrib" in official_components,
            "protected": False,
        },
        {
            "id": "non-free",
            "name": "non-free",
            "description": "Proprietary packages and drivers outside the DFSG guidelines.",
            "enabled": "non-free" in official_components,
            "protected": False,
        },
        {
            "id": "non-free-firmware",
            "name": "non-free-firmware",
            "description": "Binary hardware firmware for Wi-Fi, GPUs, and network adapters.",
            "enabled": "non-free-firmware" in official_components,
            "protected": False,
        },
        {
            "id": "backports",
            "name": f"{codename}-backports",
            "description": "Newer desktop apps, kernels, and drivers backported for Trixie.",
            "enabled": backports_enabled,
            "protected": False,
        },
    ]

    third_party: list[dict] = []
    sources_dir = "/etc/apt/sources.list.d"
    if os.path.isdir(sources_dir):
        for path in sorted(glob.glob(os.path.join(sources_dir, "*"))):
            bn = os.path.basename(path)
            if bn in ("debian.sources", "debian.sources.disabled"):
                continue
            if not re.search(r"\.(sources|list)(\.disabled)?$", bn):
                continue

            is_disabled_ext = bn.endswith(".disabled")
            clean_id = re.sub(r"\.(sources|list)(\.disabled)?$", "", bn)
            protected = bn in ("cutefish.list", "cutefish.sources")

            if ".sources" in bn:
                stanzas = parse_deb822_stanzas(path)
                if not stanzas:
                    continue
                uris: list[str] = []
                suites: list[str] = []
                comps: list[str] = []
                any_enabled = False
                for st in stanzas:
                    if st.get("enabled", "yes").strip().lower() not in ("no", "false", "0"):
                        any_enabled = True
                    uris.extend(st.get("uris", "").split())
                    suites.extend(st.get("suites", "").split())
                    comps.extend(st.get("components", "").split())
                enabled = (not is_disabled_ext) and any_enabled
                third_party.append({
                    "id": clean_id,
                    "name": clean_id,
                    "uri": " ".join(dict.fromkeys(uris)),
                    "suite": " ".join(dict.fromkeys(suites)),
                    "components": " ".join(dict.fromkeys(comps)),
                    "enabled": enabled,
                    "protected": protected,
                    "file": bn,
                })
            else:
                uris = []
                suites = []
                comps = []
                active_count = 0
                commented_deb_count = 0
                try:
                    for raw in open(path, encoding="utf-8", errors="replace"):
                        s = raw.strip()
                        active = True
                        if s.startswith("#"):
                            stripped = s.lstrip("#").strip()
                            if stripped.startswith("deb ") or stripped.startswith("deb-src "):
                                s = stripped
                                active = False
                                commented_deb_count += 1
                            else:
                                continue
                        elif s.startswith("deb ") or s.startswith("deb-src "):
                            active_count += 1
                        else:
                            continue
                        parts = s.split()
                        idx = 1
                        while idx < len(parts) and parts[idx].startswith("["):
                            idx += 1
                        if idx < len(parts):
                            uris.append(parts[idx])
                        if idx + 1 < len(parts):
                            suites.append(parts[idx + 1])
                        if idx + 2 < len(parts):
                            comps.extend(parts[idx + 2:])
                except OSError:
                    continue
                if active_count == 0 and commented_deb_count == 0:
                    continue
                enabled = (not is_disabled_ext) and (active_count > 0)
                third_party.append({
                    "id": clean_id,
                    "name": clean_id,
                    "uri": " ".join(dict.fromkeys(uris)),
                    "suite": " ".join(dict.fromkeys(suites)),
                    "components": " ".join(dict.fromkeys(comps)),
                    "enabled": enabled,
                    "protected": protected,
                    "file": bn,
                })

    if not current_url:
        current_url = "http://deb.debian.org/debian"

    current_mirror = {
        "url": current_url,
        "label": host_from_url(current_url),
    }
    return official, third_party, current_mirror


def parse_arch_repos() -> tuple[list[dict], list[dict], dict]:
    sections: dict[str, dict] = {}
    order: list[str] = []

    try:
        lines = open("/etc/pacman.conf", encoding="utf-8", errors="replace").read().splitlines()
    except OSError:
        lines = []

    cur_sec = ""
    cur_commented = False
    for raw in lines:
        s = raw.strip()
        if not s:
            cur_sec = ""
            continue
        m_act = re.match(r"^\[([a-zA-Z0-9._-]+)\]$", s)
        m_com = re.match(r"^#\s*\[([a-zA-Z0-9._-]+)\]$", s)
        if m_act or m_com:
            sec = (m_act or m_com).group(1)
            commented = bool(m_com)
            cur_sec = sec
            cur_commented = commented
            if sec not in sections:
                sections[sec] = {"enabled": not commented, "servers": [], "includes": []}
                order.append(sec)
            elif not commented:
                sections[sec]["enabled"] = True
            continue
        if not cur_sec:
            continue
        clean = s.lstrip("#").strip() if (cur_commented and s.startswith("#")) else s
        if clean.startswith("#"):
            continue
        if "=" in clean:
            k, v = [p.strip() for p in clean.split("=", 1)]
            if k == "Server":
                sections[cur_sec]["servers"].append(v)
            elif k == "Include":
                sections[cur_sec]["includes"].append(v)

    core_enabled = sections.get("core", {}).get("enabled", False)
    extra_enabled = sections.get("extra", {}).get("enabled", False)
    multilib_enabled = sections.get("multilib", {}).get("enabled", False)

    official = [
        {
            "id": "core",
            "name": "core",
            "description": "Essential Arch Linux base system packages and kernels.",
            "enabled": core_enabled,
            "protected": True,
        },
        {
            "id": "extra",
            "name": "extra",
            "description": "Official Arch Linux desktop, Wayland, multimedia, and developer software.",
            "enabled": extra_enabled,
            "protected": True,
        },
        {
            "id": "multilib",
            "name": "multilib",
            "description": "32-bit compatibility libraries required for Steam and Windows apps via Wine.",
            "enabled": multilib_enabled,
            "protected": False,
        },
    ]

    skip = {"options", "core", "core-testing", "extra", "extra-testing", "multilib", "multilib-testing"}
    third_party: list[dict] = []
    for sec in order:
        if sec in skip:
            continue
        info = sections[sec]
        if sec == "custom" and not info["enabled"] and info["servers"] == ["file:///home/custompkgs"]:
            continue
        if sec == "repo-name" and not info["enabled"]:
            continue
        uri = info["servers"][0] if info["servers"] else (info["includes"][0] if info["includes"] else "")
        if not uri and not info["enabled"]:
            continue
        third_party.append({
            "id": sec,
            "name": sec,
            "uri": uri,
            "suite": "",
            "components": "",
            "enabled": info["enabled"],
            "protected": False,
            "file": sec,
        })

    current_url = ""
    current_label = ""
    try:
        for raw in open("/etc/pacman.d/mirrorlist", encoding="utf-8", errors="replace"):
            s = raw.strip()
            if s.startswith("Server"):
                m = re.match(r"^Server\s*=\s*(\S+)", s)
                if m:
                    current_url = m.group(1)
                    current_label = host_from_url(current_url)
                    break
    except OSError:
        pass

    return official, third_party, {"url": current_url, "label": current_label}


def get_flatpak_info() -> dict:
    if not shutil.which("flatpak"):
        return {"installed": False, "remotes": []}
    remotes: list[dict] = []
    try:
        p = subprocess.run(
            ["flatpak", "remotes", "--show-disabled", "--columns=name,title,url,options"],
            capture_output=True, text=True, timeout=10,
        )
        seen: set[tuple[str, str]] = set()
        for line in p.stdout.splitlines():
            parts = line.split("\t")
            if not parts or not parts[0].strip():
                continue
            name = parts[0].strip()
            title = parts[1].strip() if len(parts) > 1 and parts[1].strip() else name
            url = parts[2].strip() if len(parts) > 2 else ""
            opts = parts[3].strip().lower() if len(parts) > 3 else ""
            scope = "user" if "user" in opts else "system"
            enabled = "disabled" not in opts
            if (name, scope) in seen:
                continue
            seen.add((name, scope))
            remotes.append({
                "name": name,
                "title": title,
                "url": url,
                "scope": scope,
                "enabled": enabled,
                "protected": False,
            })
    except Exception:
        pass
    return {"installed": True, "remotes": remotes}


def cmd_list() -> None:
    distro = detect_distro()
    if distro == "debian":
        official, third_party, current_mirror = parse_debian_sources()
    else:
        official, third_party, current_mirror = parse_arch_repos()

    payload = {
        "distro": distro,
        "official": official,
        "third_party": third_party,
        "flatpak": get_flatpak_info(),
        "current_mirror": current_mirror,
    }
    print(json.dumps(payload, ensure_ascii=False))


def detect_country(override: str = "") -> str:
    if override and re.match(r"^[A-Za-z]{2}$", override.strip()):
        return override.strip().upper()
    for url in ("https://ipinfo.io/country", "https://ifconfig.co/country-iso"):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=2.5) as resp:
                code = resp.read(16).decode("utf-8", "ignore").strip().upper()
                if re.match(r"^[A-Z]{2}$", code):
                    return code
        except Exception:
            continue
    return ""


def probe_http(probe_url: str, require_prefix: bytes | None = None, timeout: float = 4.5) -> tuple[float, float, float] | None:
    """Returns (latency_ms, speed_mbps, total_ms) or None on error."""
    t0 = time.monotonic()
    try:
        req = urllib.request.Request(probe_url, headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if getattr(resp, "status", 200) >= 400:
                return None
            first = resp.read(8192)
            t_first = time.monotonic()
            if not first:
                return None
            if require_prefix and not first.startswith(require_prefix):
                return None
            total_bytes = len(first)
            while total_bytes < 2 * 1024 * 1024:
                chunk = resp.read(65536)
                if not chunk:
                    break
                total_bytes += len(chunk)
            t_end = time.monotonic()
    except Exception:
        return None

    latency_ms = max(1.0, (t_first - t0) * 1000.0)
    total_s = max(0.002, t_end - t0)
    total_ms = total_s * 1000.0
    # Throughput in MB/s (decimal megabytes/sec, easy to read cleanly)
    speed_mbs = (total_bytes / 1_000_000.0) / total_s
    return round(latency_ms, 1), round(speed_mbs, 2), total_ms


def arch_candidates(country: str) -> list[dict]:
    cands: list[dict] = []
    seen_urls: set[str] = set()

    # Keep current active top mirror if any so we can badge is_current accurately
    current_urls: set[str] = set()
    existing_mirrors: list[str] = []
    try:
        for raw in open("/etc/pacman.d/mirrorlist", encoding="utf-8", errors="replace"):
            m = re.match(r"^Server\s*=\s*(\S+)", raw.strip())
            if m:
                u = m.group(1)
                if not current_urls:
                    current_urls.add(u)
                existing_mirrors.append(u)
    except OSError:
        pass

    try:
        req = urllib.request.Request("https://archlinux.org/mirrors/status/json/", headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=6.0) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
        mirrors = [
            m for m in data.get("urls", [])
            if m.get("protocol") == "https"
            and m.get("active") is True
            and (m.get("completion_pct") or 0) >= 0.95
            and m.get("url")
        ]

        local_m = [m for m in mirrors if country and m.get("country_code") == country]
        # Prefer low score and fast delay from Arch status feed
        local_m.sort(key=lambda m: (m.get("score") if m.get("score") is not None else 999.0))
        global_m = [m for m in mirrors if m not in local_m]
        global_m.sort(key=lambda m: (m.get("score") if m.get("score") is not None else 999.0))

        pool = local_m[:10] + global_m[:12]
        for m in pool:
            base = m["url"].rstrip("/") + "/"
            server_line = base + "$repo/os/$arch"
            if server_line in seen_urls:
                continue
            seen_urls.add(server_line)
            cands.append({
                "url": base,
                "server_line": server_line,
                "probe_url": base + "core/os/x86_64/core.db",
                "label": host_from_url(base),
                "country": m.get("country_code") or m.get("country") or "Global",
                "is_current": server_line in current_urls,
            })
            if len(cands) >= 18:
                break
    except Exception:
        pass

    for u in existing_mirrors[:12]:
        if u in seen_urls or not u.startswith("https://"):
            continue
        seen_urls.add(u)
        base = u.replace("$repo/os/$arch", "").rstrip("/") + "/"
        cands.append({
            "url": base,
            "server_line": u,
            "probe_url": base + "core/os/x86_64/core.db",
            "label": host_from_url(base),
            "country": "",
            "is_current": u in current_urls,
        })
    return cands


DEBIAN_MIRRORS = [
    ("https://deb.debian.org/debian", "Global CDN (deb.debian.org)", "CDN"),
    ("https://debian.c3sl.ufpr.br/debian", "UFPR (Curitiba, BR)", "BR"),
    ("https://debian.pop-sc.rnp.br/debian", "RNP (PoP-SC, BR)", "BR"),
    ("https://ftp.br.debian.org/debian", "Debian Brazil (ftp.br)", "BR"),
    ("https://mirrors.kernel.org/debian", "Kernel.org (US)", "US"),
    ("https://ftp.us.debian.org/debian", "Debian US (ftp.us)", "US"),
    ("https://mirrors.ocf.berkeley.edu/debian", "UC Berkeley OCF (US)", "US"),
    ("https://mirror.csclub.uwaterloo.ca/debian", "UWaterloo CSClub (CA)", "CA"),
    ("https://ftp.de.debian.org/debian", "Debian Germany (ftp.de)", "DE"),
    ("https://ftp.fr.debian.org/debian", "Debian France (ftp.fr)", "FR"),
    ("https://ftp.uk.debian.org/debian", "Debian UK (ftp.uk)", "GB"),
    ("https://ftp.nl.debian.org/debian", "Debian Netherlands (ftp.nl)", "NL"),
    ("https://mirror.init7.net/debian", "Init7 (CH)", "CH"),
    ("https://ftp.es.debian.org/debian", "Debian Spain (ftp.es)", "ES"),
    ("https://ftp.it.debian.org/debian", "Debian Italy (ftp.it)", "IT"),
    ("https://ftp.jp.debian.org/debian", "Debian Japan (ftp.jp)", "JP"),
    ("https://ftp.au.debian.org/debian", "Debian Australia (ftp.au)", "AU"),
    ("https://mirror.sg.gs/debian", "SG.GS (Singapore)", "SG"),
]


def debian_candidates(country: str) -> list[dict]:
    codename = debian_codename()
    _, _, cur = parse_debian_sources()
    cur_url = (cur.get("url") or "").rstrip("/")

    entries = list(DEBIAN_MIRRORS)
    if cur_url and all(u.rstrip("/") != cur_url for u, _, _ in entries):
        entries.insert(0, (cur_url, f"Current ({host_from_url(cur_url)})", country or ""))

    # Prioritize detected country + CDN + US/EU fallbacks
    def prio(item):
        u, _, c = item
        if cur_url and u.rstrip("/") == cur_url:
            return (0, c)
        if country and c == country:
            return (1, c)
        if c == "CDN":
            return (2, c)
        if c in ("US", "DE", "NL", "FR"):
            return (3, c)
        return (4, c)

    entries.sort(key=prio)
    cands: list[dict] = []
    seen: set[str] = set()
    for url, label, cc in entries[:16]:
        u = url.rstrip("/")
        if u in seen:
            continue
        seen.add(u)
        cands.append({
            "url": u,
            "server_line": u,
            "probe_url": f"{u}/dists/{codename}/InRelease",
            "label": label,
            "country": cc,
            "is_current": bool(cur_url and u == cur_url),
        })
    return cands


def cmd_benchmark(country_override: str = "") -> None:
    distro = detect_distro()
    country = detect_country(country_override)
    cands = debian_candidates(country) if distro == "debian" else arch_candidates(country)
    total = len(cands)
    if total == 0:
        print(json.dumps({
            "distro": distro, "country": country, "tested_count": 0, "mirrors": []
        }))
        return

    req_prefix = b"-----BEGIN PGP SIGNED MESSAGE-----" if distro == "debian" else None
    results: list[dict] = []
    done = 0

    with ThreadPoolExecutor(max_workers=8) as pool:
        fut_map = {
            pool.submit(probe_http, c["probe_url"], req_prefix, 4.5): c
            for c in cands
        }
        for fut in as_completed(fut_map):
            c = fut_map[fut]
            done += 1
            sys.stderr.write(f"PROGRESS\t{done}\t{total}\t{c['label']}\n")
            sys.stderr.flush()
            try:
                res = fut.result()
            except Exception:
                res = None
            if res is None:
                continue
            latency_ms, speed_mbps, total_ms = res
            results.append({
                "url": c["url"],
                "server_line": c["server_line"],
                "label": c["label"],
                "country": c["country"],
                "latency_ms": latency_ms,
                "speed_mbps": speed_mbps,
                "total_ms": round(total_ms, 1),
                "is_current": c["is_current"],
            })

    # Rank by total transfer time ascending, then higher speed descending
    results.sort(key=lambda r: (r["total_ms"], -r["speed_mbps"], r["latency_ms"]))
    payload = {
        "distro": distro,
        "country": country,
        "tested_count": total,
        "mirrors": results[:10],
    }
    print(json.dumps(payload, ensure_ascii=False))


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "list":
        cmd_list()
        return 0
    if cmd == "benchmark-mirrors":
        country = sys.argv[2] if len(sys.argv) > 2 else ""
        cmd_benchmark(country)
        return 0
    sys.stderr.write("Usage: repo-helper.py {list|benchmark-mirrors [country]}\n")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
