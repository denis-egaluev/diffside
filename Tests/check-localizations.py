"""Compare compiler-extracted Russian source keys with both shipped tables."""
import json
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[1]
build = root / ".build/Xcode/Build/Intermediates.noindex"
keys = set()
for project, target in [
    ("Diffside", "Diffside"),
    ("Diffside", "diffside-mcp"),
    ("DiffsideCore", "DiffsideCore-t"),
]:
    folder = build / f"{project}.build/Debug/{target}.build/Objects-normal"
    strings = set()
    for path in folder.glob("*/*.stringsdata"):
        tables = json.loads(path.read_bytes()).get("tables", {})
        strings.update(item["key"] for item in tables.get("Localizable", []))
    if not strings:
        raise SystemExit(f"No strings for {target}. Build with SWIFT_EMIT_LOC_STRINGS=YES first.")
    keys.update(strings)

# Product names, keyboard shortcuts and number-only layouts may be verbatim.
required = {key for key in keys if re.search("[А-Яа-яЁё]", key)}
for language in ["ru", "en"]:
    table = root / f"Resources/{language}.lproj/Localizable.strings"
    translated = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", table]))
    missing = required.difference(translated)
    if missing:
        raise SystemExit(f"{language} missing translations {sorted(missing)}")
print(f"Verified {len(required)} Russian keys in both languages")
