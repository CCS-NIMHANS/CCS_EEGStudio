#!/usr/bin/env python3
"""Licence and privacy gate for CCS EEG Studio.

Runs in CI, in scripts/preflight_release.sh and as a pre-commit hook. Exit code 1 = do not commit or release.
Local only: `git config ccs.privateTerms <file outside the repository>` also checks a private list of names.
The list itself must never be committed, and matches are reported by file name only.
"""
import json, os, re, struct, subprocess, sys, zlib

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True, check=True).stdout.strip()
os.chdir(ROOT)
problems = []
def bad(what, where): problems.append(f"{what}: {where}")

RECORDING = re.compile(r"\.(fif|npy|npz|edf|bdf|gdf|set|fdt|vhdr|vmrk|eeg|cnt|xdf|orb|mat|edat2|erpavg|erptrl|erpclean|ccserp|ccsanalysis)$|\.ccseeg\.json$", re.I)
METAMAPS = re.compile(r"metamaps", re.I)
BUILD = re.compile(r"(^|/)(target|build|\.dart_tool|__pycache__)/|\.(rlib|rmeta|o|dylib|dll|so|exe|dmg|deb|rpm|msix|p12|p8|pem|key)$", re.I)
HOME = re.compile(r"/Users/(?!username\b|runner\b|Shared\b)[A-Za-z0-9._-]+|/home/(?!user\b|runner\b|username\b|\*|\$)[a-z][A-Za-z0-9._-]+/|C:\\\\?Users\\\\?(?!username\b|runner)[A-Za-z0-9]+")
COPYLEFT = re.compile(r"SPDX-License-Identifier:\s*(A?GPL|LGPL|CC-BY-NC|PolyForm)|GNU (AFFERO |LESSER )?GENERAL PUBLIC LICENSE|PolyForm Noncommercial", re.I)
REMOVED = re.compile(r"fn gedai(_per_band|_pit_threshold)?\(|fn sensai_basic|gram_matrix_avref|fn r?asr_(calibrate|process)\b|fn clean_asr|fn yulewalk\w*\(|fn wica\w*\(|fn ddencmp\w*\(|fn icanclean\w*\(|fn fei\(")
GPL_PORT = re.compile(
    r"\b(port(ed)? (of|from)|copied from|adapted from|translated from|mirror(s|ed|ing)?|matching|Source:)\b[^\n]{0,60}\b(Brainstorm|FieldTrip|MICROSTATELAB|MetaMaps_2023_06|accs_splint2|bctpy|Unfold(?!Sim))\b",
    re.I,
)
ORBIT_CODE = re.compile(r"\b(Orbit_Algorithm|orb_extract|neuroyukti\.com)\b|C ABI[^\n]*ORBIT", re.I)
ORIGIN = re.compile(r"\b(port(ed)? (of|from)|adapted from|translated from|vendored (from|copy)|line[- ]by[- ]line|derived from the .{0,40}(code|source)|follows the .{0,40}(implementation|source|package))\b", re.I)
SOURCE = re.compile(r"Source:\s*([^\n(]+?)\s*\(([^)\n]+)\)")
CODE = (".rs", ".dart", ".py", ".swift", ".cc", ".cpp", ".h", ".sh", ".ps1")
# Large files must be named here, with their licence in THIRD_PARTY_NOTICES.md.
LARGE_OK = {"bridge/vendor/ccs_algorithm/src/resources/fsaverage_1005_roi.json.gz",
            "bridge/vendor/ccs_ica/data/netICL.bin"}
