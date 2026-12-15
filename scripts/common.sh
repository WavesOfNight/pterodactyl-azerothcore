#!/bin/bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Egg Pterodactyl
#  scripts/common.sh : fonctions partagées (installation, démarrage, MAJ)
#
#  /!\ Fichier géré par l'egg : il est resynchronisé automatiquement depuis
#      l'image Docker. Pour le figer, créez le fichier .egg/no-script-sync
# =============================================================================

# ----------------------------------------------------------------------------
#  Arborescence
# ----------------------------------------------------------------------------
SERVER_DIR="${SERVER_DIR:-/home/container}"
AC_SRC="$SERVER_DIR/azerothcore"          # sources (git) + dossier build/
AC_BUILD="$AC_SRC/build"
AC_DIST="$SERVER_DIR/server"              # CMAKE_INSTALL_PREFIX
AC_BIN="$AC_DIST/bin"
AC_ETC="$AC_DIST/etc"                     # authserver.conf / worldserver.conf / modules/
AC_LIB="$AC_DIST/lib"                     # libmysqlclient embarquée
AC_DATA="$SERVER_DIR/data"                # dbc / maps / vmaps / mmaps
AC_LOGS="$SERVER_DIR/logs"
AC_BACKUPS="$SERVER_DIR/backups"
AC_STATE="$SERVER_DIR/.egg"               # état interne de l'egg
AC_TMP="$AC_STATE/tmp"
MYSQL_HOME="$SERVER_DIR/mysql"            # base MySQL embarquée (DB_MODE=internal)
MYSQL_DATA="$MYSQL_HOME/data"
MYSQL_RUN="$MYSQL_HOME/run"
MYSQL_SOCK="$MYSQL_RUN/mysqld.sock"
REALM_ID=1

# ----------------------------------------------------------------------------
#  Valeurs par défaut des variables de l'egg (utile hors Pterodactyl)
#  ":=" -> la valeur vide reprend le défaut ; "=" -> la valeur vide est gardée
# ----------------------------------------------------------------------------
: "${DB_MODE:=internal}"
: "${DB_HOST:=127.0.0.1}"
: "${DB_PORT:=3306}"
: "${DB_USER:=acore}"
: "${DB_PASS=}"
: "${DB_AUTH_NAME:=acore_auth}"
: "${DB_WORLD_NAME:=acore_world}"
: "${DB_CHAR_NAME:=acore_characters}"
: "${DB_EXPOSE_PORT:=0}"
: "${AUTH_PORT:=3724}"
: "${WORLD_PORT:=8085}"
: "${REALM_NAME:=AzerothCore}"
: "${REALM_ADDRESS:=auto}"
: "${REALM_TYPE:=normal}"
: "${ADMIN_USERNAME=admin}"
: "${ADMIN_PASSWORD=}"
: "${CORE_REPO:=https://github.com/azerothcore/azerothcore-wotlk.git}"
: "${CORE_BRANCH:=master}"
: "${MODULES_LIST=}"
: "${BUILD_TYPE:=Release}"
: "${TOOLS_BUILD:=none}"
: "${CPU_TARGET:=generic}"
: "${EXTRA_CMAKE_FLAGS=}"
: "${AUTO_UPDATE:=0}"
: "${DATA_URL:=auto}"
: "${USE_JEMALLOC:=1}"
: "${AUTO_TUNE:=1}"
: "${PERF_PROFILE:=balanced}"
: "${WORLD_AUTO_RESTART:=1}"
: "${BACKUP_KEEP:=5}"

# Git : les fichiers appartiennent à un autre UID que root pendant l'installation
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
export GIT_TERMINAL_PROMPT=0
export AC_DISABLE_INTERACTIVE=1

# ----------------------------------------------------------------------------
#  Affichage
# ----------------------------------------------------------------------------
C_RST=$'\033[0m'; C_B=$'\033[1m'; C_CYA=$'\033[36m'; C_GRN=$'\033[32m'
C_YEL=$'\033[33m'; C_RED=$'\033[31m'; C_MAG=$'\033[35m'

