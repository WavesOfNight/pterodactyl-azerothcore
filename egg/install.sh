#!/bin/bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Script d'installation Pterodactyl
#
#   1. clone azerothcore/azerothcore-wotlk (CORE_REPO / CORE_BRANCH)
#   2. ajoute les modules de MODULES_LIST (mod-eluna, mod-autobalance, ...)
#   3. compile avec Clang + Ninja + LLD (BUILD_TYPE, TOOLS_BUILD, CPU_TARGET)
#      -DWITH_WARNINGS=0 -DSCRIPTS=static -DMODULES=static, Boost statique
#   4. télécharge les données client dbc/maps/vmaps/mmaps (DATA_URL)
#   5. génère authserver.conf / worldserver.conf depuis les .conf.dist
#   Les bases MySQL et le compte MJ sont créés automatiquement au 1er démarrage.
#
#  "Réinstaller" depuis le panel = METTRE À JOUR : sources récupérées et
#  recompilation incrémentale. Configs, données, bases et comptes sont conservés.
# =============================================================================
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive HOME=/root
EGG_IMAGE_DIR=/opt/azerothcore-egg
EGG_RAW="https://raw.githubusercontent.com/__GH_REPOSITORY__/main"

echo "======================================================================"
echo " AzerothCore WotLK 3.3.5a : installation / mise à jour ($(date -u '+%F %T UTC'))"
echo "======================================================================"

# Les binaires embarquent des chemins absolus : on compile sous /home/container
# (chemin du conteneur de jeu), qui pointe ici vers /mnt/server.
mkdir -p /mnt/server
if [ "$(readlink -f /home/container)" != "/mnt/server" ]; then
    rm -rf /home/container
    mkdir -p /home
    ln -sfn /mnt/server /home/container
fi
export SERVER_DIR=/home/container
cd /home/container || exit 1

# Scripts de l'egg : fournis par l'image Docker, sinon téléchargés depuis GitHub
mkdir -p scripts .egg
if [ -d "$EGG_IMAGE_DIR/scripts" ]; then
    cp -f "$EGG_IMAGE_DIR"/scripts/* scripts/
    cp -f "$EGG_IMAGE_DIR/start.sh" start.sh
else
    command -v curl > /dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq curl ca-certificates > /dev/null; }
    for f in common.sh build.sh server.sh create_account.py module_compat.py; do
        curl -fsSL "$EGG_RAW/scripts/$f" -o "scripts/$f" || { echo "ERREUR : téléchargement de scripts/$f impossible"; exit 1; }
    done
    curl -fsSL "$EGG_RAW/egg/start.sh" -o start.sh || { echo "ERREUR : téléchargement de start.sh impossible"; exit 1; }
    echo "github-main" > scripts/VERSION
fi
chmod +x start.sh scripts/*.sh scripts/*.py

# Sources + modules + compilation + installation dans server/
build_rc=0
bash scripts/build.sh --update || build_rc=$?
if [ "$build_rc" = "2" ]; then
    echo "ERREUR : récupération des sources impossible (voir le message ci-dessus)."
    echo "Après correction, redémarrez simplement le serveur : la compilation se fera au démarrage."
    exit 1
elif [ "$build_rc" != "0" ]; then
    echo "ERREUR : la compilation a échoué (voir ci-dessus et logs/cmake-*.log)."
    echo "Si l'erreur mentionne « Killed » ou « signal 9 » : allouez plus de RAM (4 Go minimum) puis réinstallez."
    echo "Si elle vient d'un module (chemin modules/...) : retirez-le de MODULES_LIST ou signalez-le à son auteur."
    exit 1
fi

# Données client (dbc / maps / vmaps / mmaps)
# shellcheck source=/dev/null
source scripts/common.sh
section "Données client"
ensure_client_data || warn "Données client non installées : nouvel essai automatique au démarrage."

# Arborescence et exclusions des sauvegardes Pterodactyl
mkdir -p logs backups data lua_scripts
cat > .pteroignore << 'EOF'
# Exclus des sauvegardes Pterodactyl (reconstruit automatiquement)
azerothcore/build/
.egg/tmp/
EOF

section "Installation terminée"
ok "AzerothCore est compilé et prêt."
ok "Démarrez le serveur : MySQL, les bases (import SQL ~5-15 min la 1re fois) et le compte MJ"
ok "seront créés automatiquement. Identifiants affichés dans la console et dans CONNEXION.txt."
exit 0
