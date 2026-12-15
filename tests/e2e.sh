#!/bin/bash
# =============================================================================
#  Test de bout en bout : reproduit le comportement de Wings (Pterodactyl)
#   - conteneur d'installation (root, /mnt/server + /mnt/install/install.sh)
#   - conteneur de jeu (UID 988, racine en lecture seule, /tmp en tmpfs, TTY)
#   - connexion SRP6 réelle + liste des royaumes
#   - arrêt depuis la "console" (commande du egg), puis 2e démarrage
# =============================================================================
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${IMAGE:-azerothcore-egg:test}"
EGG="${EGG:-egg-azerothcore-wotlk.json}"
WORK="${WORK:-/srv/egg-test}"
SERVER="$WORK/server"
NAME=egg-server

# Annotation GitHub lisible (limite ~4000 caractères) : sans couleurs ni lignes
# de progression (\r), on garde la fin du fichier.
clean_tail() {  # <fichier> <lignes>
    sudo cat "$1" 2> /dev/null | sed -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' -e 's/\r$//' -e 's/.*\r//' \
        | grep -v '^\s*$' | tail -n "$2" | tail -c 3800
}
annotate() {  # <titre> <fichier> [lignes]
    local title msg
    # Les propriétés d'une commande GitHub doivent échapper % : , \r \n
    title=$(printf '%s' "$1" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/,/%2C/g')
    msg=$(clean_tail "$2" "${3:-60}" | sed ':a;N;$!ba;s/%/%25/g;s/\n/%0A/g')
    [ -n "$msg" ] && echo "::error title=${title}::${msg}"
    return 0
}

annotate_install_failure() {
    annotate "Installation échouée" "$WORK/install.log" 40
    local cm="$SERVER/logs/cmake-configure.log"
    if sudo test -f "$cm"; then
        sudo grep -n -B2 -A25 "CMake Error" "$cm" > "$WORK/cmake-errors.log" 2> /dev/null || true
        if [ -s "$WORK/cmake-errors.log" ]; then
            annotate "CMake Error" "$WORK/cmake-errors.log" 60
        else
            annotate "cmake-configure.log" "$cm" 50
        fi
    fi
    grep -E -A6 "FAILED:| error: |fatal error:" "$WORK/install.log" | head -n 60 > "$WORK/compile-errors.log" || true
    [ -s "$WORK/compile-errors.log" ] && annotate "Erreurs de compilation" "$WORK/compile-errors.log" 60
    return 0
}

# Plantage : backtrace du premier core dump avec gdb (dans l'image, mêmes bibliothèques)
backtrace() {
    local core
    core=$(sudo sh -c "ls -tr '$SERVER'/core.* 2> /dev/null | head -n 1")
    [ -n "$core" ] || return 0
    echo "Core dump : $core"
    docker run --rm --user root --entrypoint bash -v "$SERVER:/home/container" "$IMAGE" -c "
        apt-get update -qq > /dev/null && apt-get install -y -qq --no-install-recommends gdb > /dev/null 2>&1
        gdb -q -batch -iex 'set solib-search-path /home/container/server/lib' \
            -ex 'bt 40' /home/container/server/bin/worldserver '/home/container/$(basename "$core")'
        echo '----- threads -----'
        gdb -q -batch -iex 'set solib-search-path /home/container/server/lib' \
            -ex 'thread apply all bt 6' /home/container/server/bin/worldserver '/home/container/$(basename "$core")'
    " > "$WORK/backtrace.txt" 2>&1 || true
    grep -E "^#|signal|Program terminated" "$WORK/backtrace.txt" | head -n 45 > "$WORK/bt-main.txt" || true
    annotate "Backtrace du plantage" "$WORK/bt-main.txt" 45
    sed -n '/----- threads -----/,$p' "$WORK/backtrace.txt" | grep -E "^Thread|^#" | head -n 80 > "$WORK/bt-threads.txt" || true
    annotate "Backtrace - tous les threads" "$WORK/bt-threads.txt" 80
}

fail() {
    echo "ÉCHEC : $*"
    docker logs "$NAME" > "$WORK/console.log" 2>&1 || true
    docker inspect -f 'ExitCode={{.State.ExitCode}} OOMKilled={{.State.OOMKilled}} Error={{.State.Error}} FinishedAt={{.State.FinishedAt}}' \
        "$NAME" > "$WORK/state.txt" 2>&1 || true
    annotate "État du conteneur" "$WORK/state.txt" 5
    annotate "E2E - $*" "$WORK/console.log" 70
    grep -E -i "erreur|error|fatal|failed|échec|warn" "$WORK/console.log" | head -n 40 > "$WORK/console-errors.log" || true
    annotate "Console - erreurs et avertissements" "$WORK/console-errors.log" 40
    backtrace
    for f in Server.log Errors.log DBErrors.log mysql-error.log authserver-console.log cmake-configure.log; do
        [ -f "$SERVER/logs/$f" ] && sudo cp "$SERVER/logs/$f" "$WORK/$f" && sudo chmod a+r "$WORK/$f" && annotate "$f" "$WORK/$f" 40
    done
    exit 1
}

# Lit toute la sortie (pas de grep -q : avec pipefail, docker logs recevrait SIGPIPE)
console_has() { docker logs "$NAME" 2>&1 | grep -cF "$1" > /dev/null; }

wait_log_count() {  # <texte> <nombre> <timeout s>
    local start
    start=$(date +%s)
    while [ "$(docker logs "$NAME" 2>&1 | grep -cF "$1" || true)" -lt "$2" ]; do
        if [ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2> /dev/null)" != "true" ]; then
            fail "le conteneur s'est arrêté avant « $1 »"
        fi
        [ $(($(date +%s) - start)) -gt "$3" ] && fail "délai dépassé en attendant « $1 »"
        sleep 10
    done
    echo "OK : « $1 » ($(($(date +%s) - start)) s)"
}

stop_server() {
    python3 tests/send_command.py "$NAME" "server shutdown 1"
    local code
    code=$(timeout 600 docker wait "$NAME") || fail "le serveur ne s'est pas arrêté après la commande d'arrêt"
    [ "$code" = "0" ] || fail "code de sortie $code après l'arrêt"
    docker logs "$NAME" 2>&1 | tail -n 15
    console_has "MySQL arrêté" || fail "MySQL n'a pas été arrêté proprement"
    sudo grep -q "Shutdown complete" "$SERVER/logs/mysql-error.log" || fail "mysqld n'a pas terminé proprement"
    echo "OK : arrêt propre (code 0)"
}

# --------------------------------------------------------------------------
echo "::group::Préparation"
docker rm -f "$NAME" > /dev/null 2>&1 || true
sudo rm -rf "$WORK"
sudo mkdir -p "$SERVER" "$WORK/install"
sudo chown -R "$(id -u):$(id -g)" "$WORK"
# Core dumps écrits dans le dossier du serveur (chemin vu depuis le conteneur)
echo "/home/container/core.%e.%p" | sudo tee /proc/sys/kernel/core_pattern > /dev/null
python3 - "$EGG" "$WORK" << 'PY'
import json, os, sys
egg = json.load(open(sys.argv[1], encoding="utf-8"))
work = sys.argv[2]
open(f"{work}/install/install.sh", "w", encoding="utf-8").write(egg["scripts"]["installation"]["script"])
env = {v["env_variable"]: v["default_value"] for v in egg["variables"]}
env.update({
    "MODULES_LIST": os.environ.get("MODULES", "mod-autobalance"),
    "ADMIN_USERNAME": "admin", "ADMIN_PASSWORD": "Test1234",
    "REALM_ADDRESS": "127.0.0.1", "REALM_NAME": "CI Realm",
    "SERVER_MEMORY": "12288", "SERVER_IP": "0.0.0.0", "SERVER_PORT": "3724", "TZ": "UTC",
    "AC_NO_STRIP": "1", "AC_CORE_DUMPS": "1",
})
# Variantes de la matrice CI (E2E_USE_JEMALLOC, E2E_EXTRA_CMAKE_FLAGS, ...)
for k, v in os.environ.items():
    if k.startswith("E2E_") and k[4:] in env:
        env[k[4:]] = v
with open(f"{work}/env.list", "w", encoding="utf-8") as f:
    for k, v in env.items():
        f.write(f"{k}={v}\n")
print(open(f"{work}/env.list").read())
PY
echo "::endgroup::"

# --------------------------------------------------------------------------
echo "::group::Installation (conteneur d'installation Wings)"
T0=$(date +%s)
docker run --rm --name egg-install \
    -v "$SERVER:/mnt/server" -v "$WORK/install:/mnt/install" \
    --env-file "$WORK/env.list" \
    "$IMAGE" bash /mnt/install/install.sh 2>&1 | tee "$WORK/install.log" \
    || { annotate_install_failure; exit 1; }
echo "::endgroup::"
echo "::notice title=Installation::terminée en $(( ($(date +%s) - T0) / 60 )) min"
sudo test -x "$SERVER/server/bin/worldserver" || { annotate "worldserver absent après installation" "$WORK/install.log" 80; exit 1; }
sudo chown -R 988:988 "$SERVER"

# --------------------------------------------------------------------------
run_server() {
    docker run -d --name "$NAME" -t -i \
        --user 988:988 --read-only --tmpfs /tmp:rw,exec,nosuid,size=100m \
        --security-opt no-new-privileges \
        --cap-drop setpcap --cap-drop mknod --cap-drop audit_write --cap-drop net_raw --cap-drop dac_override \
        --cap-drop fowner --cap-drop fsetid --cap-drop net_bind_service --cap-drop sys_chroot --cap-drop setfcap \
        --memory 12g --cpus 4 \
        -v "$SERVER:/home/container" -w /home/container \
        --env-file "$WORK/env.list" -e STARTUP="bash ./start.sh" \
        -p 127.0.0.1:3724:3724 -p 127.0.0.1:8085:8085 \
        "$IMAGE" > /dev/null
}

echo "::group::Premier démarrage (création MySQL + import SQL)"
T0=$(date +%s)
run_server
wait_log_count "(worldserver-daemon) ready" 1 3600
wait_log_count "Serveur AzerothCore prêt" 1 300
echo "::endgroup::"
echo "::notice title=Premier démarrage::prêt en $(( ($(date +%s) - T0) / 60 )) min"

python3 tests/auth_check.py --user admin --password Test1234 --expect "CI Realm" --expect "127.0.0.1:8085" \
    || fail "connexion SRP6 / liste des royaumes"

# Modules : sources présentes et réglages exigés appliqués
for m in ${MODULES:-mod-autobalance}; do
    [ "$m" = "mod-eluna" ] && m="mod-ale"   # renommé : le dossier doit s'appeler mod-ale
    sudo test -d "$SERVER/azerothcore/modules/$m/.git" || fail "module $m absent des sources"
done
if [[ " ${MODULES:-} " == *" mod-eluna "* ]]; then
    sudo grep -q '^ALE.ScriptPath = "/home/container/lua_scripts"' "$SERVER/server/etc/modules/mod_ale.conf" \
        || fail "ALE.ScriptPath non configuré"
fi
if [[ " ${MODULES:-} " == *" mod-individual-progression "* ]]; then
    sudo grep -qE "^EnablePlayerSettings = 1$" "$SERVER/server/etc/worldserver.conf" || fail "EnablePlayerSettings non activé"
    sudo grep -qE "^DBC.EnforceItemAttributes = 0$" "$SERVER/server/etc/worldserver.conf" || fail "DBC.EnforceItemAttributes non désactivé"
fi

echo "::group::Arrêt propre"
stop_server
echo "::endgroup::"

# --------------------------------------------------------------------------
echo "::group::Second démarrage (sans réimport)"
docker start "$NAME" > /dev/null
wait_log_count "(worldserver-daemon) ready" 2 1200
wait_log_count "Serveur AzerothCore prêt" 2 300
[ "$(docker logs "$NAME" 2>&1 | grep -c "auto populating" || true)" -le 3 ] || fail "les bases ont été réimportées"
console_has "Sauvegarde SQL" || fail "aucune sauvegarde SQL au 2e démarrage"
python3 tests/auth_check.py --user admin --password Test1234 --expect "127.0.0.1:8085" || fail "connexion après redémarrage"
stop_server
echo "::endgroup::"

ls -la "$SERVER/backups" || true
echo "::notice title=E2E::installation, import SQL, connexion SRP6, arrêt propre et redémarrage : OK"
echo "E2E OK"
