# syntax=docker/dockerfile:1
# =============================================================================
#  AzerothCore WotLK 3.3.5a - Image Pterodactyl (compilation + exécution)
#
#  Une seule image sert à la fois de conteneur d'installation (compilation
#  Clang/Ninja) et de conteneur d'exécution : les binaires sont donc compilés
#  et exécutés avec exactement les mêmes bibliothèques (aucun souci d'ABI).
#
#  Contenu : Clang 18 + LLD + Ninja + CMake, Boost (statique), OpenSSL 3,
#            client et serveur MySQL 8 (base embarquée), jemalloc, Python 3,
#            tini, outils d'archives (zip/7z/tar).
# =============================================================================
FROM ubuntu:24.04

ARG DEBIAN_FRONTEND=noninteractive
ARG EGG_VERSION=dev

LABEL org.opencontainers.image.title="pterodactyl-azerothcore" \
      org.opencontainers.image.description="AzerothCore WotLK 3.3.5a pour Pterodactyl : Clang/Ninja, MySQL 8 embarqué, jemalloc" \
      org.opencontainers.image.licenses="MIT"

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git tzdata tini iproute2 procps file jq python3 \
      unzip p7zip-full xz-utils zstd bzip2 gzip tar \
      clang lld cmake ninja-build make pkg-config \
      libssl-dev libbz2-dev libreadline-dev libncurses-dev zlib1g-dev liblzma-dev libzstd-dev \
      libboost-filesystem-dev libboost-program-options-dev libboost-iostreams-dev \
      libboost-regex-dev libboost-thread-dev libboost-system-dev \
      default-libmysqlclient-dev default-mysql-client default-mysql-server-core \
      libjemalloc2 \
 && rm -rf /var/lib/apt/lists/* /var/lib/mysql /var/log/mysql \
 && useradd -m -d /home/container -s /bin/bash container \
 && mysqld --version && mysql --version && clang --version | head -n1

# Scripts de l'egg (copiés dans le serveur à l'installation, resynchronisés au démarrage)
COPY scripts/ /opt/azerothcore-egg/scripts/
COPY egg/start.sh /opt/azerothcore-egg/start.sh
COPY docker/entrypoint.sh /entrypoint.sh
RUN chmod 755 /entrypoint.sh /opt/azerothcore-egg/start.sh /opt/azerothcore-egg/scripts/*.sh /opt/azerothcore-egg/scripts/*.py \
 && echo "${EGG_VERSION}" > /opt/azerothcore-egg/scripts/VERSION

ENV USER=container \
    HOME=/home/container \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    AC_DISABLE_INTERACTIVE=1

WORKDIR /home/container

# Pas de "USER container" : Wings exécute le serveur avec son propre UID, et le
# conteneur d'installation doit tourner en root pour écrire dans /mnt/server.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["/bin/bash", "/entrypoint.sh"]