log()     { printf '%s[AzerothCore]%s %s\n' "$C_CYA$C_B" "$C_RST" "$*"; }
ok()      { printf '%s[AzerothCore]%s %s%s%s\n' "$C_GRN$C_B" "$C_RST" "$C_GRN" "$*" "$C_RST"; }
warn()    { printf '%s[AzerothCore]%s %s%s%s\n' "$C_YEL$C_B" "$C_RST" "$C_YEL" "$*" "$C_RST"; }
err()     { printf '%s[AzerothCore] ERREUR :%s %s%s%s\n' "$C_RED$C_B" "$C_RST" "$C_RED" "$*" "$C_RST"; }
section() { printf '\n%s━━━━━━━━━━ %s ━━━━━━━━━━%s\n' "$C_MAG$C_B" "$*" "$C_RST"; }

is_true() {
    case "${1,,}" in 1|true|yes|y|on|oui|o) return 0 ;; *) return 1 ;; esac
}

is_uint() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }

fmt_duration() {
    local s="${1:-0}"
    printf '%dh%02dm%02ds' $((s / 3600)) $((s % 3600 / 60)) $((s % 60))
}

gen_password() {
    python3 -c 'import secrets,string,sys;a=string.ascii_letters+string.digits;print("".join(secrets.choice(a) for _ in range(int(sys.argv[1]))))' "${1:-16}"
}

# Tue un processus et toute sa descendance
kill_tree() {
    local pid="$1" sig="${2:-TERM}" child
    for child in $(pgrep -P "$pid" 2>/dev/null); do
        kill_tree "$child" "$sig"
    done
    kill -"$sig" "$pid" 2>/dev/null || true
}

# ----------------------------------------------------------------------------
#  Ressources réellement allouées au conteneur (cgroups v1/v2)
# ----------------------------------------------------------------------------
detect_cpus() {
    local n quota period c
    n=$(nproc 2>/dev/null || echo 1)
    if [ -r /sys/fs/cgroup/cpu.max ]; then
        read -r quota period < /sys/fs/cgroup/cpu.max 2>/dev/null || true
        if is_uint "${quota:-}" && is_uint "${period:-}" && [ "$period" -gt 0 ]; then
            c=$(( (quota + period - 1) / period ))
            [ "$c" -ge 1 ] && [ "$c" -lt "$n" ] && n=$c
        fi
    elif [ -r /sys/fs/cgroup/cpu/cpu.cfs_quota_us ] && [ -r /sys/fs/cgroup/cpu/cpu.cfs_period_us ]; then
        quota=$(cat /sys/fs/cgroup/cpu/cpu.cfs_quota_us 2>/dev/null)
        period=$(cat /sys/fs/cgroup/cpu/cpu.cfs_period_us 2>/dev/null)
        if is_uint "${quota:-}" && is_uint "${period:-}" && [ "$period" -gt 0 ]; then
            c=$(( (quota + period - 1) / period ))
            [ "$c" -ge 1 ] && [ "$c" -lt "$n" ] && n=$c
        fi
    fi
    is_uint "$n" && [ "$n" -ge 1 ] || n=1
    echo "$n"
}

detect_memory_mb() {
    local m=""
    if [ -r /sys/fs/cgroup/memory.max ]; then
        m=$(cat /sys/fs/cgroup/memory.max 2>/dev/null)
    elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
        m=$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null)
    fi
    if is_uint "$m" && [ "$m" -lt 1125899906842624 ]; then
        echo $(( m / 1024 / 1024 ))
        return
    fi
    if is_uint "${SERVER_MEMORY:-}" && [ "${SERVER_MEMORY}" -gt 0 ]; then
        echo "$SERVER_MEMORY"
        return
    fi
    awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 4096
}

# ----------------------------------------------------------------------------
#  Fichiers .conf : remplace "Clé = valeur" (ou l'ajoute si absente)
#  set_conf <fichier> <clé> <valeur brute (guillemets inclus si besoin)>
# ----------------------------------------------------------------------------
set_conf() {
    local file="$1" key="$2" value="$3" ekey evalue
    [ -f "$file" ] || return 1
    ekey=$(printf '%s' "$key" | sed -e 's/[]\/$*.^[]/\\&/g')
    if grep -qE "^[[:space:]]*${ekey}[[:space:]]*=" "$file"; then
        evalue=$(printf '%s' "$value" | sed -e 's/[\\&|]/\\&/g')
        sed -i -E "s|^[[:space:]]*${ekey}[[:space:]]*=.*$|${key} = ${evalue}|" "$file"
    else
        printf '\n%s = %s\n' "$key" "$value" >> "$file"
    fi
}

