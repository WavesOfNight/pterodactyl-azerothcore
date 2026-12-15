#!/bin/bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Egg Pterodactyl
#  scripts/server.sh : démarrage complet du serveur
#
#   1. (option AUTO_UPDATE) mise à jour + recompilation incrémentale
#   2. données client (dbc/maps/vmaps/mmaps) téléchargées si absentes
#   3. MySQL embarqué (ou externe) + création des bases + sauvegarde SQL
#   4. injection de la configuration (sed) + optimisations anti-lag
#   5. authserver en arrière-plan avec relance automatique
#   6. worldserver au premier plan (console Pterodactyl interactive)
#   7. arrêt propre : sauvegarde des joueurs -> authserver -> MySQL
# =============================================================================
set -uo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$(readlink -f "$0")")/common.sh"
cd "$SERVER_DIR" || exit 1

STOPPING=0
WS_PID=""
AUTH_SUP_PID=""
MYSQL_PID=""
WATCH_PID=""
CHILD_PID=""
EXIT_CODE=0

# =============================================================================
#  Signaux, console et arrêt
# =============================================================================
on_signal() {
    STOPPING=1
    if [ -n "$WS_PID" ] && kill -0 "$WS_PID" 2> /dev/null; then
        warn "Signal $1 reçu : arrêt propre du worldserver (sauvegarde des joueurs)..."
        kill -TERM "$WS_PID" 2> /dev/null
    else
        warn "Signal $1 reçu : arrêt..."
        [ -n "$CHILD_PID" ] && kill_tree "$CHILD_PID" TERM
        shutdown_all 0
    fi
}
trap 'on_signal TERM' TERM
trap 'on_signal INT' INT
trap '' HUP

is_stop_command() {
    local l="${1,,}"
    l="${l//$'\r'/}"
    l="${l#"${l%%[![:space:]]*}"}"
    l="${l%"${l##*[![:space:]]}"}"
    l="${l#.}"
    l="${l#!}"
    case "$l" in
        "server shutdown"*|"server exit"*|stop|exit|quit|end) return 0 ;;
    esac
    return 1
}

# Lance une commande en arrière-plan en surveillant la console : le bouton
# "Stop" du panel fonctionne même pendant une compilation ou un téléchargement.
run_interruptible() {
    local line rc
    "$@" &
    CHILD_PID=$!
    while kill -0 "$CHILD_PID" 2> /dev/null; do
        if read -r -t 2 line; then
            if is_stop_command "$line"; then
                warn "Arrêt demandé : interruption de l'étape en cours..."
                kill_tree "$CHILD_PID" TERM
                wait "$CHILD_PID" 2> /dev/null
                CHILD_PID=""
                shutdown_all 0
            elif [ -n "${line//[[:space:]]/}" ]; then
                warn "Le serveur n'est pas encore démarré : commande « ${line//$'\r'/} » ignorée."
            fi
        else
            rc=$?
            [ "$rc" -le 128 ] && sleep 2
        fi
    done
    wait "$CHILD_PID"
    rc=$?
    CHILD_PID=""
    return $rc
}

# Pause qui écoute la console ; renvoie 1 si un arrêt est demandé
interruptible_sleep() {
    local end line
    end=$(( $(date +%s) + $1 ))
    while [ "$(date +%s)" -lt "$end" ]; do
        if read -r -t 1 line; then
            is_stop_command "$line" && return 1
        else
            [ $? -le 128 ] && sleep 1
        fi
    done
    return 0
}

stop_pid() {
    local pid="$1" name="$2" timeout="${3:-30}" i
    [ -n "$pid" ] || return 0
    kill -0 "$pid" 2> /dev/null || return 0
    kill -TERM "$pid" 2> /dev/null
    for ((i = 0; i < timeout * 2; i++)); do
        kill -0 "$pid" 2> /dev/null || return 0
        sleep 0.5
    done
    warn "$name ne répond pas : arrêt forcé"
    kill_tree "$pid" KILL
}

