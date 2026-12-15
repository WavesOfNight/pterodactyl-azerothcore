#!/bin/bash
# =============================================================================
#  Entrypoint Pterodactyl (même convention que les images "yolks")
#  Wings fournit la commande de démarrage dans $STARTUP.
# =============================================================================
cd /home/container || exit 1

# IP interne du conteneur (convention Pterodactyl)
INTERNAL_IP=$(ip route get 1 2>/dev/null | awk '{print $(NF-2); exit}')
export INTERNAL_IP

# Remplace les {{VARIABLE}} de Pterodactyl par ${VARIABLE}
MODIFIED_STARTUP=$(echo -e "${STARTUP:-bash ./start.sh}" | sed -e 's/{{/${/g' -e 's/}}/}/g')
printf '\033[1m\033[33mcontainer@pterodactyl~ \033[0m%s\n' "${MODIFIED_STARTUP}"

# shellcheck disable=SC2086
eval exec ${MODIFIED_STARTUP}
