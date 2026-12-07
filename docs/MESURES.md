# Mesures

Ce que coûte chaque passage sur `macos-15-intel` : durées, disque, échecs. Les chiffres viennent des journaux des runs (artifact `journaux-relais-N` et résumé du job).

## Machine

Relevé du 07/12/2026 (run 47720100269) :

- Intel Core i7-8700B à 3,2 GHz, 4 cœurs, 14 Go de mémoire, macOS 15.7.9.
- 20 Xcode installés, de 16.0 à 26.3 (`Xcode.app` pointe sur la version par défaut). La recette prend Xcode 26.1.1 (SDK macOS 26.1).
- Disque : 108 Go libres au départ, 248 Go après nettoyage, bien au-delà des 14 Go garantis. Les gros gains : Android (88 Go), simulateurs (8 Go), .NET (6 Go), chaque Xcode retiré (4 Go, de 30 à 47 s).
- Homebrew : 143 formules déjà là, dont python@3.14 et meson 1.12.0. Les outils manquants s’installent en 8 s.

## Passages

| Date | Run | Cibles | Relais | Préparation | Configuration | Compilation | Disque libre (début, fin) | État transmis | Résultat |
|---|---|---|---|---|---|---|---|---|---|
| 07/12/2026 | 47719692355 | external_python | 0 | | | | | | Refusé au lancement : `minutes` arrivait en texte |
| 07/12/2026 | 47720100269 | external_python | 1 | 449 s | 283 s, 123 archives, 2,3 Go | 6 min 53 s | 108 Go, 244 Go | aucun (fini) | Réussi : bzip2, ffi, lzma, python, sqlite, ssl, zlib |

## Blender

| Date | Run | Jusqu’à | Préparation | Sources | Bibliothèques | Compilation | Tests et .dmg | Résultat |
|---|---|---|---|---|---|---|---|---|
| 07/12/2026 | 47733747831 | sources | 53 s, sans nettoyage (108 Go libres) | clone 33 s (457 Mo), LFS 17 s (512 Mo), aucun pointeur hors `tests/` | | | | Réussi |

## Échecs et correctifs

- Run 47719692355 : `Unexpected value '35'`. Une valeur saisie au lancement d’un `workflow_dispatch` arrive en texte, et le workflow appelé l’attendait en nombre. `minutes` est désormais un texte, contrôlé par le shell.
- Run 47720100269 : masquer tout `/usr/local/lib` casse meson, qui a besoin des dossiers `python3.x` de Homebrew. Le masque ne retire plus que les bibliothèques (`*.dylib`, `*.a`, `*.la`, `*.so`, `pkgconfig`, `cmake`). Dans ce passage, le compilateur n’a pris dans `/usr/local` que des outils (`ginstall`, `msgfmt`).
