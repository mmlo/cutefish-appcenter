#!/bin/bash
# SPDX-FileCopyrightText: 2026 Cutefish Arch Contributors
# SPDX-License-Identifier: BSD-3-Clause
#
# Cutefish App Center — macOS (Reef / Homebrew Cask) helper
# Searches Homebrew's public Cask JSON API, filters for Intel x86_64 / Universal
# macOS apps, installs .app bundles into /Applications (or launches .pkg via Reef),
# and tracks installed macOS apps & updates.

set -euo pipefail

CMD="${1:-}"
ARG2="${2:-}"

STATE_DIR="$HOME/.local/share/cutefish-macos"
STATE_FILE="$STATE_DIR/installed.json"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/cutefish/appcenter"
RAW_INDEX="$CACHE_DIR/brew-casks-raw.json"
COMPACT_INDEX="$CACHE_DIR/brew-casks-index-v2.json"
ETAG_FILE="$CACHE_DIR/brew-casks.etag"
CASK_API_ALL="https://formulae.brew.sh/api/cask.json"
CASK_API_ONE="https://formulae.brew.sh/api/cask"
HDIUTIL="/usr/lib/cutefish-reef/usr/bin/hdiutil"
PKG_INSTALLER="/usr/libexec/cutefish-reef/reef-install-package"
APPS_DIR="/Applications"

mkdir -p "$STATE_DIR" "$CACHE_DIR"

valid_token() {
    local t="$1"
    [[ -n "$t" && "$t" =~ ^[a-z0-9@._+-]+$ && "$t" != *..* && "$t" != -* ]]
}

ensure_index() {
    local max_age=86400
    local need_fetch=0
    if [ ! -s "$COMPACT_INDEX" ]; then
        need_fetch=1
    else
        local now mtime
        now=$(date +%s)
        mtime=$(stat -c %Y "$COMPACT_INDEX" 2>/dev/null || echo 0)
        if [ $((now - mtime)) -gt "$max_age" ]; then
            need_fetch=1
        fi
    fi

    if [ "$need_fetch" -eq 1 ]; then
        local tmp="$RAW_INDEX.tmp"
        local curl_args=(-fsSL --compressed --connect-timeout 10 --max-time 60 -A "CutefishAppCenter/2.0")
        if [ -f "$ETAG_FILE" ] && [ -s "$COMPACT_INDEX" ]; then
            curl_args+=(--etag-compare "$ETAG_FILE")
        fi
        curl_args+=(--etag-save "$ETAG_FILE.tmp" -o "$tmp" "$CASK_API_ALL")

        if curl "${curl_args[@]}" 2>/dev/null; then
            if [ -s "$tmp" ]; then
                mv -f "$tmp" "$RAW_INDEX"
                [ -f "$ETAG_FILE.tmp" ] && mv -f "$ETAG_FILE.tmp" "$ETAG_FILE"
                build_compact_index
                rm -f "$RAW_INDEX"
            else
                rm -f "$tmp" "$ETAG_FILE.tmp"
                # 304 Not Modified — touch compact index so TTL resets
                [ -s "$COMPACT_INDEX" ] && touch "$COMPACT_INDEX"
            fi
        else
            rm -f "$tmp" "$ETAG_FILE.tmp"
            if [ ! -s "$COMPACT_INDEX" ]; then
                echo "Could not reach Homebrew Cask catalog (check your internet connection)." >&2
                return 1
            fi
        fi
    fi
}

