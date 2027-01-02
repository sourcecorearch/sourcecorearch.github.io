#!/bin/bash
# Sincroniza y publica GitHub Pages (al-repo/x86_64) desde core_repo/x86_64:
#   - copia los paquetes <100 MB con su firma y limpia los obsoletos
#   - copia el DB completo (core_repo.db* y al-repo.db*, 64 entradas)
#   - valida y pide al usuario confirmar el commit antes de hacer push
# Uso: ./update_repo.sh [--dry-run]
# Alternar cuentas: gh auth switch -u sourcecorearch / gh auth switch -u archlatam
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
PAGES_DIR=$PWD
ROOT=$(git -C "$PAGES_DIR" rev-parse --show-toplevel)

CORE_REPO="${CORE_REPO:-/home/m4teo/core_repo/x86_64}"
GH_ACCOUNT="${GH_ACCOUNT:-sourcecorearch}"
MAX_SIZE=$((100 * 1024 * 1024))
DB_FILES=(
  core_repo.db core_repo.db.sig core_repo.db.tar.gz core_repo.db.tar.gz.sig
  core_repo.files core_repo.files.sig core_repo.files.tar.gz core_repo.files.tar.gz.sig
)

DRY=0
case "${1:-}" in
  "") ;;
  --dry-run) DRY=1 ;;
  *) echo "Uso: $0 [--dry-run]" >&2; exit 2 ;;
esac

die() { echo "ERROR: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

for cmd in git gh bsdtar zstd sha256sum; do
  command -v "$cmd" >/dev/null || die "falta el programa '$cmd'"
done

switch_gh_account() {
  local want=$1 got
  gh auth switch -u "$want"
  got=$(gh api user --jq .login) || die "no se pudo validar la cuenta con 'gh api user'"
  [[ $got == "$want" ]] || die "cuenta GitHub activa '$got' != '$want'"
  echo "   Cuenta GitHub activa: $got"
}

commit_and_push() {
  local msg_default=$1 msg answer
  cd -- "$ROOT"
  git add -- al-repo/x86_64
  if git diff --cached --quiet; then
    echo "   No hay cambios para commitear."
    return 0
  fi
  git diff --cached --stat
  read -r -p "Mensaje de commit [$msg_default]: " msg || true
  msg=${msg:-$msg_default}
  read -r -p "¿Crear commit y hacer push a origin/main? [s/N] " answer || true
  if [[ $answer != [sS] ]]; then
    echo "   Cancelado: cambios en el índice, sin commit ni push."
    return 0
  fi
  git -c user.name="Jose Dragic" -c user.email="corelinuxx@gmail.com" commit -m "$msg"
  switch_gh_account "$GH_ACCOUNT"
  git push origin main
}

is_lfs_pointer() {
  head -c 200 -- "$1" 2>/dev/null | grep -aq '^version https://git-lfs.github.com/spec/v1'
}

step "Validando origen $CORE_REPO"
[[ -d $CORE_REPO ]] || die "no existe $CORE_REPO"
for f in "${DB_FILES[@]}"; do
  [[ -s $CORE_REPO/$f ]] || die "falta en el origen: $f"
done

shopt -s nullglob
eligible=()
for pkg in "$CORE_REPO"/*.pkg.tar.zst; do
  size=$(stat -c %s -- "$pkg")
  ((size <= MAX_SIZE)) || continue
  is_lfs_pointer "$pkg" && die "puntero LFS en $pkg"
  [[ -s $pkg.sig ]] || die "falta la firma de $(basename -- "$pkg") en el origen"
  eligible+=("$(basename -- "$pkg")")
done
((${#eligible[@]} > 0)) || die "no hay paquetes <=100 MB en el origen"

step "Calculando cambios (${#eligible[@]} paquetes <=100 MB)"
remove=()
for f in *.pkg.tar.zst *.pkg.tar.zst.sig core_repo.* al-repo.*; do
  case "$f" in
    *.pkg.tar.zst) want=0; for e in "${eligible[@]}"; do [[ $f == "$e" ]] && want=1; done ;;
    *.pkg.tar.zst.sig) want=0; for e in "${eligible[@]}"; do [[ $f == "$e.sig" ]] && want=1; done ;;
    core_repo.*|al-repo.*) want=1 ;;
  esac
  ((want)) || remove+=("$f")
done

if ((DRY)); then
  echo "   Copiar desde $CORE_REPO:"
  printf '     + %s\n' "${eligible[@]}" "${eligible[@]/%/.sig}" "${DB_FILES[@]}"
  echo "   Duplicar DB como al-repo.*:"
  printf '     + %s\n' "${DB_FILES[@]/core_repo./al-repo.}"
  echo "   Borrar en Pages:"
  ((${#remove[@]})) && printf '     - %s\n' "${remove[@]}" || echo "     (nada)"
  echo "   NO se hizo ningún cambio ni commit."
  exit 0
fi

step "Limpiando archivos obsoletos"
if ((${#remove[@]})); then
  rm -f -- "${remove[@]}"
fi

step "Copiando paquetes <=100 MB y firmas"
for e in "${eligible[@]}"; do
  cp -- "$CORE_REPO/$e" "$CORE_REPO/$e.sig" .
done

step "Copiando DB completa y duplicándola como al-repo.*"
for f in "${DB_FILES[@]}"; do
  cp -- "$CORE_REPO/$f" "$f"
  cp -- "$CORE_REPO/$f" "${f/core_repo./al-repo.}"
done

step "Validando el resultado"
for f in "${DB_FILES[@]}"; do
  cmp -s "$f" "${f/core_repo./al-repo.}" || die "el duplicado no coincide: $f"
done
for f in *.pkg.tar.zst; do
  (( $(stat -c %s -- "$f") <= MAX_SIZE )) || die "paquete >100 MB en Pages: $f"
  is_lfs_pointer "$f" && die "puntero LFS en Pages: $f"
done
./verify_repo.sh --local-only

step "Commit y push (confirmación del usuario)"
commit_and_push "Sincronizar Pages desde core_repo"

echo "#####"
echo "Pages sincronizado; espera ~1 min a 'built' y ejecuta ./verify_repo.sh para validar la descarga pública."
echo "#####"
