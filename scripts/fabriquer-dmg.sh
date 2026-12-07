#!/usr/bin/env bash
# Signe Blender.app (signature ad hoc, sans compte Apple) et en fait un .dmg.
#
#   fabriquer-dmg.sh signer          signe $APP sur place, dans l'ordre de la chaîne officielle
#                                    (blender-devops, sign.py) : fichiers internes, extension
#                                    d'aperçu, puis l'appli avec ses droits (entitlements)
#   fabriquer-dmg.sh dmg <dossier>   copie l'appli sous le nom « Blender <x.y> Intel.app » (la
#                                    4.5 officielle, « Blender.app », reste en place à côté),
#                                    fait le .dmg et son SHA-256, puis le monte pour le vérifier
#
# Sans notarisation, macOS bloque la première ouverture : l'utilisateur la valide une fois dans
# Réglages, Confidentialité et sécurité, « Ouvrir quand même ».
# Compatible avec le bash 3.2 de macOS.
set -euo pipefail

: "${BLENDER_VERSION:?BLENDER_VERSION manquant (ex. 5.3.0)}"
SRC="${SRC:-$HOME/blender}"
BUILD="${BUILD:-$HOME/build}"
MESURES="${MESURES:-$HOME/mesures}"
APP="$BUILD/bin/Blender.app"
COURTE="${BLENDER_VERSION%.*}"               # 5.3.0 -> 5.3
NOM_APP="Blender $COURTE Intel.app"
NOM_DMG="blender-$BLENDER_VERSION-macos-x64-non-officiel.dmg"
mkdir -p "$MESURES"

journal() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" | tee -a "$MESURES/dmg.txt"; }
taille() { if [ -e "$1" ]; then du -sh "$1" | cut -f1; else echo 0; fi; }
est_macho() { case "$(file -b "$1")" in *Mach-O*) return 0 ;; *) return 1 ;; esac; }

signer() {
  local droits="$SRC/release/darwin/entitlements.plist"
  local droits_apercu="$SRC/release/darwin/thumbnailer_entitlements.plist"
  local f n=0 appex t
  t=$(date +%s)
  [ -d "$APP" ] || { echo "::error::$APP est absent"; exit 1; }
  for f in "$droits" "$droits_apercu"; do
    [ -f "$f" ] || { echo "::error::$f est absent des sources de Blender"; exit 1; }
  done

  # 1. Chaque fichier Mach-O, du plus profond au moins profond, hors exécutable principal
  #    (signé avec le bundle). Ceux des extensions d'abord, avec le reste.
  while IFS= read -r f; do
    [ "$f" = "$APP/Contents/MacOS/Blender" ] && continue
    est_macho "$f" || continue
    codesign --force --sign - --timestamp=none "$f"
    n=$((n + 1))
  done < <(find "$APP" -type f \( -perm -u+x -o -name '*.dylib' -o -name '*.so' \) \
    | awk -F/ '{print NF "\t" $0}' | sort -rn | cut -f2-)
  journal "Fichiers internes signés : $n"

  # 2. Extensions (aperçu des .blend dans le Finder) : signées même sans compte Apple, avec
  #    leurs propres droits (bac à sable), sinon macOS refuse de les charger.
  for appex in "$APP"/Contents/PlugIns/*.appex; do
    [ -d "$appex" ] || continue
    codesign --force --sign - --timestamp=none --options runtime \
      --entitlements "$droits_apercu" "$appex"
    journal "Extension signée : ${appex##*/}"
  done

  # 3. L'appli, avec les droits de Blender (JIT, mémoire exécutable, bibliothèques non signées
  #    par la même équipe, micro et caméra).
  codesign --force --sign - --timestamp=none --options runtime --entitlements "$droits" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -3
  journal "Blender.app signée (ad hoc) en $(( $(date +%s) - t )) s"
}

dmg() {
  local dest="$1" volume scene monte t
  volume="Blender $BLENDER_VERSION Intel"
  scene="$HOME/dmg-scene"
  t=$(date +%s)
  mkdir -p "$dest"
  rm -rf "$scene" && mkdir -p "$scene"
  ditto "$APP" "$scene/$NOM_APP"
  ln -s /Applications "$scene/Applications"
  # ULMO (LZMA) : le plus compact, lu par macOS 10.15 et suivants (Blender exige macOS 13).
  hdiutil create -volname "$volume" -srcfolder "$scene" -fs HFS+ -format ULMO -ov \
    "$dest/$NOM_DMG" >/dev/null
  rm -rf "$scene"
  hdiutil verify -quiet "$dest/$NOM_DMG"
  journal "dmg : $NOM_DMG, $(taille "$dest/$NOM_DMG"), en $(( $(date +%s) - t )) s"

  # Contrôle du dmg tel qu'il sera téléchargé : signature intacte, Blender démarre.
  monte=$(mktemp -d)
  hdiutil attach -readonly -nobrowse -mountpoint "$monte" "$dest/$NOM_DMG" >/dev/null
  codesign --verify --deep --strict "$monte/$NOM_APP"
  "$monte/$NOM_APP/Contents/MacOS/Blender" --version | head -1 | tee -a "$MESURES/dmg.txt"
  hdiutil detach "$monte" -quiet || hdiutil detach "$monte" -force -quiet
  rmdir "$monte" 2>/dev/null || true

  (cd "$dest" && shasum -a 256 "$NOM_DMG" > "$NOM_DMG.sha256")
  journal "SHA-256 : $(cut -d' ' -f1 "$dest/$NOM_DMG.sha256")"
}

commande="${1:-}"
shift || true
case "$commande" in
  signer | dmg)
    "$commande" "$@"
    ;;
  *)
    sed -n '2,13p' "$0"
    exit 2
    ;;
esac
