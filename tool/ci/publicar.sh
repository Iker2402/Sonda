#!/usr/bin/env bash
# Publica la versión: el borrador de esta ejecución pasa a ser v<versión>
# (o, si esa versión ya existía, sus archivos se cambian por los nuevos).
# Después borra los borradores de ejecuciones anteriores que no llegaron
# a publicarse.
set -euo pipefail
v=$(grep '^version:' pubspec.yaml | sed 's/version: *//; s/+.*//' | tr -d '[:space:]')
tag="v$v"
draft="borrador-${GITHUB_RUN_ID}"
python3 tool/release_notes.py "$v" > notas-version.md
if gh release view "$tag" >/dev/null 2>&1; then
  mkdir -p nuevos
  gh release download "$draft" -D nuevos --clobber
  gh release upload "$tag" nuevos/* --clobber
  gh release edit "$tag" --title "Sonda $v" --notes-file notas-version.md
  gh release delete "$draft" --yes
else
  gh release edit "$draft" --tag "$tag" --target "$GITHUB_SHA" \
    --title "Sonda $v" --notes-file notas-version.md --draft=false --latest
fi
gh release list --limit 100 --json tagName,isDraft \
  -q '.[] | select(.isDraft and (.tagName | startswith("borrador-"))) | .tagName' |
  while read -r old; do
    [ "$old" = "$draft" ] || gh release delete "$old" --yes || true
  done
