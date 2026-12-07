#!/usr/bin/env bash
# Prépare une machine GitHub « macos-15-intel » pour compiler Blender et ses bibliothèques.
#
# 1. Choisit Xcode (26.1.1 par défaut, la version de la chaîne officielle de Blender).
# 2. Installe les outils que demande build_environment (liste de macos_setup.sh).
# 3. Installe CMake 3.31.6 officiel, empreinte vérifiée : CMake 4 refuse les vieux
#    sous-projets, et Blender fixe lui-même cette version.
# 4. Libère le disque (Xcode inutiles, simulateurs, Android) en notant chaque gain.
# 5. Masque /usr/local/include et /usr/local/lib : sur un Mac Intel, Homebrew vit dans
#    /usr/local, que le compilateur fouille par défaut. Sans ce masque, une bibliothèque
#    pourrait se lier à celles de Homebrew, absentes chez l'utilisateur final.
#
# Variables : XCODE_APP, NETTOYER (1 ou 0), MASQUER_USR_LOCAL (1 ou 0), MESURES,
# OUTILS_EN_PLUS (formules Homebrew de plus, ex. « ccache » pour Blender : elles doivent
# s'installer ici, avant le masque, qu'une installation plus tardive déferait).
# Compatible avec le bash 3.2 de macOS.
set -euo pipefail

XCODE_APP="${XCODE_APP:-/Applications/Xcode_26.1.1.app}"
CMAKE_VERSION="3.31.6"
# Empreinte publiée par Kitware : cmake-3.31.6-SHA-256.txt
CMAKE_SHA256="330b9514f5112e5ed4fb08b8b05803b776fd9b539a6ae12927d14dcc0ee2ba8d"
OUTILS="${OUTILS:-$HOME/outils}"
MESURES="${MESURES:-$HOME/mesures}"
mkdir -p "$OUTILS" "$MESURES"

journal() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$MESURES/preparation.txt"; }
libre_ko() { df -k / | awk 'NR==2 {print $4}'; }
libre() { awk -v k="$(libre_ko)" 'BEGIN {printf "%.1f Go libres", k/1048576}'; }
exporter() {  # exporter NOM valeur : pour ce script et pour les étapes suivantes du job
  export "$1=$2"
  if [ -n "${GITHUB_ENV:-}" ]; then echo "$1=$2" >> "$GITHUB_ENV"; fi
}
ajouter_path() {
  export PATH="$1:$PATH"
  if [ -n "${GITHUB_PATH:-}" ]; then echo "$1" >> "$GITHUB_PATH"; fi
}

