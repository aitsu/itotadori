"""Compile the PO catalog into dependency-free release data (GNU msgfmt required)."""
import gettext
import io
import json
from pathlib import Path
import re
import subprocess

root = Path(__file__).resolve().parents[1]
compiled = subprocess.check_output(
    ["msgfmt", "--check", "-o", "-", str(root / "po/de.po")]
)
catalog = gettext.GNUTranslations(io.BytesIO(compiled))
languages = {"en": {}, "de": {}}
for entry, translation in catalog._catalog.items():
    if not entry:
        continue
    key, english = entry.split("\x04", 1)
    if not re.fullmatch(r"[a-z0-9_]+", key) or key in languages["en"]:
        raise ValueError(f"Invalid or duplicate message key: {key}")
    if not translation:
        raise ValueError(f"Missing German translation: {key}")
    # Bash and awk pass positional arguments to printf; preserve their types and order.
    pattern = r"%[-.0-9]*[a-zA-Z%]|\{[a-z_]*\}"
    if re.findall(pattern, english) != re.findall(pattern, translation):
        raise ValueError(f"Changed placeholders: {key}")
    languages["en"][key] = english
    languages["de"][key] = translation

# Catch stale, fuzzy or missing translations before packaging a release.
required = set()
for source in [root / "bin/itotadori", *(root / "lib").glob("*")]:
    if source.is_file():
        required.update(key.lower() for key in re.findall(r"\bITO_([A-Z0-9_]+)", source.read_text()))
if required != set(languages["en"]):
    raise ValueError(f"Catalog/source key mismatch: {sorted(required ^ set(languages['en']))}")

for language, messages in languages.items():
    path = root / "lib" / "locales" / f"{language}.json"
    path.write_text(json.dumps(messages, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                    encoding="utf-8")