get_conf() {
    local file="$1" key="$2" ekey
    ekey=$(printf '%s' "$key" | sed -e 's/[]\/$*.^[]/\\&/g')
    grep -E "^[[:space:]]*${ekey}[[:space:]]*=" "$file" 2>/dev/null | tail -n1 | sed -E 's/^[^=]*=[[:space:]]*//; s/^"//; s/"[[:space:]]*$//'
}

# ----------------------------------------------------------------------------
#  Modules : MODULES_LIST -> lignes "<nom> <url> <branche|->"
#   Formats acceptés (séparés par espaces ou virgules) :
#     mod-autobalance                     -> github.com/azerothcore/mod-autobalance
#     mod-individual-progression          -> auteur connu (voir module_owner)
#     utilisateur/mod-truc                -> github.com/utilisateur/mod-truc
#     https://github.com/x/mod-y.git      -> URL complète
#     <n'importe lequel>#branche          -> branche/tag précis
# ----------------------------------------------------------------------------
# Modules connus hébergés hors du compte github.com/azerothcore (nom court -> auteur)
module_owner() {
    case "${1,,}" in
        mod-individual-progression | mod-reagent-bank | mod-challenge-modes) echo "ZhengPeiRu21" ;;
        mod-junk-to-gold) echo "noisiver" ;;
        *) echo "azerothcore" ;;
    esac
}

# Modules renommés : ancien nom -> nom actuel. mod-eluna est devenu mod-ale, et AzerothCore
# ne configure Lua que si le dossier du module s'appelle « mod-ale ».
module_alias() {
    case "${1,,}" in
        mod-eluna | eluna | mod-ale | ale) echo "mod-ale" ;;
        *) echo "$1" ;;
    esac
}

# Module présent dans la dernière compilation / synchronisation
module_enabled() {
    grep -qixF "$1" "$AC_STATE/modules.managed" 2> /dev/null
}

parse_modules() {
    local raw="${MODULES_LIST:-}" entry url branch name
    raw="${raw//,/ }"
    raw="${raw//$'\n'/ }"
    set -f
    for entry in $raw; do
        branch="-"
        if [[ "$entry" == *"#"* ]]; then
            branch="${entry##*#}"
            entry="${entry%%#*}"
            [ -z "$branch" ] && branch="-"
        fi
        [ -z "$entry" ] && continue
        case "$entry" in
            http://*|https://*|git@*|ssh://*|git://*) url="$entry" ;;
            */*) url="https://github.com/${entry%.git}.git" ;;
            *)   entry=$(module_alias "${entry%.git}")
                 url="https://github.com/$(module_owner "$entry")/$entry.git" ;;
        esac
        name="${url%/}"
        name="${name##*/}"
        name="${name##*:}"
        name="${name%.git}"
        [ "${name,,}" = "mod-eluna" ] && name="mod-ale"
        printf '%s %s %s\n' "$name" "$url" "$branch"
    done
    set +f
}

# ----------------------------------------------------------------------------
#  Données client (dbc, maps, vmaps, mmaps)
# ----------------------------------------------------------------------------
data_present() {
    [ -d "$AC_DATA/dbc" ] && [ -d "$AC_DATA/maps" ] && compgen -G "$AC_DATA/dbc/*.dbc" > /dev/null
}

resolve_data_source() {
    DATA_SRC_URL=""
    DATA_SRC_ID=""
    case "${DATA_URL,,}" in
        none|manual|manuel|off|skip|0)
            DATA_SRC_ID="manual"
            ;;
        auto|"")
            local v=""
            v=$(grep -m1 -oE 'VERSION=v[0-9][0-9.]*' "$AC_SRC/apps/installer/includes/functions.sh" 2>/dev/null | cut -d= -f2)
            if [ -z "$v" ]; then
                v=$(curl -fsSL --max-time 20 https://api.github.com/repos/wowgaming/client-data/releases/latest 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null)
            fi
            [ -z "$v" ] && v="v20.0"
            DATA_SRC_URL="https://github.com/wowgaming/client-data/releases/download/${v}/data.zip"
            DATA_SRC_ID="wowgaming-client-data-${v}"
            ;;
        *)
            DATA_SRC_URL="$DATA_URL"
            DATA_SRC_ID="$DATA_URL"
            ;;
    esac
}