shutdown_all() {
    local code="${1:-0}"
    trap - TERM INT
    [ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2> /dev/null
    if [ -n "$AUTH_SUP_PID" ]; then
        log "Arrêt de l'authserver..."
        stop_pid "$AUTH_SUP_PID" "authserver" 20
    fi
    stop_internal_mysql
    ok "Serveur arrêté proprement."
    exit "$code"
}

# =============================================================================
#  MySQL embarqué (DB_MODE=internal)
# =============================================================================
write_mysql_cnf() {
    local mem pool net
    mem=$(detect_memory_mb)
    if   [ "$mem" -le 3072 ];  then pool=256
    elif [ "$mem" -le 6144 ];  then pool=512
    elif [ "$mem" -le 12288 ]; then pool=1024
    else pool=2048
    fi
    if is_uint "$DB_EXPOSE_PORT" && [ "$DB_EXPOSE_PORT" -gt 0 ]; then
        net="port                    = $DB_EXPOSE_PORT
bind-address            = 0.0.0.0"
    else
        net="skip-networking"
    fi
    cat > "$MYSQL_HOME/my.cnf" << EOF
# Généré automatiquement à chaque démarrage par l'egg AzerothCore
[mysqld]
datadir                 = $MYSQL_DATA
socket                  = $MYSQL_SOCK
pid-file                = $MYSQL_RUN/mysqld.pid
tmpdir                  = $MYSQL_HOME/tmp
secure-file-priv        = $MYSQL_HOME/files
log-error               = $AC_LOGS/mysql-error.log
log_error_verbosity     = 2
$net
mysqlx                  = OFF
skip-name-resolve
disable-log-bin
performance_schema      = OFF
character-set-server    = utf8mb4
collation-server        = utf8mb4_general_ci
max_connections         = 250
max_allowed_packet      = 1G
table_open_cache        = 4000
thread_cache_size       = 32
innodb_buffer_pool_size = ${pool}M
innodb_redo_log_capacity = 512M
innodb_flush_log_at_trx_commit = 2
innodb_file_per_table   = ON
$( [ "$(id -u)" = "0" ] && echo "user                    = root" )
EOF
    MYSQL_POOL_MB=$pool
}

init_internal_mysql() {
    mkdir -p "$MYSQL_DATA" "$MYSQL_RUN" "$MYSQL_HOME/tmp" "$MYSQL_HOME/files" "$AC_LOGS"
    chmod 750 "$MYSQL_HOME" "$MYSQL_DATA" 2> /dev/null || true
    write_mysql_cnf
    [ -d "$MYSQL_DATA/mysql" ] && return 0
    if [ -n "$(ls -A "$MYSQL_DATA" 2> /dev/null)" ]; then
        warn "Dossier mysql/data incomplet : déplacé vers mysql/data.broken"
        rm -rf "$MYSQL_HOME/data.broken"
        mv "$MYSQL_DATA" "$MYSQL_HOME/data.broken"
        mkdir -p "$MYSQL_DATA"
    fi
    log "Initialisation de MySQL embarqué (première fois)..."
    if ! mysqld --defaults-file="$MYSQL_HOME/my.cnf" --initialize-insecure > /dev/null 2>&1; then
        tail -n 20 "$AC_LOGS/mysql-error.log" 2> /dev/null
        err "Échec de l'initialisation de MySQL (voir logs/mysql-error.log)"
        return 1
    fi
    ok "MySQL initialisé"
}

start_internal_mysql() {
    local i
    rm -f "$MYSQL_SOCK" "$MYSQL_SOCK.lock" "$MYSQL_RUN/mysqld.pid"
    log "Démarrage de MySQL embarqué ($(mysqld --version 2> /dev/null | grep -oE 'Ver [0-9.]+' | cut -d' ' -f2), buffer pool ${MYSQL_POOL_MB} Mo)..."
    mysqld --defaults-file="$MYSQL_HOME/my.cnf" > /dev/null 2>&1 < /dev/null &
    MYSQL_PID=$!
    for ((i = 1; i <= 600; i++)); do
        if mysql_root -e "SELECT 1" > /dev/null 2>&1; then
            ok "MySQL prêt"
            return 0
        fi
        if ! kill -0 "$MYSQL_PID" 2> /dev/null; then
            tail -n 25 "$AC_LOGS/mysql-error.log" 2> /dev/null
            err "MySQL s'est arrêté au démarrage (voir logs/mysql-error.log)"
            MYSQL_PID=""
            return 1
        fi
        [ $((i % 30)) -eq 0 ] && log "MySQL démarre encore (récupération après un arrêt brutal ?)..."
        interruptible_sleep 1 || shutdown_all 0
    done
    err "MySQL n'a pas démarré en 10 minutes"
    return 1
}

stop_internal_mysql() {
    local i
    [ -n "$MYSQL_PID" ] || return 0
    kill -0 "$MYSQL_PID" 2> /dev/null || return 0
    log "Arrêt propre de MySQL..."
    mysql_root -e "SHUTDOWN" > /dev/null 2>&1 || kill -TERM "$MYSQL_PID" 2> /dev/null
    for ((i = 0; i < 240; i++)); do
        if ! kill -0 "$MYSQL_PID" 2> /dev/null; then
            ok "MySQL arrêté"
            MYSQL_PID=""
            return 0
        fi
        sleep 0.5
    done
    warn "MySQL ne s'arrête pas : arrêt forcé"
    kill -KILL "$MYSQL_PID" 2> /dev/null
    MYSQL_PID=""
}

setup_internal_databases() {
    local u p sql db
    u=$(sql_escape "$DB_USER_EFF")
    p=$(sql_escape "$DB_PASS_EFF")
    sql="CREATE USER IF NOT EXISTS '$u'@'localhost' IDENTIFIED BY '$p';
ALTER USER '$u'@'localhost' IDENTIFIED BY '$p';"
    if is_uint "$DB_EXPOSE_PORT" && [ "$DB_EXPOSE_PORT" -gt 0 ]; then
        sql+="
CREATE USER IF NOT EXISTS '$u'@'%' IDENTIFIED BY '$p';
ALTER USER '$u'@'%' IDENTIFIED BY '$p';"
    else
        sql+="
DROP USER IF EXISTS '$u'@'%';"
    fi
    for db in "$(db_name_of "$AUTH_INFO")" "$(db_name_of "$WORLD_INFO")" "$(db_name_of "$CHAR_INFO")"; do
        sql+="
CREATE DATABASE IF NOT EXISTS \`$db\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
GRANT ALL PRIVILEGES ON \`$db\`.* TO '$u'@'localhost';"
        if is_uint "$DB_EXPOSE_PORT" && [ "$DB_EXPOSE_PORT" -gt 0 ]; then
            sql+="
GRANT ALL PRIVILEGES ON \`$db\`.* TO '$u'@'%';"
        fi
    done
    sql+="
FLUSH PRIVILEGES;"
    if ! mysql_root -e "$sql"; then
        err "Impossible de créer les bases / l'utilisateur MySQL"
        return 1
    fi
    ok "Bases prêtes : $(db_name_of "$AUTH_INFO"), $(db_name_of "$WORLD_INFO"), $(db_name_of "$CHAR_INFO") (utilisateur $DB_USER_EFF)"
}

# Si le tout premier import a été interrompu (arrêt forcé...), on repart de zéro
first_boot_guard() {
    local tables accounts chars
    [ -f "$AC_STATE/db_ready" ] && return 0
    tables=$(db_table_count "$WORLD_INFO")
    if ! is_uint "${tables:-}" || [ "$tables" -eq 0 ]; then
        log "Premier démarrage : AzerothCore va créer et remplir les bases automatiquement (5 à 15 min)."
        return 0
    fi
    accounts=$(db_scalar "$AUTH_INFO" "SELECT COUNT(*) FROM account")
    chars=$(db_scalar "$CHAR_INFO" "SELECT COUNT(*) FROM characters")
    if [ "${accounts:-0}" = "0" ] && [ "${chars:-0}" = "0" ] && [ "$DB_MODE" = "internal" ]; then
        warn "Le premier import des bases n'est pas allé au bout : réinitialisation complète..."
        mysql_root -e "DROP DATABASE IF EXISTS \`$(db_name_of "$AUTH_INFO")\`; DROP DATABASE IF EXISTS \`$(db_name_of "$WORLD_INFO")\`; DROP DATABASE IF EXISTS \`$(db_name_of "$CHAR_INFO")\`;" || return 1
        setup_internal_databases || return 1
        log "Les bases vont être recréées (5 à 15 min)."
    else
        date -u > "$AC_STATE/db_ready"
    fi
}

# =============================================================================
#  MySQL externe (DB_MODE=external)
# =============================================================================
check_external_db() {
    local tries=0 info db
    log "Connexion à MySQL externe ($DB_HOST:$DB_PORT, utilisateur $DB_USER_EFF)..."
    until mysql_server "$AUTH_INFO" -e "SELECT 1" > /dev/null 2> "$AC_TMP/mysql.err"; do
        tries=$((tries + 1))
        if [ "$tries" -ge 24 ]; then
            err "MySQL injoignable : $(head -c 300 "$AC_TMP/mysql.err")"
            return 1
        fi
        [ "$tries" -eq 1 ] && warn "MySQL injoignable ($(head -c 200 "$AC_TMP/mysql.err")) : nouvel essai toutes les 5 s..."
        interruptible_sleep 5 || shutdown_all 0
    done
    for info in "$AUTH_INFO" "$WORLD_INFO" "$CHAR_INFO"; do
        db=$(db_name_of "$info")
        mysql_q "$info" -e "SELECT 1" > /dev/null 2>&1 && continue
        if mysql_server "$info" -e "CREATE DATABASE IF NOT EXISTS \`$db\` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci" 2> "$AC_TMP/mysql.err"; then
            ok "Base $db créée"
        else
            err "La base '$db' n'existe pas et ne peut pas être créée : $(head -c 300 "$AC_TMP/mysql.err")"
            err "Créez-la (onglet Databases du panel ou à la main) puis renseignez son nom dans les variables."
            return 1
        fi
    done
    ok "MySQL externe OK"
}

# =============================================================================
#  Sauvegarde SQL (auth + characters) à chaque démarrage
# =============================================================================
backup_databases() {
    local f
    is_uint "$BACKUP_KEEP" || BACKUP_KEEP=5
    [ "$BACKUP_KEEP" -gt 0 ] || return 0
    [ -f "$AC_STATE/db_ready" ] || return 0
    db_table_exists "$CHAR_INFO" characters || return 0
    mkdir -p "$AC_BACKUPS"
    f="$AC_BACKUPS/sql-$(date +%Y%m%d-%H%M%S).sql.gz"
    log "Sauvegarde SQL (auth + characters) -> backups/$(basename "$f")"
    if { dump_database "$AUTH_INFO" && dump_database "$CHAR_INFO"; } 2> "$AC_TMP/dump.err" | gzip -6 > "$f.part"; then
        mv "$f.part" "$f"
    else
        rm -f "$f.part"
        warn "Sauvegarde SQL échouée : $(head -c 300 "$AC_TMP/dump.err")"
    fi
    # shellcheck disable=SC2012
    ls -1t "$AC_BACKUPS"/sql-*.sql.gz 2> /dev/null | tail -n +$((BACKUP_KEEP + 1)) | xargs -r rm -f
}

# =============================================================================
#  Configuration + optimisations
# =============================================================================
compute_tuning() {
    CPUS=$(detect_cpus)
    MEM_MB=$(detect_memory_mb)
    if [ "$CPUS" -le 2 ]; then MAP_THREADS=$CPUS; else MAP_THREADS=$((CPUS - 1)); fi
    [ "$MAP_THREADS" -gt 16 ] && MAP_THREADS=16
    NET_THREADS=2
    [ "$CPUS" -le 1 ] && NET_THREADS=1
    CHAR_WORKERS=2
    [ "$CPUS" -ge 4 ] && CHAR_WORKERS=4
    case "${PERF_PROFILE,,}" in
        blizzlike)        VIS_CONT=100; VIS_INST=170; VIS_BG=250 ;;
        performance|perf) VIS_CONT=75;  VIS_INST=110; VIS_BG=150 ;;
        *)                VIS_CONT=90;  VIS_INST=140; VIS_BG=200; PERF_PROFILE=balanced ;;
    esac
    case "${REALM_TYPE,,}" in
        pvp|1)            GAME_TYPE=1 ;;
        rp|6)             GAME_TYPE=6 ;;
        rppvp|rp-pvp|8)   GAME_TYPE=8 ;;
        *)                GAME_TYPE=0 ;;
    esac
}

apply_configuration() {
    local WS="$AC_ETC/worldserver.conf" AS="$AC_ETC/authserver.conf" mysql_exe
    [ -f "$WS" ] || cp "$WS.dist" "$WS"
    [ -f "$AS" ] || cp "$AS.dist" "$AS"
    mysql_exe=$(command -v mysql)

    # --- Toujours injecté : bases, ports, chemins --------------------------
    set_conf "$AS" LoginDatabaseInfo "\"$AUTH_INFO\""
    set_conf "$AS" RealmServerPort "$AUTH_PORT"
    set_conf "$AS" BindIP '"0.0.0.0"'
    set_conf "$AS" LogsDir "\"$AC_LOGS\""
    set_conf "$AS" TempDir "\"$AC_TMP\""
    set_conf "$AS" SourceDirectory "\"$AC_SRC\""
    set_conf "$AS" MySQLExecutable "\"$mysql_exe\""
    set_conf "$AS" PidFile '""'
    set_conf "$AS" Updates.EnableDatabases 0      # c'est le worldserver qui gère toutes les bases

    set_conf "$WS" LoginDatabaseInfo "\"$AUTH_INFO\""
    set_conf "$WS" WorldDatabaseInfo "\"$WORLD_INFO\""
    set_conf "$WS" CharacterDatabaseInfo "\"$CHAR_INFO\""
    set_conf "$WS" WorldServerPort "$WORLD_PORT"
    set_conf "$WS" BindIP '"0.0.0.0"'
    set_conf "$WS" RealmID "$REALM_ID"
    set_conf "$WS" DataDir "\"$AC_DATA\""
    set_conf "$WS" LogsDir "\"$AC_LOGS\""
    set_conf "$WS" TempDir "\"$AC_TMP\""
    set_conf "$WS" SourceDirectory "\"$AC_SRC\""
    set_conf "$WS" MySQLExecutable "\"$mysql_exe\""
    set_conf "$WS" PidFile '""'
    set_conf "$WS" Updates.EnableDatabases 7      # auth + characters + world (création/MAJ auto)
    set_conf "$WS" Updates.AutoSetup 1
    set_conf "$WS" Console.Enable 1
    set_conf "$WS" GameType "$GAME_TYPE"

    # ALE / Eluna (Lua) : chemin absolu des scripts Lua + extensions fournies avec le module
    local f key
    for f in "$AC_ETC"/modules/*.conf; do
        [ -f "$f" ] || continue
        for key in ALE.ScriptPath Eluna.ScriptPath; do
            grep -qE "^[[:space:]]*${key//./\\.}[[:space:]]*=" "$f" || continue
            mkdir -p "$SERVER_DIR/lua_scripts"
            set_conf "$f" "$key" "\"$SERVER_DIR/lua_scripts\""
            if [ -d "$AC_BIN/lua_scripts/extensions" ] && [ ! -e "$SERVER_DIR/lua_scripts/extensions" ]; then
                cp -r "$AC_BIN/lua_scripts/extensions" "$SERVER_DIR/lua_scripts/extensions" 2> /dev/null || true
            fi
        done
    done

    # Réglages exigés par certains modules
    if module_enabled mod-individual-progression; then
        set_conf "$WS" EnablePlayerSettings 1        # progression sauvegardée par personnage
        set_conf "$WS" DBC.EnforceItemAttributes 0   # stats d'objets Vanilla/TBC du module
        log "mod-individual-progression : EnablePlayerSettings=1, DBC.EnforceItemAttributes=0"
    fi

    # --- Optimisations anti-lag (AUTO_TUNE=1) -------------------------------
    is_true "$AUTO_TUNE" || { log "AUTO_TUNE=0 : réglages de performance laissés tels quels"; return 0; }
    # CPU / threads
    set_conf "$WS" MapUpdate.Threads "$MAP_THREADS"
    set_conf "$WS" UseProcessors 0
    set_conf "$WS" ProcessPriority 1
    # Réseau & latence
    set_conf "$WS" Network.Threads "$NET_THREADS"
    set_conf "$WS" Network.OutUBuff 65536
    set_conf "$WS" Network.TcpNodelay 1
    set_conf "$WS" SocketTimeOutTime 900000
    set_conf "$WS" SocketTimeOutTimeActive 60000
    # Visibilité (raids / capitales)
    set_conf "$WS" Visibility.Distance.Continents "$VIS_CONT"
    set_conf "$WS" Visibility.Distance.Instances "$VIS_INST"
    set_conf "$WS" Visibility.Distance.BGArenas "$VIS_BG"
    # Base de données : threads de travail asynchrones / synchrones
    set_conf "$WS" LoginDatabase.WorkerThreads 1
    set_conf "$WS" LoginDatabase.SynchThreads 1
    set_conf "$WS" WorldDatabase.WorkerThreads 2
    set_conf "$WS" WorldDatabase.SynchThreads 1
    set_conf "$WS" CharacterDatabase.WorkerThreads "$CHAR_WORKERS"
    set_conf "$WS" CharacterDatabase.SynchThreads 2
    set_conf "$AS" LoginDatabase.WorkerThreads 1
    set_conf "$AS" LoginDatabase.SynchThreads 1
}

is_private_ip() {
    case "$1" in
        10.*|192.168.*|127.*|169.254.*|0.0.0.0) return 0 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
        100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
    esac
    return 1
}

resolve_realm_address() {
    local ip="${SERVER_IP:-}" pub u
    REALM_LOCAL_ADDR=""
    if [ -n "$REALM_ADDRESS" ] && [ "${REALM_ADDRESS,,}" != "auto" ]; then
        REALM_ADDR="$REALM_ADDRESS"
    elif [ -n "$ip" ] && ! is_private_ip "$ip"; then
        REALM_ADDR="$ip"
    else
        REALM_ADDR=""
        for u in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
            pub=$(curl -fsS --max-time 5 "$u" 2> /dev/null | tr -d '[:space:]')
            if [[ "$pub" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                REALM_ADDR="$pub"
                break
            fi
        done
        if [ -z "$REALM_ADDR" ]; then
            if [ -n "$ip" ] && [ "$ip" != "0.0.0.0" ]; then REALM_ADDR="$ip"; else REALM_ADDR="127.0.0.1"; fi
            warn "IP publique introuvable : realmlist = $REALM_ADDR (définissez REALM_ADDRESS si besoin)"
        fi
    fi
    # Joueurs du réseau local : l'authserver leur donne l'adresse locale
    if [ -n "$ip" ] && [ "$ip" != "0.0.0.0" ] && is_private_ip "$ip"; then
        REALM_LOCAL_ADDR="$ip"
    else
        REALM_LOCAL_ADDR="$REALM_ADDR"
    fi
}

update_realmlist() {
    local name addr laddr
    name=$(sql_escape "${REALM_NAME:0:32}")
    addr=$(sql_escape "$REALM_ADDR")
    laddr=$(sql_escape "$REALM_LOCAL_ADDR")
    if mysql_q "$AUTH_INFO" -e "
INSERT IGNORE INTO realmlist (id, name, address, localAddress, localSubnetMask, port, icon, flag, timezone, allowedSecurityLevel, population, gamebuild)
VALUES ($REALM_ID, '$name', '$addr', '$laddr', '255.255.255.0', $WORLD_PORT, $GAME_TYPE, 2, 1, 0, 0, 12340);
UPDATE realmlist SET name = '$name', address = '$addr', localAddress = '$laddr', localSubnetMask = '255.255.255.0',
       port = $WORLD_PORT, icon = $GAME_TYPE WHERE id = $REALM_ID;" 2> "$AC_TMP/realm.err"; then
        log "Royaume « ${REALM_NAME:0:32} » -> $REALM_ADDR:$WORLD_PORT"
    else
        warn "Mise à jour de la table realmlist impossible : $(head -c 200 "$AC_TMP/realm.err")"
        return 1
    fi
}

# =============================================================================
#  Compte MJ automatique
# =============================================================================
# SQL du compte (idempotent) : jusqu'à 3 essais, le worldserver écrit aussi dans
# la base auth juste après son démarrage (risque de deadlock InnoDB 1213).
apply_account_sql() {  # <create|update> <utilisateur> <mot de passe>
    local try
    for try in 1 2 3; do
        python3 "$SERVER_DIR/scripts/create_account.py" --username "$2" --password "$3" --gmlevel 3 --mode "$1" \
            | mysql_q "$AUTH_INFO" 2> "$AC_TMP/admin.err" && return 0
        sleep 3
    done
    return 1
}

ensure_admin_account() {
    local user="${ADMIN_USERNAME:-}" pass="${ADMIN_PASSWORD:-}" generated=0 fp exists uq
    ADMIN_SHOW_PASS=""
    [ -n "$user" ] || return 0
    if [[ ! "$user" =~ ^[A-Za-z0-9_-]{1,16}$ ]]; then
        warn "ADMIN_USERNAME invalide (1 à 16 caractères : lettres, chiffres, _ ou -) : compte MJ non créé"
        return 0
    fi
    if [ -z "$pass" ]; then
        if [ -s "$AC_STATE/admin_password" ]; then
            pass=$(cat "$AC_STATE/admin_password")
        else
            pass=$(gen_password 12)
            echo "$pass" > "$AC_STATE/admin_password"
            chmod 600 "$AC_STATE/admin_password"
            generated=1
        fi
    fi
    uq=$(sql_escape "${user^^}")
    fp=$(printf '%s:%s' "${user^^}" "${pass^^}" | sha256sum | cut -c1-32)
    exists=$(db_scalar "$AUTH_INFO" "SELECT COUNT(*) FROM account WHERE username = '$uq'")
    if [ "${exists:-0}" = "0" ]; then
        if apply_account_sql create "$user" "$pass"; then
            echo "$fp" > "$AC_STATE/admin.fp"
            ok "Compte MJ créé automatiquement : ${user^^} (niveau 3, tous royaumes)"
            ADMIN_SHOW_PASS="$pass"
        else
            warn "Création du compte MJ impossible : $(head -c 300 "$AC_TMP/admin.err")"
        fi
    elif [ -n "${ADMIN_PASSWORD:-}" ] && [ "$(cat "$AC_STATE/admin.fp" 2> /dev/null)" != "$fp" ]; then
        if apply_account_sql update "$user" "$pass"; then
            echo "$fp" > "$AC_STATE/admin.fp"
            ok "Mot de passe du compte MJ ${user^^} mis à jour depuis ADMIN_PASSWORD"
        fi
    fi
    # Mot de passe généré automatiquement : on le rappelle dans la bannière
    [ -z "${ADMIN_PASSWORD:-}" ] && ADMIN_SHOW_PASS="$pass"
    [ "$generated" = "1" ] && warn "Mot de passe MJ généré automatiquement : notez-le (aussi dans CONNEXION.txt)"
    return 0
}

port_listening() {
    local hex
    if command -v ss > /dev/null 2>&1; then
        ss -Hltn "sport = :$1" 2> /dev/null | grep -q .
        return $?
    fi
    hex=$(printf '%04X' "$1")
    awk -v p=":$hex" '$2 ~ p"$" && $4 == "0A" {f=1} END {exit !f}' /proc/net/tcp /proc/net/tcp6 2> /dev/null
}

write_connection_file() {
    {
        echo "AzerothCore WotLK 3.3.5a - informations de connexion"
        echo "===================================================="
        echo
        echo "1) Dans le dossier du jeu WoW 3.3.5a (12340), éditez Data/<langue>/realmlist.wtf :"
        if [ "$AUTH_PORT" = "3724" ]; then
            echo "     set realmlist $REALM_ADDR"
        else
            echo "     set realmlist $REALM_ADDR:$AUTH_PORT"
        fi
        echo
        echo "2) Royaume : ${REALM_NAME} (port monde $WORLD_PORT)"
        if [ -n "${ADMIN_USERNAME:-}" ]; then
            echo
            echo "3) Compte MJ (niveau 3) : ${ADMIN_USERNAME^^}"
            if [ -n "${ADMIN_PASSWORD:-}" ]; then
                echo "   Mot de passe : celui de la variable ADMIN_PASSWORD"
            else
                echo "   Mot de passe : $(cat "$AC_STATE/admin_password" 2> /dev/null)"
            fi
        fi
        echo
        echo "Créer un compte joueur depuis la console du panel :"
        echo "     account create <nom> <motdepasse>"
        echo "Donner les droits MJ (3 = admin, -1 = tous les royaumes) :"
        echo "     account set gmlevel <nom> 3 -1"
    } > "$SERVER_DIR/CONNEXION.txt"
}

print_ready_banner() {
    local line="════════════════════════════════════════════════════════════"
    write_connection_file
    printf '\n%s╔%s╗%s\n' "$C_GRN$C_B" "$line" "$C_RST"
    printf '%s  Serveur AzerothCore prêt !%s\n' "$C_GRN$C_B" "$C_RST"
    if [ "$AUTH_PORT" = "3724" ]; then
        printf '  realmlist.wtf : %sset realmlist %s%s\n' "$C_B" "$REALM_ADDR" "$C_RST"
    else
        printf '  realmlist.wtf : %sset realmlist %s:%s%s\n' "$C_B" "$REALM_ADDR" "$AUTH_PORT" "$C_RST"
    fi
    printf '  Royaume       : %s (port monde %s)\n' "$REALM_NAME" "$WORLD_PORT"
    if [ -n "${ADMIN_USERNAME:-}" ]; then
        if [ -n "${ADMIN_SHOW_PASS:-}" ] && [ -z "${ADMIN_PASSWORD:-}" ]; then
            printf '  Compte MJ     : %s%s%s / %s%s%s\n' "$C_B" "${ADMIN_USERNAME^^}" "$C_RST" "$C_B" "$ADMIN_SHOW_PASS" "$C_RST"
        else
            printf '  Compte MJ     : %s (mot de passe : variable ADMIN_PASSWORD ou CONNEXION.txt)\n' "${ADMIN_USERNAME^^}"
        fi
    fi
    printf '  Infos         : fichier CONNEXION.txt  |  Nouveau compte : account create <nom> <mdp>\n'
    printf '%s╚%s╝%s\n\n' "$C_GRN$C_B" "$line" "$C_RST"
}

# =============================================================================
#  authserver (arrière-plan, relance automatique)
# =============================================================================
start_auth_supervisor() {
    (
        AUTH_PID=""
        auth_sup_stop() {
            if [ -n "$AUTH_PID" ] && kill -0 "$AUTH_PID" 2> /dev/null; then
                kill -TERM "$AUTH_PID" 2> /dev/null
                wait "$AUTH_PID" 2> /dev/null
            fi
            exit 0
        }
        trap auth_sup_stop TERM INT

        # Le worldserver crée / peuple / met à jour TOUTES les bases (auth comprise).
        # L'authserver ne démarre qu'une fois ce travail terminé (port monde ouvert) :
        # sinon il lirait une base auth incomplète (ex. colonne pas encore ajoutée)
        # et on risquerait d'écrire dans realmlist pendant son import.
        if ! port_listening "$WORLD_PORT"; then
            log "[authserver] démarrage dès que le worldserver aura préparé les bases de données..."
            until port_listening "$WORLD_PORT"; do
                sleep 3 & wait $!
            done
        fi
        [ "${REALM_UPDATED:-0}" = "1" ] || update_realmlist

        BACKOFF=5
        : > "$AC_LOGS/authserver-console.log"
        while :; do
            STARTED=$(date +%s)
            env LD_LIBRARY_PATH="$AC_LIB" "$AC_BIN/authserver" -c "$AC_ETC/authserver.conf" \
                >> "$AC_LOGS/authserver-console.log" 2>&1 < /dev/null &
            AUTH_PID=$!
            log "[authserver] démarré (PID $AUTH_PID, port $AUTH_PORT)"
            wait "$AUTH_PID"
            RC=$?
            AUTH_PID=""
            [ $(( $(date +%s) - STARTED )) -gt 120 ] && BACKOFF=5
            warn "[authserver] arrêté (code $RC) : relance dans ${BACKOFF}s (détails : logs/authserver-console.log)"
            tail -n 3 "$AC_LOGS/authserver-console.log" 2> /dev/null | sed 's/^/[authserver]   /'
            sleep "$BACKOFF" & wait $!
            BACKOFF=$((BACKOFF * 2))
            [ "$BACKOFF" -gt 60 ] && BACKOFF=60
        done
    ) &
    AUTH_SUP_PID=$!
}

# =============================================================================
#  Surveillance du démarrage du worldserver (port monde ouvert = prêt)
# =============================================================================
start_ready_watcher() {
    (
        trap 'exit 0' TERM INT
        until port_listening "$WORLD_PORT"; do
            sleep 3 & wait $!
        done
        if [ ! -f "$AC_STATE/db_ready" ]; then
            date -u > "$AC_STATE/db_ready"
            ok "Bases de données initialisées avec succès."
        fi
        sleep 5 & wait $!
        ensure_admin_account
        print_ready_banner
    ) &
    WATCH_PID=$!
}

# =============================================================================
#  worldserver (premier plan : stdin = console Pterodactyl)
# =============================================================================
launch_worldserver() {
    # jemalloc est lié directement dans les binaires AzerothCore (deps/jemalloc) :
    # surtout pas de LD_PRELOAD d'un second jemalloc (deux allocateurs = SIGSEGV).
    env LD_LIBRARY_PATH="$AC_LIB" "$AC_BIN/worldserver" -c "$AC_ETC/worldserver.conf" 0<&0 &
    WS_PID=$!
}

wait_worldserver() {
    local rc rc2
    while :; do
        wait "$WS_PID"
        rc=$?
        kill -0 "$WS_PID" 2> /dev/null && continue    # interrompu par un signal : on attend encore
        if [ "$rc" -gt 128 ]; then
            wait "$WS_PID" 2> /dev/null
            rc2=$?
            [ "$rc2" -ne 127 ] && rc=$rc2
        fi
        break
    done
    WS_PID=""
    return "$rc"
}

run_world_loop() {
    local rc now t recent crashes=()
    while :; do
        launch_worldserver
        start_ready_watcher
        wait_worldserver
        rc=$?
        kill "$WATCH_PID" 2> /dev/null
        WATCH_PID=""
        if [ "$STOPPING" = "1" ]; then
            EXIT_CODE=0
            break
        fi
        case "$rc" in
            0)
                ok "worldserver arrêté proprement (joueurs sauvegardés)."
                EXIT_CODE=0
                break
                ;;
            2)
                log "Redémarrage du worldserver demandé (commande server restart)..."
                continue
                ;;
            *)
                err "Le worldserver s'est arrêté de façon inattendue (code $rc)."
                [ -f "$AC_STATE/db_ready" ] || warn "Le premier démarrage n'a pas abouti : consultez logs/Server.log, logs/Errors.log et logs/DBErrors.log"
                now=$(date +%s)
                crashes+=("$now")
                recent=0
                for t in "${crashes[@]}"; do
                    [ $((now - t)) -le 900 ] && recent=$((recent + 1))
                done
                if is_true "$WORLD_AUTO_RESTART" && [ "$recent" -le 5 ]; then
                    warn "Relance automatique dans 10 secondes ($recent/5 en 15 min, tapez « stop » pour annuler)..."
                    interruptible_sleep 10 || { EXIT_CODE=0; break; }
                    continue
                fi
                [ "$recent" -gt 5 ] && err "Trop de plantages en 15 minutes : arrêt du serveur."
                EXIT_CODE=$rc
                break
                ;;
        esac
    done
}

# =============================================================================
#  Programme principal
# =============================================================================
print_banner() {
    local commit="?" build_date="?"
    if [ -f "$AC_STATE/build.info" ]; then
        commit=$(grep '^core_commit=' "$AC_STATE/build.info" | cut -d= -f2 | cut -c1-10)
        build_date=$(grep '^date=' "$AC_STATE/build.info" | cut -d= -f2)
    fi
    printf '%s' "$C_CYA$C_B"
    cat << 'EOF'
   _                   _   _      ___
  /_\  ______ _ _ ___| |_| |_   / __|___ _ _ ___
 / _ \|_ / -_) '_/ _ \  _| ' \ | (__/ _ \ '_/ -_)
/_/ \_\/__\___|_| \___/\__|_||_| \___\___/_| \___|   WotLK 3.3.5a - Egg Pterodactyl
EOF
    printf '%s\n' "$C_RST"
    log "Build      : ${commit} (${build_date}) - $BUILD_TYPE - modules : ${MODULES_LIST:-aucun}"
    log "Ressources : $CPUS vCPU / $MEM_MB Mo RAM  ->  MapUpdate.Threads=$MAP_THREADS, Network.Threads=$NET_THREADS, profil $PERF_PROFILE"
    log "Base       : $DB_MODE$( [ "$DB_MODE" = "internal" ] && echo " (MySQL 8 embarqué)" || echo " ($DB_HOST:$DB_PORT)")"
    log "Ports      : authserver $AUTH_PORT / worldserver $WORLD_PORT"
}

check_ports() {
    if ! is_uint "$AUTH_PORT" || ! is_uint "$WORLD_PORT"; then
        err "AUTH_PORT et WORLD_PORT doivent être des nombres"
        exit 1
    fi
    if [ "$AUTH_PORT" = "$WORLD_PORT" ]; then
        err "AUTH_PORT et WORLD_PORT doivent être différents"
        exit 1
    fi
    if [ -n "${SERVER_PORT:-}" ] && [ "${SERVER_PORT}" != "$AUTH_PORT" ] && [ "${SERVER_PORT}" != "$WORLD_PORT" ]; then
        warn "L'allocation principale ($SERVER_PORT) n'est ni AUTH_PORT ($AUTH_PORT) ni WORLD_PORT ($WORLD_PORT)."
        warn "Ajoutez les allocations $AUTH_PORT et $WORLD_PORT à ce serveur sinon les joueurs ne pourront pas se connecter."
    fi
}

main() {
    mkdir -p "$AC_STATE" "$AC_TMP" "$AC_LOGS" "$AC_DATA"
    rm -f "$AC_TMP"/my.* 2> /dev/null
    export TMPDIR="$AC_TMP"
    ulimit -n "$(ulimit -Hn)" 2> /dev/null || true
    if [ "${AC_CORE_DUMPS:-0}" = "1" ]; then ulimit -c unlimited 2> /dev/null || true; else ulimit -c 0 2> /dev/null || true; fi

    compute_tuning
    resolve_db_settings
    print_banner
    check_ports

    # 1. Mise à jour / compilation ------------------------------------------
    if [ ! -x "$AC_BIN/worldserver" ] || [ ! -x "$AC_BIN/authserver" ]; then
        section "Compilation"
        warn "Binaires absents (installation interrompue ?) : compilation maintenant..."
        run_interruptible bash "$SERVER_DIR/scripts/build.sh" || { err "Compilation impossible."; exit 1; }
    elif is_true "$AUTO_UPDATE"; then
        section "Mise à jour automatique"
        run_interruptible bash "$SERVER_DIR/scripts/build.sh" --update --if-changed \
            || warn "Mise à jour échouée : démarrage avec les binaires actuels."
    fi

    # 2. Données client ------------------------------------------------------
    section "Données client"
    run_interruptible ensure_client_data || { data_present || { err "Données client absentes : impossible de démarrer."; exit 1; }; }

    # 3. Base de données -----------------------------------------------------
    section "Base de données"
    if [ "$DB_MODE" = "internal" ]; then
        init_internal_mysql || exit 1
        start_internal_mysql || exit 1
        setup_internal_databases || shutdown_all 1
    else
        check_external_db || exit 1
    fi
    first_boot_guard || shutdown_all 1
    backup_databases

    # 4. Configuration ---------------------------------------------------------
    section "Configuration"
    apply_configuration
    resolve_realm_address
    REALM_UPDATED=0
    if [ -f "$AC_STATE/db_ready" ] && db_table_exists "$AUTH_INFO" realmlist; then
        update_realmlist && REALM_UPDATED=1
    fi
    log "Configuration injectée dans server/etc/authserver.conf et worldserver.conf"
    if grep -q '^jemalloc=0' "$AC_STATE/build.info" 2> /dev/null; then
        log "Allocateur mémoire : glibc (compilé avec USE_JEMALLOC=0)"
    else
        log "Allocateur mémoire : jemalloc (intégré aux binaires AzerothCore)"
    fi

    # 5-6. Lancement -----------------------------------------------------------
    section "Démarrage"
    start_auth_supervisor
    log "Lancement du worldserver (la console du panel lui est reliée)..."
    run_world_loop
    shutdown_all "$EXIT_CODE"
}

main "$@"