T0=$(date +%s)
journal "Machine : $(sysctl -n machdep.cpu.brand_string), $(sysctl -n hw.ncpu) cœurs, $(( $(sysctl -n hw.memsize) / 1073741824 )) Go de mémoire, macOS $(sw_vers -productVersion)"
journal "Disque au départ : $(libre)"
journal "Xcode présents : $(for x in /Applications/Xcode*.app; do printf "%s " "${x##*/}"; done)"

# Spotlight n'a rien à indexer ici et ralentit le disque.
sudo mdutil -a -i off >/dev/null 2>&1 || true

# 1. Xcode -----------------------------------------------------------------------------
if [ ! -d "$XCODE_APP" ]; then
  echo "::error::$XCODE_APP est absent de la machine"
  exit 1
fi
sudo xcode-select -s "$XCODE_APP/Contents/Developer"
exporter DEVELOPER_DIR "$XCODE_APP/Contents/Developer"
journal "Xcode choisi : $(xcodebuild -version | tr '\n' ' ')"
journal "SDK macOS : $(xcrun --sdk macosx --show-sdk-version)"

# 2. Outils Homebrew --------------------------------------------------------------------
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
  HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1
t=$(date +%s)
# Liste de build_environment/macos/macos_setup.sh, plus coreutils (gtimeout) et zstd.
# shellcheck disable=SC2086 # OUTILS_EN_PLUS est une liste de formules
brew install --quiet autoconf automake bison dos2unix flex libtool meson ninja pkg-config yasm \
  coreutils zstd ${OUTILS_EN_PLUS:-} >/dev/null
journal "Outils Homebrew installés en $(( $(date +%s) - t )) s ($(brew list --formula | wc -l | tr -d ' ') formules sur la machine)"
brew list --formula --versions > "$MESURES/homebrew-formules.txt"

# 3. CMake 3.31.6 -----------------------------------------------------------------------
t=$(date +%s)
archive="$OUTILS/cmake-$CMAKE_VERSION-macos-universal.tar.gz"
curl -fsSL --retry 3 -o "$archive" \
  "https://github.com/Kitware/CMake/releases/download/v$CMAKE_VERSION/cmake-$CMAKE_VERSION-macos-universal.tar.gz"
echo "$CMAKE_SHA256  $archive" | shasum -a 256 -c - >/dev/null
tar -xzf "$archive" -C "$OUTILS"
rm -f "$archive"
ajouter_path "$OUTILS/cmake-$CMAKE_VERSION-macos-universal/CMake.app/Contents/bin"
journal "CMake : $(cmake --version | head -1), installé en $(( $(date +%s) - t )) s"

# 4. Disque -----------------------------------------------------------------------------
liberer() {  # liberer <description> <chemins...>
  local quoi="$1" avant t
  shift
  avant=$(libre_ko)
  t=$(date +%s)
  sudo rm -rf "$@" 2>/dev/null || true
  journal "Nettoyage $quoi : +$(( ($(libre_ko) - avant) / 1048576 )) Go en $(( $(date +%s) - t )) s"
}
if [ "${NETTOYER:-1}" = 1 ]; then
  for x in /Applications/Xcode*.app; do
    [ "$x" = "$XCODE_APP" ] && continue
    if [ -L "$x" ]; then sudo rm -f "$x"; continue; fi
    liberer "$(basename "$x")" "$x"
  done
  avant=$(libre_ko)
  t=$(date +%s)
  gtimeout 600 xcrun simctl runtime delete all >/dev/null 2>&1 || true
  journal "Nettoyage simulateurs : +$(( ($(libre_ko) - avant) / 1048576 )) Go en $(( $(date +%s) - t )) s"
  liberer "Android" "$HOME/Library/Android"
  liberer ".NET" "$HOME/.dotnet"
  journal "Disque après nettoyage : $(libre)"
fi

# 5. Masque de /usr/local ---------------------------------------------------------------
verifier_outils() {
  local manquants="" t
  for t in autoconf automake bison glibtoolize flex ninja pkg-config yasm dos2unix meson \
    gtimeout zstd cmake git ${OUTILS_EN_PLUS:-}; do
    "$t" --version >/dev/null 2>&1 || manquants="$manquants $t"
  done
  echo 'puts ok' | tclsh >/dev/null 2>&1 || manquants="$manquants tclsh"
  # build_environment/cmake/check_software.cmake exige ce chemin précis sur Mac Intel.
  [ -x /usr/local/opt/bison/bin/bison ] || manquants="$manquants bison(/usr/local/opt)"
  echo "$manquants"
}
if [ "${MASQUER_USR_LOCAL:-1}" = 1 ]; then
  if [ -e /usr/local/include ]; then
    journal "Masqué : /usr/local/include ($(ls /usr/local/include | wc -l | tr -d ' ') entrées)"
    sudo mv /usr/local/include /usr/local/include.masque
  fi
  # /usr/local/lib garde ses dossiers python3.x, dont meson a besoin (premier passage,
  # run 47720100269) : on n'en retire que les bibliothèques et ce qui sert à les trouver.
  sudo mkdir -p /usr/local/lib.masque
  n=0
  for f in /usr/local/lib/*.dylib /usr/local/lib/*.a /usr/local/lib/*.la /usr/local/lib/*.so \
    /usr/local/lib/pkgconfig /usr/local/lib/cmake; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      sudo mv "$f" /usr/local/lib.masque/
      n=$((n + 1))
    fi
  done
  journal "Masqué : $n bibliothèques et dossiers de /usr/local/lib ; restent : $(ls /usr/local/lib | head -20 | tr '\n' ' ')"
  # pkg-config ne cherche plus dans /usr/local ; PKG_CONFIG_PATH, que posent les recettes
  # de Blender, reste lu.
  exporter PKG_CONFIG_LIBDIR /var/empty
  manquants=$(verifier_outils)
  if [ -n "$manquants" ]; then
    journal "Outils cassés par le masque :$manquants. Bibliothèques de /usr/local/lib remises en place."
    for f in /usr/local/lib.masque/*; do sudo mv "$f" /usr/local/lib/; done
  fi
fi

manquants=$(verifier_outils)
if [ -n "$manquants" ]; then
  echo "::error::Outils manquants :$manquants"
  exit 1
fi
journal "Outils vérifiés. Préparation terminée en $(( $(date +%s) - T0 )) s ; $(libre)"
