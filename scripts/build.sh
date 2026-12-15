#!/bin/bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Egg Pterodactyl
#  scripts/build.sh : sources (core + modules) -> compilation Clang/Ninja -> installation
#
#  Usage : build.sh [--update] [--if-changed]
#    --update      met à jour le core et les modules (git fetch + reset)
#    --if-changed  ne recompile que si les sources ou les options ont changé
# =============================================================================
set -uo pipefail
# shellcheck source=scripts/common.sh
source "$(dirname "$(readlink -f "$0")")/common.sh"

UPDATE=0
IF_CHANGED=0
for arg in "$@"; do
    case "$arg" in
        --update)     UPDATE=1 ;;
        --if-changed) IF_CHANGED=1 ;;
    esac
done

CHANGED=0
mkdir -p "$AC_STATE" "$AC_TMP" "$AC_LOGS"
export TMPDIR="$AC_TMP"

# ----------------------------------------------------------------------------
ensure_build_tools() {
    local t missing=()
    for t in git cmake ninja clang clang++ ld.lld mysql curl; do
        command -v "$t" > /dev/null 2>&1 || missing+=("$t")
    done
    [ ${#missing[@]} -eq 0 ] && return 0
    if [ "$(id -u)" = "0" ] && command -v apt-get > /dev/null 2>&1; then
        warn "Outils manquants (${missing[*]}) : installation via apt..."
        apt-get update -qq && apt-get install -y -qq --no-install-recommends \
            ca-certificates curl git clang lld cmake ninja-build make pkg-config file jq python3 \
            unzip p7zip-full xz-utils zstd \
            libssl-dev libbz2-dev libreadline-dev libncurses-dev zlib1g-dev liblzma-dev libzstd-dev \
            libboost-filesystem-dev libboost-program-options-dev libboost-iostreams-dev \
            libboost-regex-dev libboost-thread-dev libboost-system-dev \
            default-libmysqlclient-dev default-mysql-client > /dev/null || return 1
        return 0
    fi
    err "Outils de compilation manquants : ${missing[*]}. Utilisez l'image Docker fournie par l'egg."
    return 1
}

compute_build_jobs() {
    local cpus mem jobs bymem
    cpus=$(detect_cpus)
    mem=$(detect_memory_mb)
    jobs=$cpus
    # ~1,7 Go de RAM par job de compilation Clang (en-têtes précompilés compris)
    bymem=$(( mem / 1700 ))
    [ "$bymem" -lt 1 ] && bymem=1
    [ "$bymem" -lt "$jobs" ] && jobs=$bymem
    is_uint "${BUILD_JOBS:-}" && [ "${BUILD_JOBS}" -gt 0 ] && jobs=$BUILD_JOBS
    echo "$jobs"
}

# ----------------------------------------------------------------------------
sync_core() {
    local before after url
    if [ ! -d "$AC_SRC/.git" ]; then
        if [ -d "$AC_SRC" ] && [ -n "$(ls -A "$AC_SRC" 2> /dev/null)" ]; then
            warn "$AC_SRC existe sans dépôt git : renommé en azerothcore.old"
            rm -rf "${AC_SRC}.old"
            mv "$AC_SRC" "${AC_SRC}.old"
        fi
        log "Clonage de $CORE_REPO (branche $CORE_BRANCH)..."
        if ! git clone -q --depth 1 --branch "$CORE_BRANCH" "$CORE_REPO" "$AC_SRC"; then
            err "Impossible de cloner $CORE_REPO (branche $CORE_BRANCH)"
            return 1
        fi
        ok "Core cloné : $(git -C "$AC_SRC" log -1 --format='%h - %s (%cd)' --date=short)"
        CHANGED=1
        return 0
    fi

    if [ "$UPDATE" != "1" ]; then
        log "Sources du core : $(git -C "$AC_SRC" log -1 --format='%h (%cd)' --date=short)"
        return 0
    fi

    url=$(git -C "$AC_SRC" remote get-url origin 2> /dev/null || true)
    if [ "$url" != "$CORE_REPO" ]; then
        warn "Dépôt du core modifié : $url -> $CORE_REPO"
        git -C "$AC_SRC" remote set-url origin "$CORE_REPO" 2> /dev/null || git -C "$AC_SRC" remote add origin "$CORE_REPO"
    fi
    before=$(git -C "$AC_SRC" rev-parse HEAD 2> /dev/null || echo none)
    log "Recherche de mises à jour du core ($CORE_BRANCH)..."
    if ! git -C "$AC_SRC" fetch -q --depth 1 origin "$CORE_BRANCH"; then
        err "git fetch a échoué (réseau ? branche '$CORE_BRANCH' inexistante ?)"
        return 1
    fi
    git -C "$AC_SRC" reset -q --hard FETCH_HEAD || return 1
    after=$(git -C "$AC_SRC" rev-parse HEAD)
    if [ "$before" != "$after" ]; then
        ok "Core mis à jour : ${before:0:10} -> ${after:0:10} ($(git -C "$AC_SRC" log -1 --format='%s' | cut -c1-70))"
        CHANGED=1
    else
        log "Core déjà à jour (${after:0:10})"
    fi
}

sync_modules() {
    local managed="$AC_STATE/modules.managed" wanted=() name url branch dir before after old
    mkdir -p "$AC_SRC/modules"
    while read -r name url branch; do
        [ -z "${name:-}" ] && continue
        [ "$branch" = "-" ] && branch=""
        wanted+=("$name")
        dir="$AC_SRC/modules/$name"
        if [ "$name" = "mod-ale" ] && [ -d "$AC_SRC/modules/mod-eluna" ]; then
            warn "mod-eluna s'appelle maintenant mod-ale : remplacement de l'ancien dossier modules/mod-eluna"
            rm -rf "${AC_SRC:?}/modules/mod-eluna"
            CHANGED=1
        fi
        if [ ! -d "$dir/.git" ]; then
            rm -rf "$dir"
            log "Module $name : clonage de $url${branch:+ (#$branch)}..."
            if ! git ls-remote -q "$url" HEAD > /dev/null 2>&1; then
                err "Module « $name » introuvable : $url n'existe pas, est privé, ou GitHub est inaccessible."
                case "$url" in
                    https://github.com/azerothcore/*)
                        err "Ce module n'est pas sur le compte GitHub « azerothcore » : indiquez son auteur dans MODULES_LIST,"
                        err "par exemple  auteur/$name  ou  https://github.com/auteur/$name" ;;
                esac
                err "Corrigez MODULES_LIST (onglet Startup du serveur sur le panel) puis redémarrez le serveur."
                return 1
            fi
            if ! git clone -q --depth 1 ${branch:+--branch "$branch"} "$url" "$dir"; then
                err "Impossible de cloner le module $url${branch:+ (la branche « $branch » existe-t-elle ?)}"
                return 1
            fi
            CHANGED=1
        elif [ "$UPDATE" = "1" ]; then
            before=$(git -C "$dir" rev-parse HEAD 2> /dev/null || echo none)
            git -C "$dir" remote set-url origin "$url" 2> /dev/null || true
            if git -C "$dir" fetch -q --depth 1 origin "${branch:-HEAD}"; then
                git -C "$dir" reset -q --hard FETCH_HEAD
                after=$(git -C "$dir" rev-parse HEAD)
                if [ "$before" != "$after" ]; then
                    ok "Module $name mis à jour (${after:0:10})"
                    CHANGED=1
                else
                    log "Module $name déjà à jour"
                fi
            else
                warn "Module $name : mise à jour impossible, version actuelle conservée"
            fi
        else
            log "Module $name présent ($(git -C "$dir" rev-parse --short HEAD 2> /dev/null))"
        fi
    done < <(parse_modules)

    # Supprime les modules retirés de MODULES_LIST (uniquement ceux gérés par l'egg)
    if [ -f "$managed" ]; then
        while read -r old; do
            [ -z "$old" ] && continue
            if ! printf '%s\n' "${wanted[@]}" | grep -qxF "$old"; then
                warn "Module $old retiré de MODULES_LIST : suppression"
                rm -rf "${AC_SRC:?}/modules/$old"
                CHANGED=1
            fi
        done < "$managed"
    fi
    printf '%s\n' "${wanted[@]}" > "$managed"
    [ ${#wanted[@]} -gt 0 ] && log "Modules actifs : ${wanted[*]}"
    return 0
}

# SQL des modules pas encore adapté au schéma actuel du core (ex. raceMask/classMask) : conversion
apply_module_compat() {
    [ -d "$AC_SRC/modules" ] || return 0
    python3 "$(dirname "$(readlink -f "$0")")/module_compat.py" "$AC_SRC" "$AC_SRC/modules" \
        || warn "Vérification de compatibilité du SQL des modules impossible (import non modifié)"
}

# ----------------------------------------------------------------------------
build_cmake_args() {
    local cflags="" extra=()
    case "${BUILD_TYPE}" in
        Release|RelWithDebInfo|Debug|MinSizeRel) ;;
        *) warn "BUILD_TYPE '$BUILD_TYPE' invalide : Release utilisé"; BUILD_TYPE=Release ;;
    esac
    case "${TOOLS_BUILD}" in
        none|all|db-only|maps-only) ;;
        *) warn "TOOLS_BUILD '$TOOLS_BUILD' invalide : none utilisé"; TOOLS_BUILD=none ;;
    esac
    if [ "${CPU_TARGET,,}" = "native" ]; then
        case "$(uname -m)" in
            x86_64|amd64)  cflags="-march=native" ;;
            aarch64|arm64) cflags="-mcpu=native" ;;
        esac
    fi
    CMAKE_ARGS=(
        -G Ninja
        -DCMAKE_C_COMPILER=clang
        -DCMAKE_CXX_COMPILER=clang++
        -DCMAKE_BUILD_TYPE="$BUILD_TYPE"
        -DCMAKE_INSTALL_PREFIX="$AC_DIST"
        -DCMAKE_C_FLAGS="$cflags"
        -DCMAKE_CXX_FLAGS="$cflags"
        -DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld
        -DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld
        -DCMAKE_MODULE_LINKER_FLAGS=-fuse-ld=lld
        -DAPPS_BUILD=all
        -DTOOLS_BUILD="$TOOLS_BUILD"
        -DSCRIPTS=static
        -DMODULES=static
        -DWITH_WARNINGS=0
        -DWITH_COREDEBUG=0
        -DBUILD_TESTING=0
        -DNOJEM=$(is_true "$USE_JEMALLOC" && echo 0 || echo 1)
        -DUSE_COREPCH=1
        -DUSE_SCRIPTPCH=1
        -DBoost_USE_STATIC_LIBS=ON
    )
    if [ -n "${EXTRA_CMAKE_FLAGS:-}" ]; then
        set -f
        read -r -a extra <<< "$EXTRA_CMAKE_FLAGS"
        set +f
        CMAKE_ARGS+=("${extra[@]}")
    fi
}

