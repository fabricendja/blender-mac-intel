#!/usr/bin/env bash
# Compile Blender pour macOS x86_64 avec les bibliothèques lib/macos_x64 de deps.yml.
#
#   compiler-blender.sh sources               clone le tag depuis projects.blender.org, fichiers LFS
#                                             (sauf tests/), correctifs patches/<version>/blender
#   compiler-blender.sh bibliotheques [run]   déballe lib/macos_x64 : version en brouillon
#                                             deps-<version>, ou artifact d'un run de deps.yml
#   compiler-blender.sh configurer            CMake : blender_release.cmake, x86_64, Ninja, ccache
#   compiler-blender.sh compiler              ninja install jusqu'à FIN_EPOCH ; sortie fini=true|false
#   compiler-blender.sh tester                version, modules, rendu Cycles CPU, architecture
#   compiler-blender.sh bilan                 résumé en Markdown
#
# Les sources viennent de projects.blender.org : le miroir GitHub ne sert pas les fichiers LFS
# (vérifié sur release/darwin/background.tif, réponse « Object does not exist »).
# Compatible avec le bash 3.2 de macOS.
set -euo pipefail

: "${BLENDER_VERSION:?BLENDER_VERSION manquant (ex. 5.3.0)}"
RECETTE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${SRC:-$HOME/blender}"          # sources de Blender
BUILD="${BUILD:-$HOME/build}"        # chantier CMake ; Blender.app arrive dans $BUILD/bin
MESURES="${MESURES:-$HOME/mesures}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"
APP="$BUILD/bin/Blender.app"
DEPOT_BLENDER="https://projects.blender.org/blender/blender.git"
mkdir -p "$MESURES"

journal() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$MESURES/blender.txt"; }
sortie() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1" >> "$GITHUB_OUTPUT"; fi
  journal "Sortie : $1"
}
libre() { df -k / | awk 'NR==2 {printf "%.1f Go libres", $4/1048576}'; }
taille() { if [ -e "$1" ]; then du -sh "$1" | cut -f1; else echo 0; fi; }

# Commit attendu de chaque tag, relevé à la source : un tag déplacé arrête tout.
commit_attendu() {
  case "$1" in
    5.3.0) echo 02f0899d78e374b63e7181d9061e1f7ab03419cc ;;
    *) echo "" ;;
  esac
}

