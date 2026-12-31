#!/bin/bash
# Recopie le firmware Hortator d'origine, sans le modifier, et régénère ses tables.
#   bash scripts/maj_amont.sh drum-v1.0.1 [dossier d'un clone déjà fait]
set -euo pipefail
TAG="${1:?étiquette, par exemple drum-v1.0.1}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UP="$HERE/Sources/CHortator/upstream"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
git clone -q --depth 1 --branch "$TAG" "${2:-https://github.com/deadactive/hortator.git}" "$TMP/src" 2>/dev/null
cd "$TMP/src"
export PYTHONDONTWRITEBYTECODE=1
mkdir -p "$TMP/gen"
python3 -c 'import sys; sys.path.insert(0,"tools"); import build; from pathlib import Path; build.GEN=Path(sys.argv[1]).resolve(); build.generate()' "$TMP/gen" >/dev/null
awk '/static const int8_t FM1_KEYMAP/,/^};/' firmware/hal/fm1_input.h > "$TMP/gen/sim_keymap.h"
grep -q FM1_KEYMAP "$TMP/gen/sim_keymap.h"
echo "#define FELUCCA_VERSION \"DRUM-$(cat VERSION.txt)\"" > "$TMP/gen/version.h"
rm -rf "$UP"; mkdir -p "$UP/firmware" "$UP/tests" "$UP/assets/fonts"
cp -R firmware/src "$UP/firmware/"
cp -R firmware/hal "$UP/firmware/"
cp tests/sim_host.h tests/sim_core.c tests/sim_demo.c tests/sim_lab.c "$UP/tests/"
cp -R tools LICENSES LICENSE LICENSING.md VERSION.txt CHANGELOG.md "$UP/"
cp assets/fonts/md_font.txt "$UP/assets/fonts/"
cp -R "$TMP/gen" "$UP/gen"
printf 'https://github.com/deadactive/hortator\n%s\n%s\n' "$TAG" "$(git rev-parse HEAD)" > "$UP/ORIGINE.txt"
echo "✓ $TAG recopié dans $UP"
