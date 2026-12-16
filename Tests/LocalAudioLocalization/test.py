"""Keep the custom local-file screens readable when merging upstream strings."""
from collections import Counter
from pathlib import Path
import json
import re

root = Path(__file__).resolve().parents[2]
source = root / "layout/Library/Application Support/EeveeSpotify.bundle/en.lproj/Localizable.strings"
pairs = re.findall(r'^\s*"?([A-Za-z0-9_]+)"?\s*=\s*"((?:[^"\\]|\\.)*)";', source.read_text(encoding="utf-8"), re.M)
values = {key: json.loads('"' + value + '"', strict=False) for key, value in pairs}
used = set()
for path in (root / "Sources/EeveeSpotify").rglob("*.swift"):
    text = path.read_text(encoding="utf-8")
    keys = set(re.findall(r'"(local_(?:files|audio)_[a-z_]+)"', text))
    identifiers = set(re.findall(r'(?:identifier:|accessibilityIdentifier\s*=)\s*"(local_(?:files|audio)_[a-z_]+)"', text))
    used.update(keys - identifiers)
missing = sorted(used - values.keys())
assert not missing, f"Local-file labels are missing: {missing}"
duplicates = [key for key, count in Counter(key for key, _ in pairs).items() if count > 1]
assert not duplicates, f"Ambiguous English localization keys: {duplicates}"
assert {"local_files_title", "local_files_import", "local_files_remove", "local_files_rename"} <= used
print(f"PASS {len(used)} local-file labels and {len(values)} unique English strings")
