#!/usr/bin/env bash
# Compile les bibliothèques de Blender pour macOS x86_64 par relais. Un job GitHub dure
# 6 h au plus : chaque job reprend l'état du précédent, compile jusqu'à une heure limite,
# puis sauve l'état pour le suivant. Les fichiers témoins d'ExternalProject, gardés avec
# leurs dates, évitent de recompiler ce qui est fini.
#
#   deps-relais.sh sources                sources de Blender (build_files seulement) + correctifs
#   deps-relais.sh restaurer <dossier>    remet l'état sauvé par un job précédent
#   deps-relais.sh configurer             CMake de build_environment (télécharge les sources)
#   deps-relais.sh compiler               make jusqu'à FIN_EPOCH, puis fini=true|false
#   deps-relais.sh elaguer                supprime les chantiers terminés
#   deps-relais.sh sauver <archive>       compresse l'état (zstd)
#   deps-relais.sh emballer <dossier>     vérifie lib/macos_x64 et l'archive en parts < 2 Go
#   deps-relais.sh bilan                  état des bibliothèques et du disque, en Markdown
#
# Compatible avec le bash 3.2 de macOS.
set -euo pipefail

: "${BLENDER_VERSION:?BLENDER_VERSION manquant (ex. 5.3.0)}"
RECETTE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${SRC:-$HOME/bsrc}"            # sources de Blender
BD="${BD:-$HOME/bd}"                # chantier des bibliothèques
PAQUETS="${PAQUETS:-$HOME/paquets}" # archives des sources des bibliothèques (en cache)
MESURES="${MESURES:-$HOME/mesures}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
CIBLES="${CIBLES:-install}"
DEPS_SRC="$SRC/build_files/build_environment"
LIB_FINALE="$SRC/lib/macos_x64"
mkdir -p "$MESURES"

journal() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$MESURES/relais.txt"; }
sortie() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
  journal "Sortie : $1"
}
libre() { df -k / | awk 'NR==2 {printf "%.1f Go libres", $4/1048576}'; }
taille() { if [ -e "$1" ]; then du -sh "$1" | cut -f1; else echo 0; fi; }

# Valeur de SOURCE_DATE_EPOCH que pose le GNUmakefile de Blender pour « make deps ».
source_date_epoch() {
  sed -n 's/^deps: export SOURCE_DATE_EPOCH = \([0-9]*\).*/\1/p' "$SRC/GNUmakefile" | head -1
}

