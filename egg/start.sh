#!/bin/bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Egg Pterodactyl : lanceur (commande de démarrage)
#  Généré à l'installation. La logique complète est dans scripts/server.sh :
#    MySQL -> authserver (arrière-plan, auto-relance) -> worldserver (console)
#  Les scripts sont resynchronisés avec l'image Docker à chaque démarrage
#  (créez le fichier .egg/no-script-sync pour garder vos modifications).
# =============================================================================
export SERVER_DIR=/home/container
cd "$SERVER_DIR" || exit 1

EGG_IMAGE_DIR=/opt/azerothcore-egg
if [ -d "$EGG_IMAGE_DIR/scripts" ] && [ ! -f .egg/no-script-sync ]; then
    if ! cmp -s "$EGG_IMAGE_DIR/scripts/VERSION" scripts/VERSION 2> /dev/null; then
        mkdir -p scripts
        cp -f "$EGG_IMAGE_DIR"/scripts/* scripts/
        chmod +x scripts/*.sh scripts/*.py 2> /dev/null
        echo "[AzerothCore] Scripts de l'egg synchronisés avec l'image (version $(cut -c1-12 scripts/VERSION))"
    fi
fi

if [ ! -f scripts/server.sh ]; then
    echo "[AzerothCore] ERREUR : scripts/server.sh introuvable. Réinstallez le serveur depuis le panel."
    exit 1
fi
exec bash scripts/server.sh "$@"