build_compact_index() {
    python3 - "$RAW_INDEX" "$COMPACT_INDEX" <<'PY'
import json, os, sys

raw_path, out_path = sys.argv[1], sys.argv[2]
INTEL_NEWEST = ("golden_gate", "tahoe")
INTEL_FALLBACK = ("golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur", "catalina")

def is_arm64_only(dep):
    if not isinstance(dep, dict):
        return False
    arch = dep.get("arch")
    if isinstance(arch, list) and arch:
        types = set()
        for a in arch:
            if isinstance(a, dict) and a.get("type"):
                types.add(a["type"])
            elif isinstance(a, str):
                types.add(a)
        if types and "intel" not in types and "x86_64" not in types:
            return True
    return False

def url_looks_arm64(url):
    if not isinstance(url, str):
        return False
    u = url.lower()
    return (any(t in u for t in ("arm64", "aarch64", "apple-silicon", "apple_silicon", "applesilicon"))
            and not any(t in u for t in ("universal", "x86_64", "x64", "intel")))

def merge_variation(cask, v):
    merged = dict(cask)
    for k in ("url", "version", "sha256", "artifacts", "depends_on"):
        if k in v:
            merged[k] = v[k]
    return merged

def pick_intel_variation(cask):
    variations = cask.get("variations") or {}
    if not isinstance(variations, dict) or not variations:
        return cask
    # 1. On newest macOS releases, only apply an Intel override if it actually
    #    differs from arm64_<rel> (i.e. split-arch cask, NOT a legacy OS downgrade).
    for rel in INTEL_NEWEST:
        v = variations.get(rel)
        if not isinstance(v, dict):
            continue
        arm_v = variations.get("arm64_" + rel)
        if isinstance(arm_v, dict) and arm_v.get("url") == v.get("url") and arm_v.get("version") == v.get("version"):
            continue
        return merge_variation(cask, v)
    # 2. Only fall back to older macOS releases if top-level is ARM64-only.
    if is_arm64_only(cask.get("depends_on")) or url_looks_arm64(cask.get("url")):
        for rel in INTEL_FALLBACK:
            v = variations.get(rel)
            if not isinstance(v, dict):
                continue
            cand = merge_variation(cask, v)
            if not is_arm64_only(cand.get("depends_on")) and not url_looks_arm64(cand.get("url")):
                return cand
    return cask

def extract_targets(artifacts):
    apps = []
    has_pkg = False
    if not isinstance(artifacts, list):
        return apps, has_pkg
    for art in artifacts:
        if not isinstance(art, dict):
            continue
        if "app" in art and isinstance(art["app"], list):
            for item in art["app"]:
                if isinstance(item, str) and item.endswith(".app"):
                    apps.append(os.path.basename(item))
                elif isinstance(item, dict) and isinstance(item.get("target"), str):
                    t = os.path.basename(item["target"])
                    if t.endswith(".app"):
                        apps.append(t)
        if "pkg" in art and isinstance(art["pkg"], list) and art["pkg"]:
            has_pkg = True
    return apps, has_pkg

with open(raw_path, "r", encoding="utf-8") as f:
    casks = json.load(f)

compact = []
for c in casks:
    if not isinstance(c, dict):
        continue
    if c.get("disabled") or c.get("deprecated"):
        continue
    tok = c.get("token") or ""
    if not tok or tok.startswith("font-"):
        continue
    eff = pick_intel_variation(c)
    if is_arm64_only(eff.get("depends_on")) or url_looks_arm64(eff.get("url")):
        continue
    url = eff.get("url") or ""
    if not isinstance(url, str) or not url.startswith(("http://", "https://")):
        continue
    apps, has_pkg = extract_targets(eff.get("artifacts"))
    if not apps and not has_pkg:
        continue
    names = c.get("name") or []
    display = names[0] if isinstance(names, list) and names else tok
    ver = str(eff.get("version") or c.get("version") or "latest")
    desc = str(c.get("desc") or "").replace("\n", " ").strip()
    compact.append({
        "t": tok,
        "n": display,
        "v": ver,
        "d": desc,
        "a": apps,
    })

tmp = out_path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(compact, f, separators=(",", ":"))
os.replace(tmp, out_path)
PY
}

case "$CMD" in
    search)
        QUERY="$ARG2"
        ensure_index
        python3 - "$COMPACT_INDEX" "$STATE_FILE" "$APPS_DIR" "$QUERY" <<'PY'
import json, os, sys

idx_path, state_path, apps_dir, query = sys.argv[1:5]
q = query.strip().lower()
if len(q) == 1:
    sys.exit(0)

with open(idx_path, "r", encoding="utf-8") as f:
    casks = json.load(f)

installed_tokens = set()
if os.path.exists(state_path):
    try:
        installed_tokens.update(json.load(open(state_path)).keys())
    except Exception:
        pass

installed_apps = set()
if os.path.isdir(apps_dir):
    try:
        for entry in os.listdir(apps_dir):
            if entry.endswith(".app"):
                installed_apps.add(entry.lower())
    except Exception:
        pass