CRATE_OK = {"MIT", "MIT-0", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib", "0BSD", "Unlicense", "Unicode-3.0", "CC0-1.0", "BSL-1.0"}
DART_OK = {"MIT", "BSD", "BSD-2-Clause", "BSD-3-Clause", "BSD-3-Clause (Flutter/Dart SDK)", "Apache-2.0", "ISC", "Zlib", "MPL-2.0"}

def has_msinfo(data):
    """Detect EEGLAB/MICROSTATELAB microstate maps (`msinfo`) in raw or zlib-compressed MAT v5 `.set` bytes."""
    if b"msinfo" in data:
        return True
    # MATLAB v5 header is 128 bytes; compressed elements have tag type MI_COMPRESSED (15).
    if len(data) < 136:
        return False
    offset = 128
    while offset + 8 <= len(data):
        raw_type, length = struct.unpack_from("<II", data, offset)
        small_len = raw_type >> 16
        if small_len:
            tag_type, payload_start, payload_len = raw_type & 0xFFFF, offset + 4, small_len
            next_offset = offset + 8
        else:
            tag_type, payload_start, payload_len = raw_type, offset + 8, length
            pad = (8 - (payload_len % 8)) % 8
            next_offset = payload_start + payload_len + pad
        if payload_len == 0 or payload_start + payload_len > len(data) or next_offset <= offset:
            break
        if tag_type == 15:
            try:
                if b"msinfo" in zlib.decompress(data[payload_start:payload_start + payload_len]):
                    return True
            except zlib.error:
                pass
        offset = next_offset
    return False

staged = "--staged" in sys.argv
extra_dirs = []
i = 1
while i < len(sys.argv):
    if sys.argv[i] == "--check-dir" and i + 1 < len(sys.argv):
        extra_dirs.append(sys.argv[i + 1])
        i += 2
    else:
        i += 1
names = subprocess.run(["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z"] if staged else ["git", "ls-files", "-z"],
                       capture_output=True, check=True).stdout.decode().split("\0")
files = [f for f in names if f]
notices = open("THIRD_PARTY_NOTICES.md", encoding="utf-8").read()
terms = []
cfg = subprocess.run(["git", "config", "ccs.privateTerms"], capture_output=True, text=True).stdout.strip()
if cfg:
    path = os.path.expanduser(cfg)
    if os.path.abspath(path).startswith(ROOT + os.sep): bad("private list must be outside the repository", "ccs.privateTerms")
    terms = [re.compile(l[6:].rsplit("==>", 1)[0], re.I) for l in open(path, encoding="utf-8") if l.startswith("regex:")]

# read all files in one go: one git call per file would take minutes
raw = subprocess.run(["git", "cat-file", "--batch"], input="".join(f":{f}\n" for f in files).encode(), capture_output=True, check=True).stdout
contents, pos = {}, 0
for f in files:
    end = raw.index(b"\n", pos); size = int(raw[pos:end].split()[-1]); contents[f] = raw[end + 1:end + 1 + size]; pos = end + size + 2
pictures = open("screenshots/SOURCES.md", encoding="utf-8").read() if os.path.exists("screenshots/SOURCES.md") else ""

for f in files:
    if RECORDING.search(f): bad("recording or saved result", f)
    if METAMAPS.search(os.path.basename(f)): bad("MetaMaps template file is forbidden in repo", f)
    if BUILD.search(f): bad("build output or key", f)
    if any(t.search(f) for t in terms): bad("private term in a file name", f)
    data = contents[f]
    if f.lower().endswith(".set") and has_msinfo(data): bad("EEGLAB .set file with microstate maps (msinfo) is forbidden in repo", f)
    if len(data) > 1_000_000 and f not in LARGE_OK and not (f.startswith("screenshots/") and f in pictures):
        bad("over 1 MB and not on the list", f)
    if b"\0" in data[:8192]: continue
    text = data.decode("utf-8", "replace")
    if any(t.search(text) for t in terms): bad("private term", f)
    if f in ("scripts/check_policy.py",): continue
    if HOME.search(text): bad("path of a personal computer", f)
    if f.endswith(CODE):
        if COPYLEFT.search(text): bad("copyleft or non-commercial licence text", f)
        if REMOVED.search(text): bad("method that was removed for licence reasons", f)
        if GPL_PORT.search(text): bad("copyleft toolbox named as code source", f)
        if ORBIT_CODE.search(text): bad("proprietary ORBIT code reference", f)
        if ORIGIN.search(text):
            found = SOURCE.findall(text)
            if not found: bad("says it is a port but has no 'Source: name (licence)' line", f)
            for name, _ in found:
                if name.lower() not in notices.lower(): bad(f"source '{name}' is missing in THIRD_PARTY_NOTICES.md", f)

if not staged:
    # Check installer/staging folders and any --check-dir paths on disk for MetaMaps or msinfo .set files.
    scan_dirs = [
        d for d in ("dist", "installers", "release", "packaging", "build/macos/Build/Products",
                    "build/linux", "build/windows", "macos", "windows", "linux", "assets", "bridge/resources")
        if os.path.isdir(d)
    ] + extra_dirs
    for d in scan_dirs:
        if not os.path.isdir(d):
            continue
        for dirpath, _, filenames in os.walk(d):
            for fn in filenames:
                fp = os.path.join(dirpath, fn)
                if METAMAPS.search(fn):
                    bad("MetaMaps template file in folder/installer", fp)
                elif fn.lower().endswith(".set"):
                    try:
                        if has_msinfo(open(fp, "rb").read()):
                            bad("EEGLAB .set file with microstate maps (msinfo) in folder/installer", fp)
                    except OSError:
                        pass
    tracked = set(files)
    # every path in backticks in a table row must exist
    for row in (l for l in notices.splitlines() if l.startswith("|")):
        for p in re.findall(r"`([\w./-]+/[\w./-]*)`", row):
            if p not in tracked and not any(t.startswith(p.rstrip("/") + "/") for t in tracked): bad("THIRD_PARTY_NOTICES.md names a file that does not exist", p)
    # every picture must have its data source stated
    for f in files:
        if re.match(r"(screenshots|paper/figures|docs)/.*\.(png|gif|jpe?g|svg)$", f) and f not in pictures: bad("picture without an entry in screenshots/SOURCES.md", f)
    # Rust package licences
    try:
        meta = json.loads(subprocess.run(["cargo", "metadata", "--format-version", "1", "--locked", "--manifest-path", "bridge/Cargo.toml"], capture_output=True, check=True).stdout)
        for p in meta["packages"]:
            if p["source"] is None: continue
            lic = p.get("license") or ""
            alts = [re.split(r"\s+AND\s+", a.strip(" ()")) for a in re.split(r"\s+OR\s+|/", lic)]
            if not any(all(x.strip(" ()").split(" WITH ")[0] in CRATE_OK for x in a) for a in alts): bad("Rust package licence needs a look", f"{p['name']} {p['version']}: {lic or 'none stated'}")
    except (subprocess.CalledProcessError, FileNotFoundError) as e: bad("could not read the Rust package licences", str(e))
    # Dart package licences against docs/licenses/dart_packages.md
    dart_md = "docs/licenses/dart_packages.md"
    if not os.path.exists(dart_md):
        bad("missing Dart packages licence inventory", dart_md)
    elif os.path.exists("pubspec.lock"):
        listed = {}
        for line in open(dart_md, encoding="utf-8"):
            m = re.match(r"^\|\s*`([^`]+)`\s*\|\s*`([^`]+)`\s*\|\s*[^|]+\|\s*([^|]+?)\s*\|$", line)
            if m:
                listed[m.group(1)] = (m.group(2), m.group(3))
        lock_text = open("pubspec.lock", encoding="utf-8").read()
        for m in re.finditer(r"^  ([a-z0-9_]+):\n(?:    .*\n)*?    version: \"?([^\n\"]+)\"?", lock_text, re.M):
            pkg, ver = m.group(1), m.group(2).strip()
            if pkg not in listed:
                bad("Dart package missing from docs/licenses/dart_packages.md", f"{pkg} {ver}")
            elif listed[pkg][1] not in DART_OK:
                bad("Dart package licence needs a look", f"{pkg} {ver}: {listed[pkg][1]}")

for p in sorted(set(problems)): print("FAIL ", p)
print(f"{len(set(problems))} problems in {len(files)} files" if problems else f"OK: licence and privacy checks passed for {len(files)} files")
sys.exit(bool(problems))