download_and_extract_data() {
    local url="$1" dl="$AC_STATE/download" archive type root d size_pid
    rm -rf "$dl"
    mkdir -p "$dl/extract" "$AC_DATA"
    archive="$dl/archive"

    log "Téléchargement des données client (dbc, maps, vmaps, mmaps : ~1,5 Go)..."
    log "  Source : $url"
    ( while sleep 20; do
          [ -f "$archive" ] && log "  ... $(du -m "$archive" 2>/dev/null | cut -f1) Mo téléchargés"
      done ) &
    size_pid=$!
    if ! curl -fL --retry 5 --retry-delay 10 --connect-timeout 30 -sS -o "$archive" "$url"; then
        kill "$size_pid" 2>/dev/null
        err "Téléchargement impossible : $url"
        rm -rf "$dl"
        return 1
    fi
    kill "$size_pid" 2>/dev/null
    wait "$size_pid" 2>/dev/null

    type=$(file -b "$archive" 2>/dev/null)
    log "Extraction ($(du -h "$archive" | cut -f1), ${type%%,*})..."
    case "$type" in
        Zip*)                     unzip -q -o "$archive" -d "$dl/extract" ;;
        7-zip*)                   7z x -y -bd -o"$dl/extract" "$archive" > /dev/null ;;
        *gzip*|*XZ*|*xz*|*bzip2*|*Zstandard*|*tar*) tar -xf "$archive" -C "$dl/extract" ;;
        *) err "Format d'archive non reconnu : $type (zip, 7z ou tar.* attendus)"; rm -rf "$dl"; return 1 ;;
    esac || { err "Échec de l'extraction"; rm -rf "$dl"; return 1; }
    rm -f "$archive"

    root=$(find "$dl/extract" -maxdepth 4 -type d -name dbc -print -quit)
    if [ -z "$root" ]; then
        err "Archive invalide : aucun dossier dbc/ trouvé"
        rm -rf "$dl"
        return 1
    fi
    root=$(dirname "$root")
    for d in dbc maps vmaps mmaps Cameras; do
        if [ -d "$root/$d" ]; then
            rm -rf "${AC_DATA:?}/$d"
            mv "$root/$d" "$AC_DATA/$d"
        fi
    done
    rm -rf "$dl"
    for d in dbc maps vmaps mmaps; do
        [ -d "$AC_DATA/$d" ] || warn "Le dossier data/$d est absent de l'archive"
    done
    ok "Données client installées dans data/ ($(du -sh "$AC_DATA" 2>/dev/null | cut -f1))"
}

ensure_client_data() {
    resolve_data_source
    local installed=""
    [ -f "$AC_DATA/.egg-data-source" ] && installed=$(cat "$AC_DATA/.egg-data-source")

    if [ -z "$DATA_SRC_URL" ]; then
        if data_present; then
            ok "Données client présentes (mode manuel)"
        else
            warn "DATA_URL=none : déposez dbc/ maps/ vmaps/ mmaps/ dans le dossier data/"
        fi
        return 0
    fi
    if data_present; then
        if [ "$installed" = "$DATA_SRC_ID" ]; then
            ok "Données client à jour ($DATA_SRC_ID)"
            return 0
        fi
        if [ -z "$installed" ]; then
            ok "Données client présentes (installées manuellement) : conservées"
            return 0
        fi
        log "Nouvelles données client requises : $installed -> $DATA_SRC_ID"
    fi
    download_and_extract_data "$DATA_SRC_URL" || return 1
    echo "$DATA_SRC_ID" > "$AC_DATA/.egg-data-source"
}

# ----------------------------------------------------------------------------
#  Base de données
# ----------------------------------------------------------------------------
sql_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\'/\'\'}"
    printf '%s' "$s"
}

# Chaîne AzerothCore "hôte;port_ou_socket;utilisateur;mot_de_passe;base"
db_info() {
    local name="$1"
    if [[ "$name" == *";"* ]]; then
        printf '%s' "$name"
    elif [ "$DB_MODE" = "internal" ]; then
        printf '.;%s;%s;%s;%s' "$MYSQL_SOCK" "$DB_USER_EFF" "$DB_PASS_EFF" "$name"
    else
        printf '%s;%s;%s;%s;%s' "$DB_HOST" "$DB_PORT" "$DB_USER_EFF" "$DB_PASS_EFF" "$name"
    fi
}