if not q:
    # Curated featured list prioritizing official cutefish.org/reef/apps tested apps
    FEATURED = [
        ("ghostty",     "★ Platinum"),
        ("netnewswire", "★ Platinum"),
        ("keka",        "★ Gold"),
        ("iina",        "★ Gold"),
        ("hex-fiend",   "★ Verified"),
        ("itsycal",     "★ Silver"),
        ("sloth",       "★ Silver"),
        ("telegram",    "★ Bronze"),
        ("omnifocus",   "★ Bronze"),
        ("skim",        ""),
        ("imageoptim",  ""),
        ("cyberduck",   ""),
        ("rectangle",   ""),
        ("transmission",""),
    ]
    by_tok = {c["t"]: c for c in casks}
    results = []
    for tok, badge in FEATURED:
        if tok in by_tok:
            item = dict(by_tok[tok])
            if badge:
                item["d"] = f"[{badge}] {item['d']}" if item["d"] else f"[{badge}]"
            results.append(item)
else:
    matches = []
    for c in casks:
        tok = c["t"]
        name = c["n"]
        desc = c["d"]
        tl = tok.lower()
        nl = name.lower()
        dl = desc.lower()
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
    results = [c for _, _, _, c in matches[:150]]

for c in results:
    tok = c["t"]
    ver = c["v"]
    name = c["n"]
    desc = c["d"]
    is_inst = (tok in installed_tokens) or any(a.lower() in installed_apps for a in c.get("a", []))
    tag = " [installed]" if is_inst else ""
    summary = f"{name} — {desc}" if desc and desc.lower() != name.lower() else name
    print(f"macos/{tok} {ver}{tag}")
    print(f"    {summary}")
PY
        ;;

    install|update)
        TOKEN="$ARG2"
        valid_token "$TOKEN" || { echo "Invalid macOS cask token: $TOKEN" >&2; exit 1; }
        [ -x /usr/bin/reef ] || { echo "Error: Cutefish Reef (/usr/bin/reef) is not installed." >&2; exit 1; }

        echo "==> Fetching Homebrew Cask metadata for '$TOKEN'..."
        python3 - "$TOKEN" "$CASK_API_ONE" "$STATE_FILE" "$APPS_DIR" "$HDIUTIL" "$PKG_INSTALLER" <<'PY'
import glob, json, os, plistlib, shutil, struct, subprocess, sys, tempfile, time, urllib.parse

token, api_base, state_path, apps_dir, hdiutil, pkg_installer = sys.argv[1:7]
INTEL_NEWEST = ("golden_gate", "tahoe")
INTEL_FALLBACK = ("golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur", "catalina")

def is_arm64_only(dep):
    if not isinstance(dep, dict):
        return False
    arch = dep.get("arch")
    if isinstance(arch, list) and arch:
        types = {a["type"] if isinstance(a, dict) else a for a in arch if a}
        if types and "intel" not in types and "x86_64" not in types:
            return True
    return False

def url_looks_arm64(url):
    if not isinstance(url, str):
        return False
    u = url.lower()
    return (any(t in u for t in ("arm64", "aarch64", "apple-silicon", "apple_silicon", "applesilicon"))
            and not any(t in u for t in ("universal", "x86_64", "x64", "intel")))

def merge_variation(cask, v):
    merged = dict(cask)
    for k in ("url", "version", "sha256", "artifacts", "depends_on"):
        if k in v:
            merged[k] = v[k]
    return merged

def run(cmd, check=True, capture=False):
    if capture:
        return subprocess.run(cmd, check=check, capture_output=True, text=True)
    return subprocess.run(cmd, check=check)

url_json = f"{api_base}/{urllib.parse.quote(token, safe='')}.json"
p = run(["curl", "-fsSL", "--compressed", "--connect-timeout", "10", "--max-time", "30",
         "-A", "CutefishAppCenter/2.0", url_json], check=False, capture=True)
if p.returncode != 0 or not p.stdout.strip():
    sys.stderr.write(f"Error: Cask '{token}' not found in Homebrew Cask catalog.\n")
    sys.exit(1)