# Empreinte des options + version du compilateur (les en-têtes précompilés
# sont liés à la version exacte de Clang : tout changement => build propre)
build_hash() {
    { printf '%s\n' "${CMAKE_ARGS[@]}"; clang++ --version 2> /dev/null | head -n1; } | sha256sum | cut -c1-16
}

configure() {
    local hash old_hash
    hash=$(build_hash)
    old_hash=$(cat "$AC_STATE/cmake.hash" 2> /dev/null || true)
    if [ -n "$old_hash" ] && [ "$hash" != "$old_hash" ] && [ -d "$AC_BUILD" ]; then
        warn "Options de compilation ou version de Clang modifiées : compilation complète"
        rm -rf "$AC_BUILD"
    fi
    log "Configuration CMake (Clang + Ninja, $BUILD_TYPE)..."
    log "  ${CMAKE_ARGS[*]}"
    mkdir -p "$AC_BUILD"
    if ! cmake -S "$AC_SRC" -B "$AC_BUILD" "${CMAKE_ARGS[@]}" > "$AC_LOGS/cmake-configure.log" 2>&1; then
        tail -n 40 "$AC_LOGS/cmake-configure.log"
        err "La configuration CMake a échoué (voir logs/cmake-configure.log)"
        return 1
    fi
    grep -E "^\* |^-- \* |Modules config list" "$AC_LOGS/cmake-configure.log" | head -n 30 || true
    if grep -q "/mnt/server" "$AC_BUILD/CMakeCache.txt" 2> /dev/null; then
        warn "Chemins /mnt/server détectés dans CMakeCache : les mises à jour au démarrage pourraient échouer"
    fi
    echo "$hash" > "$AC_STATE/cmake.hash"
    ok "Configuration terminée"
}