sources() {
  if [ ! -d "$SRC/.git" ]; then
    GIT_LFS_SKIP_SMUDGE=1 git clone --quiet --depth 1 --branch "v$BLENDER_VERSION" \
      --filter=blob:none --sparse https://github.com/blender/blender.git "$SRC"
    git -C "$SRC" sparse-checkout set build_files
  fi
  journal "Blender v$BLENDER_VERSION, commit $(git -C "$SRC" rev-parse HEAD)"
  local p
  for p in "$RECETTE/patches/$BLENDER_VERSION/deps"/*.patch; do
    [ -e "$p" ] || continue
    git -C "$SRC" apply --verbose "$p"
    journal "Correctif appliqué : ${p#$RECETTE/}"
  done
}

restaurer() {
  local archive t
  archive=$(find "$1" -name '*.tar.zst' | head -1)
  if [ -z "$archive" ]; then
    echo "::error::Aucun état (.tar.zst) dans $1"
    exit 1
  fi
  t=$(date +%s)
  mkdir -p "$BD"
  zstd -dc "$archive" | tar -xpf - -C "$BD"
  rm -f "$archive"
  journal "État restauré en $(( $(date +%s) - t )) s : chantier de $(taille "$BD") ; $(libre)"
}

configurer() {
  local t log n
  t=$(date +%s)
  log="$MESURES/configurer.log"
  mkdir -p "$PAQUETS"
  SOURCE_DATE_EPOCH="$(source_date_epoch)" cmake -S "$DEPS_SRC" -B "$BD" \
    -DHARVEST_TARGET="$LIB_FINALE" \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DPACKAGE_USE_UPSTREAM_SOURCES=OFF \
    -DPACKAGE_DIR="$PAQUETS" \
    -DMAKE_THREADS="$JOBS" > "$log" 2>&1 || {
      tail -n 60 "$log"
      echo "::error::La configuration CMake a échoué (journal complet dans les artifacts)"
      exit 1
    }
  grep -E 'Detected OS X|BuildMode' "$log" || true
  n=$(grep -c 'source not found downloading' "$log" || true)
  journal "Configuré en $(( $(date +%s) - t )) s ; $n archives téléchargées ; sources des bibliothèques : $(taille "$PAQUETS") ; $(libre)"
}

compiler() {
  : "${FIN_EPOCH:?FIN_EPOCH manquant}"
  local reste t code log
  reste=$(( FIN_EPOCH - $(date +%s) ))
  if [ "$reste" -lt 300 ]; then
    journal "Moins de 5 min avant l'heure limite : rien à compiler dans ce job"
    sortie fini=false
    return 0
  fi
  log="$MESURES/compiler.log"
  journal "Compilation de « $CIBLES » avec $JOBS tâches, $(( reste / 60 )) min au plus"
  t=$(date +%s)
  # gtimeout envoie TERM à tout le groupe de processus, puis KILL 2 min plus tard.
  # Le journal complet va dans un fichier ; la console ne montre que les étapes.
  set +e
  SOURCE_DATE_EPOCH="$(source_date_epoch)" gtimeout --kill-after=120 "$reste" \
    make -C "$BD" -j "$JOBS" $CIBLES 2>&1 | tee "$log" \
    | grep --line-buffered -E "Performing (configure|build|install) step|Completed '|Error [0-9]|error:"
  code=${PIPESTATUS[0]}
  set -e
  journal "make s'est arrêté (code $code) après $(( ($(date +%s) - t) / 60 )) min ; $(libre)"
  case "$code" in
    0)
      sortie fini=true
      ;;
    124|137)
      journal "Heure limite atteinte : le relais suivant reprendra ici"
      sortie fini=false
      ;;
    *)
      tail -n 150 "$log"
      echo "::error::Échec de compilation (code $code). Les journaux d'erreur des bibliothèques sont dans les artifacts."
      sortie fini=false
      return "$code"
      ;;
  esac
}

# Dossiers d'une bibliothèque que d'autres recettes lisent (ex. python lit les sources de
# zlib, ssl et sqlite) : on ne les supprime jamais.
dossiers_partages() {
  local f propre
  for f in "$DEPS_SRC"/cmake/*.cmake; do
    propre=$(basename "$f" .cmake)
    grep -o 'BUILD_DIR}/[A-Za-z0-9_]*/src' "$f" | sed 's#BUILD_DIR}/##; s#/src$##' \
      | grep -vx "$propre" || true
  done | sort -u | tr '\n' ' '
}