cask = json.loads(p.stdout)
eff = dict(cask)
picked_rel = None
variations = cask.get("variations") or {}
if isinstance(variations, dict) and variations:
    for rel in INTEL_NEWEST:
        v = variations.get(rel)
        if not isinstance(v, dict):
            continue
        arm_v = variations.get("arm64_" + rel)
        if isinstance(arm_v, dict) and arm_v.get("url") == v.get("url") and arm_v.get("version") == v.get("version"):
            continue
        eff = merge_variation(cask, v)
        picked_rel = rel
        break
    if picked_rel is None and (is_arm64_only(cask.get("depends_on")) or url_looks_arm64(cask.get("url"))):
        for rel in INTEL_FALLBACK:
            v = variations.get(rel)
            if not isinstance(v, dict):
                continue
            cand = merge_variation(cask, v)
            if not is_arm64_only(cand.get("depends_on")) and not url_looks_arm64(cand.get("url")):
                eff = cand
                picked_rel = rel
                break
if picked_rel:
    print(f"==> Selected Intel x86_64 compatible release ({picked_rel}): v{eff.get('version')}")

dep = eff.get("depends_on") or {}
if isinstance(dep, dict):
    arch = dep.get("arch")
    if isinstance(arch, list) and arch:
        types = {a["type"] if isinstance(a, dict) else a for a in arch}
        if types and "intel" not in types and "x86_64" not in types:
            sys.stderr.write(f"Error: '{token}' is Apple Silicon (ARM64) only and cannot run on x86_64 Reef.\n")
            sys.exit(1)

dl_url = eff.get("url") or ""
if not dl_url.startswith(("http://", "https://")):
    sys.stderr.write(f"Error: No valid download URL for '{token}'.\n")
    sys.exit(1)

names = cask.get("name") or []
display_name = names[0] if isinstance(names, list) and names else token
version = str(eff.get("version") or cask.get("version") or "latest")
desc = str(cask.get("desc") or "").strip()

app_artifacts = []
pkg_artifacts = []
for art in (eff.get("artifacts") or []):
    if not isinstance(art, dict):
        continue
    if "app" in art and isinstance(art["app"], list):
        for item in art["app"]:
            if isinstance(item, str) and item.endswith(".app"):
                app_artifacts.append((item, os.path.basename(item)))
            elif isinstance(item, dict) and isinstance(item.get("target"), str):
                app_artifacts.append((item.get("source") or item["target"], os.path.basename(item["target"])))
    if "pkg" in art and isinstance(art["pkg"], list):
        for item in art["pkg"]:
            if isinstance(item, str) and item.endswith(".pkg"):
                pkg_artifacts.append(item)

if not app_artifacts and not pkg_artifacts:
    sys.stderr.write(f"Error: Cask '{token}' does not contain a macOS .app or .pkg artifact.\n")
    sys.exit(1)

def check_x86_64_macho(app_bundle):
    plist_path = os.path.join(app_bundle, "Contents", "Info.plist")
    if not os.path.isfile(plist_path):
        return True, "unknown"
    try:
        with open(plist_path, "rb") as f:
            pl = plistlib.load(f)
        exe = pl.get("CFBundleExecutable")
        if not exe:
            return True, "unknown"
        bin_path = os.path.join(app_bundle, "Contents", "MacOS", exe)
        if not os.path.isfile(bin_path):
            return True, "unknown"
        with open(bin_path, "rb") as f:
            hdr = f.read(4096)
        if len(hdr) < 8:
            return True, "script"
        magic = struct.unpack(">I", hdr[:4])[0]
        # Little-endian 64-bit Mach-O (0xcffaedfe in big-endian bytes == 0xfeedfacf LE)
        if magic == 0xcffaedfe:
            cputype = struct.unpack("<I", hdr[4:8])[0]
            if cputype == 0x01000007:
                return True, "x86_64"
            if cputype == 0x0100000c:
                return False, "arm64-only"
        # Universal Fat Mach-O (0xcafebabe or 0xcafebabf)
        if magic in (0xcafebabe, 0xcafebabf):
            nfat = struct.unpack(">I", hdr[4:8])[0]
            cputypes = []
            step = 20 if magic == 0xcafebabe else 32
            for i in range(min(nfat, 16)):
                off = 8 + i * step
                if off + 4 <= len(hdr):
                    cputypes.append(struct.unpack(">I", hdr[off:off+4])[0])
            if 0x01000007 in cputypes:
                return True, "universal (x86_64 + arm64)" if 0x0100000c in cputypes else "x86_64"
            if 0x0100000c in cputypes:
                return False, "arm64-only"
        return True, "other"
    except Exception:
        return True, "unknown"

