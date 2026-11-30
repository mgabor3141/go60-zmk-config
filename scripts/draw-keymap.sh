#!/bin/bash

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

YAML_TMP=$(mktemp)
SVG_TMP=$(mktemp)
trap 'rm -f "$YAML_TMP" "$SVG_TMP"' EXIT

# tree_sitter needs the pre-0.23 API that keymap-drawer still calls (Language.query),
# otherwise uvx resolves a tree_sitter that breaks parsing.
KEYMAP=(uvx --from keymap-drawer --with 'tree_sitter==0.22.2' keymap -c keymap_drawer.config.yaml)

"${KEYMAP[@]}" parse -z config/go60.keymap \
  --layer-names Base Nav Symbol Function Gaming Mouse Magic \
  >"$YAML_TMP"

"${KEYMAP[@]}" draw "$YAML_TMP" -j config/info.json \
  --select-layers Base Nav Symbol Function Gaming Magic \
  >"$SVG_TMP"

mv "$YAML_TMP" keymap-drawer/go60.yaml
mv "$SVG_TMP" keymap-drawer/go60.svg

echo "Updated keymap-drawer/go60.yaml and keymap-drawer/go60.svg"
