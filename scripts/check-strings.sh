#!/bin/zsh
# Проверяет, что у каждой строки интерфейса есть перевод во всех Resources/*.lproj (кроме русского — это ключи).
# Строки берутся компилятором Swift: тексты SwiftUI и String(localized:).
set -euo pipefail

ROOT="${0:A:h:h}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -parse-as-library -emit-localized-strings -emit-localized-strings-path "$WORK" \
    "$ROOT"/Sources/TextEnhancer/*.swift -o "$WORK/bin"

python3 - "$WORK" "$ROOT/Resources" <<'PY'
import glob, json, os, subprocess, sys
work, resources = sys.argv[1:]
keys = set()
for path in glob.glob(f"{work}/*.stringsdata"):
    for entry in json.load(open(path))["tables"].get("Localizable", []):
        keys.add(entry["key"])
keys -= {"", "→", "↔", "OK"}
failed = False
for table in sorted(glob.glob(f"{resources}/*.lproj/Localizable.strings")):
    language = os.path.basename(os.path.dirname(table)).removesuffix(".lproj")
    if language == "ru":
        continue
    translated = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", table],
                                           capture_output=True, check=True).stdout)
    missing = sorted(keys - translated.keys())
    unused = sorted(translated.keys() - keys)
    print(f"{language}: строк {len(keys)}, нет перевода {len(missing)}, лишних {len(unused)}")
    for key in missing:
        print(f"  нет перевода: {key}")
    failed |= bool(missing)
sys.exit(1 if failed else 0)
PY
