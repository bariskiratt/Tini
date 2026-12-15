#!/bin/zsh
# Render simulated data only. Run from a logged-in macOS graphical session.
set -euo pipefail
app="${1:-$HOME/Applications/Tini.app}"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
for lang in tr en; do
    mkdir -p "$dir/$lang"
    "$app/Contents/MacOS/Tini" --snapshot "$dir/$lang" --lang "$lang" 2>"$dir/$lang.log" || { cat "$dir/$lang.log"; exit 1; }
    if grep -F 'untranslated keys:' "$dir/$lang.log"; then exit 1; fi
    files=("$dir/$lang"/*.png(N))
    [[ ${#files} == 36 ]] || { echo "$lang: expected 36 snapshots"; exit 1; }
    for file in "${files[@]}"; do
        [[ -s "$file" && -s "$dir/tr/${file:t}" ]] || exit 1
        sips -g pixelWidth -g pixelHeight "$file" | awk '/pixel(Width|Height):/ && $2 > 0 {n++} END {exit n != 2}'
    done
    for panel in panel quality compact eq settings-audio settings-devices settings-appearance settings-general; do
        if cmp -s "$dir/$lang/$panel-light.png" "$dir/$lang/$panel-dark.png"; then exit 1; fi
    done
done
if cmp -s "$dir/tr/panel-dark.png" "$dir/en/panel-dark.png"; then exit 1; fi
echo 'PASS 72 bilingual snapshots, dimensions, appearance variants and localization'