elaguer() {
  local avant gardes temoin nom prefixe dossier n=0
  avant=$(du -sk "$BD" | cut -f1)
  gardes=" $(dossiers_partages) "
  for temoin in "$BD"/build/*/src/external_*-stamp; do
    [ -d "$temoin" ] || continue
    nom=$(basename "$temoin" -stamp)
    [ -e "$temoin/$nom-done" ] || continue
    prefixe=$(basename "$(dirname "$(dirname "$temoin")")")
    case "$gardes" in *" $prefixe "*) continue ;; esac
    dossier="${temoin%-stamp}"
    if [ -d "$dossier" ] || [ -d "$dossier-build" ]; then
      rm -rf "$dossier" "$dossier-build"
      n=$((n + 1))
    fi
  done
  journal "Élagage : $n chantiers terminés supprimés, $(( (avant - $(du -sk "$BD" | cut -f1)) / 1024 )) Mo gagnés ; chantier de $(taille "$BD")"
}

sauver() {
  local t
  t=$(date +%s)
  tar -cf - -C "$BD" . | zstd -T0 -3 -q -f -o "$1"
  journal "État sauvé en $(( $(date +%s) - t )) s : $(taille "$1") ; $(libre)"
}

emballer() {
  local dest="$1" f archs mauvais=0 nom
  mkdir -p "$dest"
  if [ ! -d "$LIB_FINALE" ]; then
    echo "::error::$LIB_FINALE est absent : la récolte (install) n'a pas eu lieu"
    exit 1
  fi
  # Tout doit être en x86_64 et ne dépendre que du système ou de chemins relatifs.
  while IFS= read -r -d '' f; do
    case "$(file -b "$f")" in
      *Mach-O* | *"ar archive"*) ;;
      *) continue ;;
    esac
    archs=$(lipo -archs "$f" 2>/dev/null || echo '?')
    if [ "$archs" != "x86_64" ]; then
      echo "Architecture « $archs » : ${f#$LIB_FINALE/}"
      mauvais=$((mauvais + 1))
    fi
    if otool -L "$f" 2>/dev/null | tail -n +2 | grep -E '/usr/local/|/opt/homebrew|/Users/'; then
      echo "  ↳ dépendance hors système dans ${f#$LIB_FINALE/}"
      mauvais=$((mauvais + 1))
    fi
  done < <(find "$LIB_FINALE" -type f \( -name '*.dylib' -o -name '*.so' -o -name '*.a' \
    -o -path '*/bin/*' \) -print0)
  if [ "$mauvais" -gt 0 ]; then
    echo "::error::$mauvais fichiers posent problème (architecture ou dépendance hors système)"
    exit 1
  fi
  journal "Vérification de lib/macos_x64 : tout est en x86_64, sans dépendance à Homebrew ($(taille "$LIB_FINALE"))"

  nom="blender-$BLENDER_VERSION-lib-macos_x64.tar.zst"
  tar -cf - -C "$SRC/lib" macos_x64 | zstd -T0 -12 -q -f -o "$dest/$nom"
  # Une version GitHub refuse les fichiers de plus de 2 Gio.
  if [ "$(stat -f %z "$dest/$nom")" -gt 2000000000 ]; then
    split -b 1900m "$dest/$nom" "$dest/$nom.part-"
    rm -f "$dest/$nom"
  fi
  (cd "$dest" && shasum -a 256 "$nom"* > "$nom.sha256")
  journal "Archive des bibliothèques : $(ls "$dest" | tr '\n' ' ')"
}

bilan() {
  local temoin nom faits="" encours="" nf=0 ne=0
  for temoin in "$BD"/build/*/src/external_*-stamp; do
    [ -d "$temoin" ] || continue
    nom=$(basename "$temoin" -stamp)
    if [ -e "$temoin/$nom-done" ]; then
      faits="$faits ${nom#external_}"
      nf=$((nf + 1))
    else
      encours="$encours ${nom#external_}"
      ne=$((ne + 1))
    fi
  done
  echo "### Bibliothèques Blender $BLENDER_VERSION pour macOS x86_64"
  echo
  echo "- Disque : $(libre) ; chantier : $(taille "$BD") ; sources : $(taille "$PAQUETS")"
  echo "- Terminées ($nf) :$faits"
  echo "- Commencées, non terminées ($ne) :$encours"
  echo
  echo '```'
  cat "$MESURES/preparation.txt" "$MESURES/relais.txt" 2>/dev/null || true
  echo '```'
}

commande="${1:-}"
shift || true
case "$commande" in
  sources | restaurer | configurer | compiler | elaguer | sauver | emballer | bilan)
    "$commande" "$@"
    ;;
  *)
    sed -n '2,15p' "$0"
    exit 2
    ;;
esac