ninja_filter() {
    # N'affiche qu'une ligne de progression sur 50, mais toutes les erreurs/avertissements
    awk '/^\[ *[0-9]+%/ { n++; if (n % 50 == 1) { print; fflush() } ; next } { print; fflush() }'
}

compile() {
    local jobs t0
    jobs=$(compute_build_jobs)
    log "Compilation : $jobs job(s) en parallèle ($(detect_cpus) vCPU, $(detect_memory_mb) Mo de RAM détectés)"
    log "Comptez 15 à 60 minutes selon le CPU alloué (seuls les fichiers modifiés seront recompilés ensuite)."
    t0=$(date +%s)
    export NINJA_STATUS="[%p %f/%t] "
    if ! cmake --build "$AC_BUILD" -j "$jobs" 2>&1 | ninja_filter; then
        if [ "$jobs" -gt 1 ]; then
            warn "Échec de la compilation : nouvel essai avec 1 seul job (manque de RAM probable)..."
            cmake --build "$AC_BUILD" -j 1 2>&1 | ninja_filter || { err "La compilation a échoué"; return 1; }
        else
            err "La compilation a échoué"
            return 1
        fi
    fi
    ok "Compilation terminée en $(fmt_duration $(( $(date +%s) - t0 )))"
}

install_binaries() {
    local strip=() lib
    [ "$BUILD_TYPE" = "Release" ] && [ "${AC_NO_STRIP:-0}" != "1" ] && strip=(--strip)
    if ! cmake --install "$AC_BUILD" "${strip[@]}" > "$AC_LOGS/cmake-install.log" 2>&1; then
        tail -n 30 "$AC_LOGS/cmake-install.log"
        err "L'installation des binaires a échoué"
        return 1
    fi
    # La libmysqlclient utilisée à la compilation est embarquée : AzerothCore refuse
    # de démarrer si la version chargée diffère de celle de compilation (ACE00046).
    mkdir -p "$AC_LIB"
    lib=$(env -u LD_LIBRARY_PATH ldd "$AC_BIN/worldserver" 2> /dev/null | awk '/libmysqlclient/ {print $3; exit}')
    if [ -n "$lib" ] && [ -f "$lib" ]; then
        cp -fL "$lib" "$AC_LIB/$(basename "$lib")"
        log "libmysqlclient embarquée : $(basename "$lib")"
    fi
    ok "Binaires installés dans server/bin ($(ls "$AC_BIN" | tr '\n' ' '))"
}

