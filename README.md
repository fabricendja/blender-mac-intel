# Blender pour Mac Intel (non officiel)

> **En préparation.** Aucune version n’est encore disponible au téléchargement : ce dépôt contient la recette de compilation, en cours d’essai.

> Compilation **non officielle, sans lien avec la Blender Foundation**. Blender est une marque de la Blender Foundation. La version officielle se trouve sur [blender.org](https://www.blender.org).

## Pourquoi ce dépôt

Depuis Blender 5.0, la Blender Foundation ne publie plus de version pour les Mac à processeur Intel. La dernière version officielle pour ces Mac est la 4.5 LTS, corrigée jusqu’en juillet 2027. Le code de Blender sait encore viser l’architecture x86_64. Ce qui manque, ce sont les bibliothèques précompilées pour ces Mac et une machine pour tout compiler.

Ce dépôt recompile Blender 5.3.0 pour les Mac Intel à partir du code source officiel. Les seules modifications, s’il en faut, sont des correctifs propres au x86_64, rangés dans [patches/](patches/) avec la raison de chacun.

## Ce qu’il faudra

- Un Mac à processeur Intel sous macOS 13 Ventura ou plus récent.
- Cycles calcule sur le processeur seulement : depuis Blender 4.3, le rendu Cycles par Metal exige une puce Apple.
- L’affichage 3D et EEVEE passent par Metal. Le code garde ses chemins pour les cartes graphiques Intel et AMD, mais la Blender Foundation ne les teste plus depuis la 5.0 : les premiers essais diront ce qu’ils valent.

## Comment c’est fabriqué

Tout se compile sur les machines Mac Intel de GitHub Actions (`macos-15-intel`), à partir du tag officiel `v5.3.0`.

1. [deps.yml](.github/workflows/deps.yml) compile les bibliothèques (`build_files/build_environment`) pour x86_64. La compilation complète dépasse les 6 h permises à un job, alors elle avance par relais : chaque job reprend l’état du précédent.
2. `blender.yml` (à venir) compile Blender avec ces bibliothèques, vérifie la version, l’architecture de chaque binaire et le rendu Cycles d’une image, puis fabrique le `.dmg`.

Les durées, l’espace disque et les échecs relevés à chaque passage sont notés dans [docs/MESURES.md](docs/MESURES.md).

## Licence

Blender est distribué sous licence GNU GPL version 2 ou ultérieure, et cette recette aussi (voir [LICENSE](LICENSE)). Chaque version publiée indiquera les sources exactes qui ont servi.

---

## English

> **Work in progress.** No build is available for download yet.

> **Unofficial build, not affiliated with the Blender Foundation.** Blender is a trademark of the Blender Foundation. Official builds are at [blender.org](https://www.blender.org).

Blender 5.0 dropped official builds for Intel Macs, and 4.5 LTS (supported until July 2027) is the last one. This repository rebuilds Blender 5.3.0 for Intel Macs running macOS 13 Ventura or later, from the official source. Any x86_64-specific fixes live in [patches/](patches/), one file per problem.

Cycles renders on the CPU only, since Cycles on Metal has required Apple silicon since 4.3. The viewport and EEVEE use Metal; the code still supports Intel and AMD GPUs, but the Blender Foundation stopped testing them in 5.0.

Everything is built on GitHub's Intel macOS runners. `deps.yml` builds the libraries in a chain of jobs, each under the 6-hour limit, and `blender.yml` (coming) builds Blender, runs smoke tests and packages the `.dmg`. The recipe is licensed GPL-2.0-or-later, like Blender.
