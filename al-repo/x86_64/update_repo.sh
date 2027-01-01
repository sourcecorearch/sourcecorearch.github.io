#!/bin/bash
# Firma los paquetes sin firma válida y regenera la base de datos de al-repo
# para GitHub Pages (solo paquetes locales, sin Git LFS).
# Uso: ./update_repo.sh
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# Este directorio solo contiene paquetes <100 MB, pero el DB (core_repo.db y
# al-repo.db) debe tener las 64 entradas, incluidos los 7 paquetes >100 MB que
# se sirven desde R2. Por eso el DB se copia desde core_repo/x86_64 y NO se
# regenera aquí: hacerlo borraría esas 7 entradas.
if [[ -f /home/m4teo/core_repo/x86_64/core_repo.db.tar.gz ]]; then
  echo "ERROR: no ejecutar update_repo.sh en Pages; copiar core_repo.db* y al-repo.db* desde /home/m4teo/core_repo/x86_64." >&2
  exit 1
fi

# --- CONFIGURACIÓN GPG ---
GPG_KEY="${GPG_KEY:-92696E3480C588AA04FEF7DBD7BF0FF5DE135DDD}"
# -------------------------

DB=al-repo.db.tar.gz
FILES=al-repo.files.tar.gz

if (($# > 0)); then
  echo "Uso: $0" >&2
  exit 2
fi

is_lfs_pointer() {
  head -c 200 -- "$1" 2>/dev/null | grep -aq '^version https://git-lfs.github.com/spec/v1'
}

# ¿El paquete ya tiene una firma válida hecha con GPG_KEY?
has_valid_sig() {
  [[ -f $1.sig ]] || return 1
  gpg --status-fd 1 --verify "$1.sig" "$1" 2>/dev/null |
    awk -v k="$GPG_KEY" '$2 == "VALIDSIG" && ($3 == k || $NF == k) {ok=1} END {exit !ok}'
}

shopt -s nullglob
packages=(*.pkg.tar.zst)
if ((${#packages[@]} == 0)); then
  echo "ERROR: no hay paquetes para indexar." >&2
  exit 1
fi

echo "🔎 Validando ${#packages[@]} paquetes..."
for pkg in "${packages[@]}"; do
  if is_lfs_pointer "$pkg"; then
    echo "ERROR: puntero Git LFS en $pkg (GitHub Pages no sirve objetos LFS)." >&2
    exit 1
  fi
  if ! zstd -tq -- "$pkg"; then
    echo "ERROR: datos zstd corruptos: $pkg" >&2
    exit 1
  fi
  if ! bsdtar -xOf "$pkg" .PKGINFO >/dev/null 2>&1; then
    echo "ERROR: paquete inválido o corrupto: $pkg" >&2
    exit 1
  fi
done

echo "✍️  Verificando y generando firmas GPG de paquetes..."
signed=0
for pkg in "${packages[@]}"; do
  if ! has_valid_sig "$pkg"; then
    echo "   + Firmando: $pkg"
    gpg --yes --local-user "$GPG_KEY" --output "$pkg.sig" --detach-sign "$pkg"
    signed=$((signed + 1))
  fi
done
echo "   Firmas nuevas: $signed de ${#packages[@]} paquetes."

tmpdir=$(mktemp -d "$PWD/.repo-tmp.XXXXXX")
trap 'rm -rf -- "$tmpdir"' EXIT

# DB nueva desde cero: solo los paquetes presentes, sin entradas LFS ni obsoletas.
rm -f -- "$tmpdir/$DB" "$tmpdir/$DB.sig" "$tmpdir/$FILES" "$tmpdir/$FILES.sig"

add_opts=(-s -k "$GPG_KEY")
if repo-add --help 2>&1 | grep -q -- '--include-sigs'; then
  add_opts+=(--include-sigs)
fi

echo "📦 Running repo-add (con firma GPG)..."
repo-add "${add_opts[@]}" "$tmpdir/$DB" "${packages[@]}"

# Verificación antes de publicar nada.
for f in "$DB" "$DB.sig" "$FILES" "$FILES.sig"; do
  [[ -s $tmpdir/$f ]] || { echo "ERROR: falta $f o está vacío." >&2; exit 1; }
done
bsdtar -tf "$tmpdir/$DB" >/dev/null
gpg --verify "$tmpdir/$DB.sig" "$tmpdir/$DB" >/dev/null 2>&1

echo "🔁 Reemplazando base de datos y firmas..."
for f in "$DB" "$DB.sig" "$FILES" "$FILES.sig"; do
  mv -f -- "$tmpdir/$f" "$f"
done

rm -f -- al-repo.db al-repo.db.sig al-repo.files al-repo.files.sig
cp -- "$DB" al-repo.db
cp -- "$DB.sig" al-repo.db.sig
cp -- "$FILES" al-repo.files
cp -- "$FILES.sig" al-repo.files.sig

# Borrar firmas de paquetes que ya no están.
for sig in *.pkg.tar.zst.sig; do
  [[ -f ${sig%.sig} ]] || rm -f -- "$sig"
done

echo "#####"
echo "Repo Update & Signed!!"
echo "#####"