db_name_of() { cut -d';' -f5 <<< "$1"; }

resolve_db_settings() {
    DB_MODE="${DB_MODE,,}"
    case "$DB_MODE" in
        internal|external) ;;
        *) warn "DB_MODE '$DB_MODE' inconnu : utilisation de 'internal'"; DB_MODE=internal ;;
    esac
    mkdir -p "$AC_STATE"
    if [ "$DB_MODE" = "internal" ]; then
        DB_USER_EFF="${DB_USER:-acore}"
        [ "$DB_USER_EFF" = "root" ] && DB_USER_EFF="acore"
        if [ -n "${DB_PASS:-}" ]; then
            DB_PASS_EFF="$DB_PASS"
        else
            if [ ! -s "$AC_STATE/db_password" ]; then
                gen_password 24 > "$AC_STATE/db_password"
                chmod 600 "$AC_STATE/db_password"
            fi
            DB_PASS_EFF=$(cat "$AC_STATE/db_password")
        fi
    else
        DB_USER_EFF="$DB_USER"
        DB_PASS_EFF="${DB_PASS:-}"
    fi
    if [[ "$DB_PASS_EFF" == *";"* || "$DB_PASS_EFF" == *'"'* ]]; then
        warn "Le mot de passe MySQL contient ';' ou '\"' : AzerothCore ne le supporte pas, changez-le."
    fi
    AUTH_INFO=$(db_info "$DB_AUTH_NAME")
    WORLD_INFO=$(db_info "$DB_WORLD_NAME")
    CHAR_INFO=$(db_info "$DB_CHAR_NAME")
}

# Écrit un fichier d'options client MySQL temporaire pour une chaîne <info>
_mysql_cnf() {
    local info="$1" host port user pass db cnf
    IFS=';' read -r host port user pass db <<< "$info"
    mkdir -p "$AC_TMP"
    cnf=$(mktemp "$AC_TMP/my.XXXXXX") || return 1
    {
        echo "[client]"
        if [ "$host" = "." ]; then
            printf 'socket=%s\nprotocol=SOCKET\n' "$port"
        else
            printf 'host=%s\nport=%s\nprotocol=TCP\n' "$host" "$port"
        fi
        printf 'user=%s\npassword="%s"\n' "$user" "$pass"
    } > "$cnf"
    chmod 600 "$cnf"
    printf '%s' "$cnf"
}

# mysql_q <info> [options mysql...]  -> exécute sur la base de <info>
mysql_q() {
    local info="$1" cnf db rc
    shift
    cnf=$(_mysql_cnf "$info") || return 1
    db=$(db_name_of "$info")
    mysql --defaults-extra-file="$cnf" --default-character-set=utf8mb4 -N -B "$@" ${db:+"$db"}
    rc=$?
    rm -f "$cnf"
    return $rc
}

# mysql_server <info> [options mysql...]  -> connexion sans sélectionner de base
mysql_server() {
    local info="$1" cnf rc
    shift
    cnf=$(_mysql_cnf "$info") || return 1
    mysql --defaults-extra-file="$cnf" --default-character-set=utf8mb4 -N -B "$@"
    rc=$?
    rm -f "$cnf"
    return $rc
}

db_scalar() { mysql_q "$1" -e "$2" 2> /dev/null | head -n1; }

db_table_count() {
    db_scalar "$1" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE()"
}

db_table_exists() {
    [ "$(db_scalar "$1" "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = '$2'")" = "1" ]
}

mysql_root() {
    mysql --no-defaults --protocol=SOCKET --socket="$MYSQL_SOCK" -uroot --default-character-set=utf8mb4 -N -B "$@"
}

# Sauvegarde SQL compressée d'une base (pour les sauvegardes Pterodactyl)
dump_database() {
    local info="$1" cnf db rc
    cnf=$(_mysql_cnf "$info") || return 1
    db=$(db_name_of "$info")
    mysqldump --defaults-extra-file="$cnf" --single-transaction --quick --routines --triggers \
        --no-tablespaces --set-gtid-purged=OFF --column-statistics=0 --default-character-set=utf8mb4 \
        --databases "$db"
    rc=$?
    rm -f "$cnf"
    return $rc
}
