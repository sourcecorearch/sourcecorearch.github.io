#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

DB=al-repo.db.tar.gz
SERVER=${SERVER:-https://sourcecorearch.github.io/al-repo/x86_64}
FALLBACK=${FALLBACK:-https://pub-04b3c5b42a064156917ed392b1f1d587.r2.dev/core_repo/x86_64}

LOCAL_ONLY=0
FILTER='*'
while (($# > 0)); do
  case "$1" in
    --local-only) LOCAL_ONLY=1; shift ;;
    --pkg) FILTER=${2:?falta patrón}; shift 2 ;;
    *) echo "Uso: $0 [--local-only] [--pkg PATRÓN] (SERVER=https://... para otra URL base)" >&2; exit 2 ;;
  esac
done

is_lfs_pointer() {
  head -c 200 -- "$1" 2>/dev/null | grep -aq '^version https://git-lfs.github.com/spec/v1'
}

check_pkg() {
  local file=$1 expected_sha=$2 expected_size=$3 label=$4
  if [[ ! -s $file ]]; then
    echo "ERROR [$label]: archivo vacío o ausente"
    return 1
  fi
  if is_lfs_pointer "$file"; then
    echo "ERROR [$label]: puntero Git LFS en lugar del paquete binario"
    return 1
  fi
  if [[ -n $expected_size && $(stat -c %s -- "$file") != "$expected_size" ]]; then
    echo "ERROR [$label]: tamaño $(stat -c %s -- "$file") != $expected_size"
    return 1
  fi
  local actual_sha
  actual_sha=$(sha256sum -- "$file" | awk '{print $1}')
  if [[ -n $expected_sha && $actual_sha != "$expected_sha" ]]; then
    echo "ERROR [$label]: SHA256 $actual_sha != $expected_sha"
    return 1
  fi
  if ! zstd -tq -- "$file"; then
    echo "ERROR [$label]: datos zstd corruptos"
    return 1
  fi
  if ! bsdtar -xOf "$file" .PKGINFO >/dev/null 2>&1; then
    echo "ERROR [$label]: .PKGINFO ilegible"
    return 1
  fi
  return 0
}

tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT

errors=0
count=0
while IFS=$'\t' read -r filename sha size; do
  [[ -n $filename ]] || continue
  case "$filename" in $FILTER) ;; *) continue ;; esac
  count=$((count + 1))
  if [[ -f $filename ]]; then
    if ! check_pkg "$filename" "$sha" "$size" "local:$filename"; then
      errors=$((errors + 1))
    fi
  elif ((LOCAL_ONLY)); then
    if ((size > 100 * 1024 * 1024)); then
      echo "OMITIDO [local:$filename]: >100 MB, solo en R2"
    else
      echo "ERROR [local:$filename]: falta y no supera 100 MB"
      errors=$((errors + 1))
    fi
  fi
  if ((LOCAL_ONLY == 0)); then
    remote="$tmpdir/$filename"
    if curl -fsSL --retry 2 -o "$remote" "$SERVER/$filename"; then
      origin=$SERVER
    elif curl -fsSL --retry 2 -o "$remote" "$FALLBACK/$filename"; then
      origin=$FALLBACK
    else
      echo "ERROR [remoto:$filename]: no se pudo descargar de $SERVER ni de $FALLBACK"
      errors=$((errors + 1))
      continue
    fi
    if ! check_pkg "$remote" "$sha" "$size" "remoto:$filename ($origin)"; then
      errors=$((errors + 1))
    fi
  fi
done < <(bsdtar -xOf "$DB" '*/desc' | awk '
  /^%[A-Z0-9]+%$/ { key = $0; next }
  /^$/ { next }
  {
    if (key == "%FILENAME%" && val["%FILENAME%"] != "")
      printf "%s\t%s\t%s\n", val["%FILENAME%"], val["%SHA256SUM%"], val["%CSIZE%"]
    val[key] = $0
    key = ""
  }
  END {
    if (val["%FILENAME%"] != "")
      printf "%s\t%s\t%s\n", val["%FILENAME%"], val["%SHA256SUM%"], val["%CSIZE%"]
  }
')

echo "Verificados $count paquetes, errores: $errors"
((errors == 0))