tmp_dir = tempfile.mkdtemp(prefix=f"cutefish-reef-{token}-")
mount_point = None
try:
    parsed = urllib.parse.urlparse(dl_url)
    fname = os.path.basename(urllib.parse.unquote(parsed.path)) or f"{token}.download"
    dl_path = os.path.join(tmp_dir, fname)

    print(f"==> Downloading {display_name} ({version})...")
    print(f"    {dl_url}")
    sys.stdout.flush()
    run(["curl", "-fsSL", "--connect-timeout", "15", "--max-time", "600",
         "-A", "CutefishAppCenter/2.0", "-o", dl_path, dl_url])

    low = fname.lower()
    extract_dir = os.path.join(tmp_dir, "extracted")
    os.makedirs(extract_dir, exist_ok=True)
    search_root = extract_dir

    if low.endswith(".dmg"):
        print("==> Mounting macOS disk image (.dmg)...")
        sys.stdout.flush()
        mounted = False
        if os.path.isfile(hdiutil):
            mp = run([hdiutil, "attach", dl_path], check=False, capture=True)
            if mp.returncode == 0:
                for line in mp.stdout.splitlines():
                    parts = [x.strip() for x in line.split("\t") if x.strip()]
                    if parts and os.path.isdir(parts[-1]):
                        mount_point = parts[-1]
                        search_root = mount_point
                        mounted = True
                        break
        if not mounted:
            print("    Falling back to archive extraction (7z)...")
            sys.stdout.flush()
            if shutil.which("7z"):
                run(["7z", "x", "-y", f"-o{extract_dir}", dl_path])
            elif shutil.which("bsdtar"):
                run(["bsdtar", "-xf", dl_path, "-C", extract_dir])
            else:
                sys.stderr.write("Error: Could not mount or extract .dmg image.\n")
                sys.exit(1)
    elif low.endswith(".pkg"):
        print("==> Launching Reef macOS package installer (.pkg)...")
        sys.stdout.flush()
        if not os.path.isfile(pkg_installer):
            sys.stderr.write("Error: reef-install-package not found.\n")
            sys.exit(1)
        run([pkg_installer, dl_path])
        # Track package install in state
        state = {}
        if os.path.exists(state_path):
            try: state = json.load(open(state_path))
            except Exception: pass
        state[token] = {
            "name": display_name,
            "version": version,
            "desc": desc,
            "app_name": "",
            "installed_at": int(time.time()),
        }
        with open(state_path, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2)
        print(f"==> Installed {display_name} ({version}).")
        sys.exit(0)
    elif low.endswith((".zip", ".tar.gz", ".tgz", ".tar.bz2", ".tbz2", ".tar.xz", ".txz")):
        print(f"==> Extracting {fname}...")
        sys.stdout.flush()
        if shutil.which("bsdtar"):
            run(["bsdtar", "-xf", dl_path, "-C", extract_dir])
        elif low.endswith(".zip") and shutil.which("unzip"):
            run(["unzip", "-q", "-o", dl_path, "-d", extract_dir])
        else:
            run(["tar", "-xf", dl_path, "-C", extract_dir])
    else:
        # Unknown extension — try bsdtar or hdiutil
        if shutil.which("bsdtar"):
            res = run(["bsdtar", "-xf", dl_path, "-C", extract_dir], check=False)
            if res.returncode != 0 and os.path.isfile(hdiutil):
                mp = run([hdiutil, "attach", dl_path], check=False, capture=True)
                if mp.returncode == 0:
                    for line in mp.stdout.splitlines():
                        parts = [x.strip() for x in line.split("\t") if x.strip()]
                        if parts and os.path.isdir(parts[-1]):
                            mount_point = parts[-1]
                            search_root = mount_point
                            break

    # Locate .app bundle(s)
    found_apps = []
    for src_rel, target_name in app_artifacts:
        direct = os.path.join(search_root, src_rel)
        if os.path.isdir(direct):
            found_apps.append((direct, target_name))
            continue
        # Search recursively up to depth 3
        for root, dirs, _ in os.walk(search_root):
            rel_depth = os.path.relpath(root, search_root).count(os.sep)
            if rel_depth > 3:
                dirs[:] = []
                continue
            for d in list(dirs):
                if d == os.path.basename(src_rel) or d == target_name:
                    found_apps.append((os.path.join(root, d), target_name))
                    dirs.remove(d)
                    break

    if not found_apps:
        # Fallback: pick top-level *.app bundles
        for root, dirs, _ in os.walk(search_root):
            rel_depth = os.path.relpath(root, search_root).count(os.sep)
            if rel_depth > 2:
                dirs[:] = []
                continue
            for d in list(dirs):
                if d.endswith(".app") and not d.startswith("."):
                    found_apps.append((os.path.join(root, d), d))
                    dirs.remove(d)

    if not found_apps and pkg_artifacts:
        for pkg_rel in pkg_artifacts:
            for root, _, files in os.walk(search_root):
                if os.path.basename(pkg_rel) in files:
                    pkg_full = os.path.join(root, os.path.basename(pkg_rel))
                    print(f"==> Launching Reef installer for {os.path.basename(pkg_rel)}...")
                    sys.stdout.flush()
                    run([pkg_installer, pkg_full])
                    sys.exit(0)

    if not found_apps:
        sys.stderr.write(f"Error: Could not find any .app bundle inside downloaded archive for '{token}'.\n")
        sys.exit(1)

    installed_names = []
    for src_app, target_name in found_apps:
        if "/" in target_name or ".." in target_name or not target_name.endswith(".app"):
            continue
        ok_arch, arch_desc = check_x86_64_macho(src_app)
        print(f"==> Verified {target_name} architecture: {arch_desc}")
        sys.stdout.flush()
        if not ok_arch:
            sys.stderr.write(
                f"Error: {target_name} ({version}) only contains an Apple Silicon (ARM64) binary.\n"
                f"Cutefish Reef on x86_64 requires an Intel (x86_64) or Universal macOS app.\n"
            )
            sys.exit(1)

        dest_app = os.path.join(apps_dir, target_name)
        print(f"==> Installing {target_name} into {apps_dir}...")
        sys.stdout.flush()
        if os.path.exists(dest_app):
            shutil.rmtree(dest_app)
        run(["cp", "-a", src_app, dest_app])
        installed_names.append(target_name)

    state = {}
    if os.path.exists(state_path):
        try: state = json.load(open(state_path))
        except Exception: pass
    state[token] = {
        "name": display_name,
        "version": version,
        "desc": desc,
        "app_name": installed_names[0],
        "apps": installed_names,
        "installed_at": int(time.time()),
    }
    with open(state_path, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2)

    print(f"==> Successfully installed {display_name} ({version}) in {apps_dir}/{installed_names[0]}")
    print("    You can launch it from the Launcher or double-click it in /Applications.")

    # Quick non-fatal Reef compatibility check so user immediately knows if any macOS symbols are missing
    dest_first = os.path.join(apps_dir, installed_names[0])
    chk = run(["/usr/bin/reef", "--list-missing", dest_first], check=False, capture=True)
    summary_line = ""
    for line in (chk.stdout + "\n" + chk.stderr).splitlines():
        if "summary:" in line.lower():
            summary_line = line.strip()
            break
    if chk.returncode == 0 and ("0 absent libraries, 0 strong symbols" in summary_line or not summary_line):
        print("==> Reef compatibility check: OK (all required macOS symbols available)")
    elif summary_line:
        print(f"==> Reef 0.1 compatibility notice: {summary_line}")
        print("    Note: Some macOS APIs used by this app may not be supported in Reef 0.1 yet.")
