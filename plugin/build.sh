#!/usr/bin/env bash
# Builds peebify-osu.ndp, which releases include as it is. Run it after changing the plugin. Needs Go, TinyGo 0.45 and Binaryen.
set -euo pipefail
cd "$(dirname "$0")"
go test ./...
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tinygo build -o "$work/plugin.wasm" -target wasip1 -buildmode=c-shared -opt=z -no-debug .
cp manifest.json "$work"
rm -f peebify-osu.ndp
(cd "$work" && touch -t 202601010000 manifest.json plugin.wasm && zip -qX9 "$OLDPWD/peebify-osu.ndp" manifest.json plugin.wasm)