prepare_configs() {
    local f target
    for f in "$AC_ETC"/*.conf.dist "$AC_ETC"/modules/*.conf.dist; do
        [ -f "$f" ] || continue
        target="${f%.dist}"
        if [ ! -f "$target" ]; then
            cp "$f" "$target"
            log "Configuration créée : server/etc/${target#"$AC_ETC"/}"
        fi
    done
}

binaries_present() {
    [ -x "$AC_BIN/worldserver" ] && [ -x "$AC_BIN/authserver" ]
}

write_build_info() {
    {
        echo "date=$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        echo "core_repo=$CORE_REPO"
        echo "core_branch=$CORE_BRANCH"
        echo "core_commit=$(git -C "$AC_SRC" rev-parse HEAD 2> /dev/null)"
        echo "build_type=$BUILD_TYPE"
        echo "cpu_target=$CPU_TARGET"
        echo "jemalloc=$(is_true "$USE_JEMALLOC" && echo 1 || echo 0)"
        echo "modules=$(tr '\n' ' ' < "$AC_STATE/modules.managed" 2> /dev/null)"
    } > "$AC_STATE/build.info"
}

# ----------------------------------------------------------------------------
main() {
    section "Sources AzerothCore"
    ensure_build_tools || return 1
    sync_core || return 2
    sync_modules || return 2
    apply_module_compat
    build_cmake_args

    local hash
    hash=$(build_hash)
    if [ "$IF_CHANGED" = "1" ] && [ "$CHANGED" = "0" ] && binaries_present \
        && [ "$hash" = "$(cat "$AC_STATE/cmake.hash" 2> /dev/null)" ]; then
        ok "Aucun changement : recompilation inutile"
        prepare_configs
        return 0
    fi

    section "Compilation"
    configure || return 1
    compile || return 1
    install_binaries || return 1
    prepare_configs
    write_build_info
    return 0
}

main