finally:
    if mount_point and os.path.isfile(hdiutil):
        subprocess.run([hdiutil, "detach", mount_point], capture_output=True)
    shutil.rmtree(tmp_dir, ignore_errors=True)
PY
        ;;

    remove)
        TARGET="$ARG2"
        [ -n "$TARGET" ] || { echo "Missing macOS app ID to remove" >&2; exit 1; }
        python3 - "$TARGET" "$STATE_FILE" "$APPS_DIR" <<'PY'
import json, os, shutil, sys

target, state_path, apps_dir = sys.argv[1:4]
state = {}
if os.path.exists(state_path):
    try: state = json.load(open(state_path))
    except Exception: pass

def safe_remove_app(app_name):
    if not app_name or "/" in app_name or ".." in app_name or not app_name.endswith(".app"):
        raise ValueError(f"Unsafe app bundle name: {app_name}")
    full = os.path.join(apps_dir, app_name)
    if os.path.exists(full):
        print(f"==> Removing {full}...")
        shutil.rmtree(full)
        return True
    return False

removed = False
if target.startswith("app:"):
    app_name = target[4:]
    removed = safe_remove_app(app_name)
    # Also prune any matching cask entry in state
    for tok in list(state.keys()):
        entry = state[tok]
        apps = entry.get("apps") or ([entry.get("app_name")] if entry.get("app_name") else [])
        if app_name in apps:
            del state[tok]
