#!/usr/bin/env bash
# Sube los archivos dados al borrador de versión de esta ejecución
# («borrador-<id de la ejecución>», creado por el job de tests). El job
# «Publicar versión» lo convierte en v<versión> cuando todo ha pasado.
# Así no se usa el almacén de artefactos de Actions, que tiene un límite
# pequeño en un repositorio privado.
set -euo pipefail
tag="borrador-${GITHUB_RUN_ID}"
for i in 1 2 3 4 5; do
  if gh release upload "$tag" "$@" --clobber; then
    exit 0
  fi
  sleep $((i * 5))
done
echo "::error::No se pudieron subir $* al borrador $tag"
exit 1