sources() {
  local t attendu obtenu p restants
  t=$(date +%s)
  git lfs version >/dev/null 2>&1 || { echo "::error::git-lfs est absent de la machine"; exit 1; }
  if [ ! -d "$SRC/.git" ]; then
    GIT_LFS_SKIP_SMUDGE=1 git clone --quiet --depth 1 --branch "v$BLENDER_VERSION" \
      "$DEPOT_BLENDER" "$SRC"
  fi
  obtenu=$(git -C "$SRC" rev-parse HEAD)
  attendu=$(commit_attendu "$BLENDER_VERSION")
  if [ -n "$attendu" ] && [ "$obtenu" != "$attendu" ]; then
    echo "::error::v$BLENDER_VERSION pointe sur $obtenu au lieu de $attendu"
    exit 1
  fi
  journal "Blender v$BLENDER_VERSION, commit $obtenu, cloné en $(( $(date +%s) - t )) s ($(taille "$SRC"))"

  # Fichiers LFS : assets, icônes, polices, fond du dmg. Pas tests/ (des Go inutiles ici).
  t=$(date +%s)
  git -C "$SRC" lfs install --local >/dev/null
  git -C "$SRC" lfs pull --exclude='tests/**'
  # Lignes de « git lfs ls-files » : <oid> <* récupéré | - pointeur> <chemin>.
  git -C "$SRC" lfs ls-files | awk '$2 == "-" { sub(/^[^ ]+ - /, ""); if ($0 !~ /^tests\//) print }' \
    > "$MESURES/lfs-pointeurs.txt"
  restants=$(wc -l < "$MESURES/lfs-pointeurs.txt" | tr -d ' ')
  if [ "$restants" != 0 ]; then
    echo "::error::$restants fichiers LFS hors tests/ sont restés à l'état de pointeur"
    head -20 "$MESURES/lfs-pointeurs.txt"
    exit 1
  fi
  journal "Fichiers LFS : $(git -C "$SRC" lfs ls-files | awk '$2 == "*"' | wc -l | tr -d ' ') récupérés en $(( $(date +%s) - t )) s, $(git -C "$SRC" lfs ls-files | awk '$2 == "-"' | wc -l | tr -d ' ') laissés en pointeur sous tests/ ($(taille "$SRC") ; $(libre))"

  for p in "$RECETTE/patches/$BLENDER_VERSION/blender"/*.patch; do
    [ -e "$p" ] || continue
    git -C "$SRC" apply --verbose "$p"
    journal "Correctif appliqué : ${p#"$RECETTE"/}"
  done
}

bibliotheques() {
  local run="${1:-}" dl="$HOME/telechargements" nom t
  nom="blender-$BLENDER_VERSION-lib-macos_x64.tar.zst"
  rm -rf "$dl" && mkdir -p "$dl"
  t=$(date +%s)
  if [ -n "$run" ]; then
    gh run download "$run" --name "bibliotheques-$BLENDER_VERSION" --dir "$dl"
    journal "Bibliothèques prises dans l'artifact du run $run"
  else
    gh release download "deps-$BLENDER_VERSION" --pattern "$nom*" --dir "$dl"
    journal "Bibliothèques prises dans la version deps-$BLENDER_VERSION"
  fi
  (cd "$dl" && shasum -a 256 -c "$nom.sha256")
  rm -rf "$SRC/lib/macos_x64"
  mkdir -p "$SRC/lib"
  # Une seule archive, ou ses parts .part-aa, .part-ab… dans l'ordre.
  if [ -e "$dl/$nom" ]; then
    zstd -d -q -c "$dl/$nom" | tar -xf - -C "$SRC/lib"
  else
    cat "$dl/$nom".part-* | zstd -d -q | tar -xf - -C "$SRC/lib"
  fi
  rm -rf "$dl"
  # platform_apple.cmake s'arrête si lib/macos_x64/.git manque ; il ne lit rien d'autre du dépôt.
  git -C "$SRC/lib/macos_x64" init -q
  journal "lib/macos_x64 en place en $(( $(date +%s) - t )) s ($(taille "$SRC/lib/macos_x64") ; $(libre))"
}

configurer() {
  local t
  t=$(date +%s)
  mkdir -p "$BUILD"
  # CMAKE_ARGS : options de plus, ex. -DWITH_LEGACY_MACOS_X64_LINKER=ON si l'édition de liens
  # échoue avec le nouveau linker d'Apple.
  # shellcheck disable=SC2086 # CMAKE_ARGS est une liste d'options
  cmake -S "$SRC" -B "$BUILD" -G Ninja \
    -C "$SRC/build_files/cmake/config/blender_release.cmake" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=x86_64 \
    -DWITH_STRICT_BUILD_OPTIONS=ON \
    -DWITH_COMPILER_CCACHE=ON \
    -DWITH_NINJA_POOL_JOBS=ON \
    ${CMAKE_ARGS:-} 2>&1 | tee "$MESURES/configuration.log"
  journal "Configuration en $(( $(date +%s) - t )) s ; $(grep -c 'WARNING' "$MESURES/configuration.log" || true) avertissements"
}

compiler() {
  local reste code=0 t
  : "${FIN_EPOCH:?FIN_EPOCH manquant}"
  reste=$(( FIN_EPOCH - $(date +%s) ))
  if [ "$reste" -lt 600 ]; then
    journal "Moins de 10 minutes avant l'heure limite : pas de compilation"
    sortie fini=false
    return 0
  fi
  ccache --zero-stats >/dev/null
  t=$(date +%s)
  journal "Compilation : $JOBS tâches, $(( reste / 60 )) minutes au plus ; $(libre)"
  gtimeout --kill-after=120 "$reste" ninja -C "$BUILD" -j "$JOBS" install \
    > "$MESURES/compilation.log" 2>&1 || code=$?
  journal "Compilation : code $code après $(( ($(date +%s) - t) / 60 )) min ; $(libre) ; chantier $(taille "$BUILD")"
  ccache --show-stats > "$MESURES/ccache.txt" 2>&1 || true
  journal "ccache : $(grep -E 'Hits|Cache size' "$MESURES/ccache.txt" | tr -s ' ' | tr '\n' ';')"
  case "$code" in
    0)
      sortie fini=true
      ;;
    124 | 137)
      journal "Heure limite atteinte : ccache est sauvé, un nouveau passage reprendra plus vite"
      sortie fini=false
      ;;
    *)
      echo "::error::ninja a échoué (code $code)"
      grep -n -A40 '^FAILED:' "$MESURES/compilation.log" | head -200 || tail -100 "$MESURES/compilation.log"
      sortie fini=false
      exit "$code"
      ;;
  esac
}

tester() {
  local bin="$APP/Contents/MacOS/Blender" f archs mauvais=0 rendu="$MESURES/rendu" t
  [ -x "$bin" ] || { echo "::error::$bin est absent"; exit 1; }

  # 1. Architecture et dépendances de tout ce qui est embarqué.
  while IFS= read -r -d '' f; do
    case "$(file -b "$f")" in *Mach-O*) ;; *) continue ;; esac
    archs=$(lipo -archs "$f" 2>/dev/null || echo '?')
    if [ "$archs" != "x86_64" ]; then
      echo "Architecture « $archs » : ${f#"$APP"/}"
      mauvais=$((mauvais + 1))
    fi
    if otool -L "$f" 2>/dev/null | tail -n +2 | grep -E '/usr/local/|/opt/homebrew|/Users/'; then
      echo "  ↳ dépendance hors système dans ${f#"$APP"/}"
      mauvais=$((mauvais + 1))
    fi
  done < <(find "$APP" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) -print0)
  if [ "$mauvais" -gt 0 ]; then
    echo "::error::$mauvais fichiers de Blender.app posent problème"
    exit 1
  fi
  journal "Blender.app : tout est en x86_64, sans dépendance à Homebrew ($(taille "$APP"))"

  # 2. Version.
  "$bin" --version | tee "$MESURES/version.txt"
  grep -q "^Blender $BLENDER_VERSION" "$MESURES/version.txt" \
    || { echo "::error::Blender ne répond pas « Blender $BLENDER_VERSION »"; exit 1; }

  # 3. Fonctions compilées et modules Python. Un module absent fait échouer le test.
  "$bin" -b --factory-startup --python-exit-code 1 --python-expr "
import bpy, sys
o = bpy.app.build_options
voulues = ['cycles', 'cycles_osl', 'openimagedenoise', 'usd', 'openvdb', 'alembic', 'opensubdiv',
           'fluid', 'potrace', 'io_wavefront_obj', 'io_ply', 'io_stl', 'io_fbx']
absentes = [n for n in voulues if hasattr(o, n) and not getattr(o, n)]
print('build_options :', {n: getattr(o, n) for n in dir(o) if not n.startswith('_') and isinstance(getattr(o, n), bool)})
for m in ('ffmpeg', 'ocio', 'oiio', 'opensubdiv', 'openvdb', 'usd', 'alembic'):
    info = getattr(bpy.app, m, None)
    print(m, ':', getattr(info, 'supported', '?'), getattr(info, 'version_string', ''))
import numpy
print('numpy', numpy.__version__, '; Python', sys.version.split()[0])
if absentes or not bpy.app.ffmpeg.supported:
    print('ABSENTES :', absentes)
    sys.exit(1)
" 2>&1 | tee "$MESURES/fonctions.txt"

  # 4. Rendu Cycles CPU de la scène par défaut (les arguments s'exécutent dans l'ordre).
  t=$(date +%s)
  rm -rf "$rendu" && mkdir -p "$rendu"
  "$bin" -b --factory-startup -E CYCLES --python-exit-code 1 --python-expr "
import bpy
s = bpy.context.scene
s.cycles.samples = 16
s.render.resolution_x = 640
s.render.resolution_y = 360
" -o "$rendu/cube_####" -F PNG -f 1 -- --cycles-device CPU 2>&1 | tail -20 | tee "$MESURES/rendu.txt"
  [ -s "$rendu/cube_0001.png" ] || { echo "::error::le rendu Cycles CPU n'a pas produit d'image"; exit 1; }
  journal "Rendu Cycles CPU 640×360, 16 échantillons : $(( $(date +%s) - t )) s, $(taille "$rendu/cube_0001.png")"
}

bilan() {
  echo "### Blender $BLENDER_VERSION pour macOS x86_64"
  echo
  echo "- Disque : $(libre) ; sources : $(taille "$SRC") ; chantier : $(taille "$BUILD") ; Blender.app : $(taille "$APP")"
  if [ -s "$MESURES/version.txt" ]; then echo "- $(head -1 "$MESURES/version.txt")"; fi
  echo
  echo '```'
  cat "$MESURES/preparation.txt" "$MESURES/blender.txt" "$MESURES/dmg.txt" 2>/dev/null || true
  echo '```'
}

commande="${1:-}"
shift || true
case "$commande" in
  sources | bibliotheques | configurer | compiler | tester | bilan)
    "$commande" "$@"
    ;;
  *)
    sed -n '2,13p' "$0"
    exit 2
    ;;
esac