elif target in state:
    entry = state[target]
    apps = entry.get("apps") or ([entry.get("app_name")] if entry.get("app_name") else [])
    for a in apps:
        if a and safe_remove_app(a):
            removed = True
    del state[target]
else:
    # Fallback: check if target matches a .app name directly
    cand = target if target.endswith(".app") else target + ".app"
    if os.path.isdir(os.path.join(apps_dir, cand)):
        removed = safe_remove_app(cand)

with open(state_path, "w", encoding="utf-8") as f:
    json.dump(state, f, indent=2)

if not removed:
    print(f"Note: App bundle for '{target}' was already removed.")
else:
    print(f"==> Uninstalled '{target}'.")
PY
        ;;

    list-installed)
        [ -x /usr/bin/reef ] || exit 0
        python3 - "$STATE_FILE" "$APPS_DIR" <<'PY'
import json, os, plistlib, sys

state_path, apps_dir = sys.argv[1:3]
state = {}
if os.path.exists(state_path):
    try: state = json.load(open(state_path))
    except Exception: pass

def read_bundle_info(app_path):
    fallback_name = os.path.basename(app_path)[:-4]
    plist_path = os.path.join(app_path, "Contents", "Info.plist")
    if not os.path.isfile(plist_path):
        return fallback_name, "macOS"
    try:
        with open(plist_path, "rb") as f:
            pl = plistlib.load(f)
        name = pl.get("CFBundleDisplayName") or pl.get("CFBundleName") or fallback_name
        ver = pl.get("CFBundleShortVersionString") or pl.get("CFBundleVersion") or "macOS"
        return str(name), str(ver)
    except Exception:
        return fallback_name, "macOS"

seen_apps = set()
# 1. Tracked Homebrew Casks installed via App Center
for tok, info in sorted(state.items()):
    apps = info.get("apps") or ([info.get("app_name")] if info.get("app_name") else [])
    existing = [a for a in apps if a and os.path.isdir(os.path.join(apps_dir, a))]
    if not existing:
        continue
    for a in existing:
        seen_apps.add(a.lower())
    name = info.get("name") or tok
    ver = info.get("version") or "macOS"
    print(f"macos\t{tok}\t{ver}\t{name}")

# 2. Manually installed .app bundles in /Applications
if os.path.isdir(apps_dir):
    for entry in sorted(os.listdir(apps_dir)):
        if not entry.endswith(".app") or entry.startswith("."):
            continue
        if entry.lower() in seen_apps:
            continue
        full = os.path.join(apps_dir, entry)
        if not os.path.isdir(full):
            continue
        name, ver = read_bundle_info(full)
        print(f"macos\tapp:{entry}\t{ver}\t{name}")
PY
        ;;

    check-updates)
        [ -x /usr/bin/reef ] || exit 0
        [ -s "$STATE_FILE" ] || exit 0
        ensure_index >/dev/null 2>&1 || exit 0
        python3 - "$COMPACT_INDEX" "$STATE_FILE" "$APPS_DIR" <<'PY'
import json, os, sys

idx_path, state_path, apps_dir = sys.argv[1:4]
try:
    state = json.load(open(state_path))
    if not state:
        sys.exit(0)
    casks = {c["t"]: c["v"] for c in json.load(open(idx_path))}
except Exception:
    sys.exit(0)

for tok, info in sorted(state.items()):
    apps = info.get("apps") or ([info.get("app_name")] if info.get("app_name") else [])
    if not any(a and os.path.isdir(os.path.join(apps_dir, a)) for a in apps):
        continue
    old_v = str(info.get("version") or "")
    new_v = str(casks.get(tok) or "")
    if old_v and new_v and old_v != new_v and new_v != "latest":
        print(f"macos\t{tok}\t{old_v}\t{new_v}")
PY
        ;;

    *)
        echo "Usage: reef-helper.sh {search|install|update|remove|list-installed|check-updates} [arg]" >&2
        exit 1
        ;;
esac
