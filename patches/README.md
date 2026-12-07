# Correctifs

Un fichier par problème, au format `git apply`, appliqué dans l’ordre alphabétique :

- `patches/<version>/deps/*.patch` : sur `build_files/` avant la compilation des bibliothèques (`scripts/deps-relais.sh sources`) ;
- `patches/<version>/blender/*.patch` : sur le code de Blender avant sa compilation.

Chaque correctif commence par quelques lignes qui disent l’erreur corrigée, le run où elle est apparue et pourquoi le correctif est sûr. Aucun pour l’instant.
