#!/usr/bin/env python3
"""
Génère egg-azerothcore-wotlk.json (format Pterodactyl PTDL_v2) à partir de egg/install.sh.

  python3 egg/build_egg.py            -> écrit le fichier JSON
  python3 egg/build_egg.py --check    -> vérifie que le fichier JSON est à jour (CI)
"""
import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "egg-azerothcore-wotlk.json"

# Dépôt GitHub qui héberge l'egg et l'image Docker (ghcr.io/<owner>/<repo>)
GH_REPOSITORY = "WavesOfNight/pterodactyl-azerothcore"
EXPORTED_AT = "2026-12-15T00:00:00+00:00"

IMAGE = f"ghcr.io/{GH_REPOSITORY.lower()}:ubuntu-24.04"
RAW = f"https://raw.githubusercontent.com/{GH_REPOSITORY}/main"


def var(name, env, default, rules, description, editable=True, viewable=True):
    return {
        "name": name,
        "description": description,
        "env_variable": env,
        "default_value": default,
        "user_viewable": viewable,
        "user_editable": editable,
        "rules": rules,
        "field_type": "text",
    }


VARIABLES = [
    # ---------------------------------------------------------------- Base de données
    var("Base de données : mode", "DB_MODE", "internal", "required|string|in:internal,external",
        "internal = MySQL 8 embarqué dans le conteneur : créé, configuré et rempli automatiquement "
        "(plug & play, rien à faire). external = votre propre serveur MySQL 8 (remplissez les champs MySQL ci-dessous)."),
    var("MySQL externe : hôte", "DB_HOST", "127.0.0.1", "required|string|max:255",
        "Mode external uniquement : adresse du serveur MySQL 8."),
    var("MySQL externe : port", "DB_PORT", "3306", "required|integer|between:1,65535",
        "Mode external uniquement : port du serveur MySQL."),
    var("MySQL : utilisateur", "DB_USER", "acore", "required|string|max:32",
        "Utilisateur MySQL. En mode internal il est créé automatiquement avec les droits sur les 3 bases."),
    var("MySQL : mot de passe", "DB_PASS", "", "nullable|string|max:128",
        "Mode internal : laissez vide, un mot de passe aléatoire est généré (.egg/db_password). "
        "Mode external : mot de passe de l'utilisateur ci-dessus."),
    var("Base auth (comptes)", "DB_AUTH_NAME", "acore_auth", "required|string|max:191",
        "Nom de la base des comptes. Avancé : une chaîne complète hôte;port;utilisateur;motdepasse;base "
        "permet d'utiliser des identifiants différents par base (ex : bases créées via l'onglet Databases du panel)."),
    var("Base world (monde)", "DB_WORLD_NAME", "acore_world", "required|string|max:191",
        "Nom de la base du monde (créatures, quêtes, objets...). Même syntaxe avancée que la base auth."),
    var("Base characters (personnages)", "DB_CHAR_NAME", "acore_characters", "required|string|max:191",
        "Nom de la base des personnages. Même syntaxe avancée que la base auth."),
    var("MySQL embarqué : port d'accès distant", "DB_EXPOSE_PORT", "0", "required|integer|between:0,65535",
        "0 = MySQL embarqué joignable uniquement depuis le conteneur (recommandé). Indiquez un port d'allocation "
        "libre pour vous y connecter avec HeidiSQL / Keira3 (utilisateur et mot de passe ci-dessus)."),
    # ---------------------------------------------------------------- Réseau / royaume
    var("Port authserver", "AUTH_PORT", "3724", "required|integer|between:1,65535",
        "Port de connexion du client WoW (realmlist). Doit correspondre à une allocation du serveur (3724 recommandé)."),
    var("Port worldserver", "WORLD_PORT", "8085", "required|integer|between:1,65535",
        "Port du monde. Doit correspondre à une deuxième allocation du serveur (8085 par défaut)."),
    var("Nom du royaume", "REALM_NAME", "AzerothCore", "required|string|max:32",
        "Nom affiché dans la liste des royaumes (mis à jour à chaque démarrage)."),
    var("Adresse publique du royaume", "REALM_ADDRESS", "auto", "required|string|max:255",
        "auto = IP de l'allocation, ou IP publique détectée (api.ipify.org) si l'allocation est 0.0.0.0 ou privée. "
        "Sinon : IP ou nom de domaine utilisé par les joueurs."),
    var("Type de royaume", "REALM_TYPE", "normal", "required|string|in:normal,pvp,rp,rppvp",
        "normal (PvE), pvp, rp ou rppvp."),
    # ---------------------------------------------------------------- Compte MJ
    var("Compte MJ : identifiant", "ADMIN_USERNAME", "admin", "nullable|string|max:16|alpha_dash",
        "Compte administrateur (niveau 3, tous royaumes) créé automatiquement au premier démarrage. Vide = désactivé."),
    var("Compte MJ : mot de passe", "ADMIN_PASSWORD", "", "nullable|string|max:16",
        "Vide = mot de passe aléatoire affiché dans la console et dans CONNEXION.txt. 16 caractères maximum "
        "(limite du client). Le modifier ici met à jour le compte au prochain démarrage."),
    # ---------------------------------------------------------------- Compilation
    var("Dépôt Git du core", "CORE_REPO", "https://github.com/azerothcore/azerothcore-wotlk.git",
        "required|string|max:255",
        "Dépôt AzerothCore à compiler (un fork est possible, ex : https://github.com/mod-playerbots/azerothcore-wotlk.git "
        "branche Playerbot). Appliqué à l'installation / réinstallation."),
    var("Branche du core", "CORE_BRANCH", "master", "required|string|max:100",
        "Branche ou tag du core (master par défaut)."),
    var("Modules", "MODULES_LIST", "", "nullable|string|max:2048",
        "Modules à compiler, séparés par des espaces. Ex : mod-autobalance mod-ale (Lua, ex-Eluna) mod-transmog mod-ah-bot "
        "mod-solo-lfg mod-individual-progression. Un nom seul = github.com/azerothcore/<nom> (auteur connu pour "
        "mod-individual-progression, mod-reagent-bank, ...) ; aussi auteur/depot ou URL complète, suffixe "
        "#branche possible. Réinstallez le serveur après modification (le SQL des modules est importé tout seul)."),
    var("Type de compilation", "BUILD_TYPE", "Release", "required|string|in:Release,RelWithDebInfo,Debug",
        "Release = performances maximales (-O3, binaires allégés). RelWithDebInfo = symboles de débogage pour "
        "analyser les crashs. Debug = développement uniquement."),
    var("Outils (extracteurs de cartes)", "TOOLS_BUILD", "none", "required|string|in:none,all,db-only,maps-only",
        "none = conteneur plus léger (les données client sont téléchargées toutes prêtes)."),
    var("Optimisation CPU", "CPU_TARGET", "generic", "required|string|in:generic,native",
        "native = -march=native : quelques % de performances en plus, mais binaires liés au CPU du nœud "
        "(à éviter si le serveur peut être transféré sur une autre machine)."),
    var("Options CMake supplémentaires", "EXTRA_CMAKE_FLAGS", "", "nullable|string|max:1024",
        "Avancé : options ajoutées à la commande cmake (ex : -DSCRIPTS=minimal-static)."),
    var("Mise à jour automatique au démarrage", "AUTO_UPDATE", "0", "required|boolean",
        "1 = à chaque démarrage, récupère les nouveautés du core et des modules puis recompile uniquement ce qui a "
        "changé (démarrage plus long). 0 = mettez à jour avec le bouton Réinstaller."),
    # ---------------------------------------------------------------- Données / performances
    var("Données client (URL)", "DATA_URL", "auto", "required|string|max:2048",
        "auto = télécharge les données officielles dbc/maps/vmaps/mmaps (~1,5 Go) adaptées au core. Sinon URL directe "
        "d'une archive .zip / .7z / .tar.*, ou none pour déposer vous-même le dossier data/."),
    var("Allocateur jemalloc", "USE_JEMALLOC", "1", "required|boolean",
        "1 = binaires compilés avec jemalloc (intégré à AzerothCore) : moins de fragmentation mémoire et de "
        "micro-freezes sur les longues sessions. 0 = allocateur glibc. Pris en compte à la réinstallation."),
    var("Optimisations automatiques", "AUTO_TUNE", "1", "required|boolean",
        "1 = ajuste à chaque démarrage MapUpdate.Threads (selon les vCPU alloués), le réseau (TcpNodelay, tampons), "
        "la visibilité et les threads SQL. 0 = vos réglages manuels de worldserver.conf sont conservés."),
    var("Profil de performance", "PERF_PROFILE", "balanced", "required|string|in:blizzlike,balanced,performance",
        "Distances de visibilité continents/instances/BG : blizzlike (100/170/250), balanced (90/140/200), "
        "performance (75/110/150) pour les serveurs très peuplés."),
    var("Relance auto du worldserver", "WORLD_AUTO_RESTART", "1", "required|boolean",
        "1 = relance le worldserver après un crash (5 fois max en 15 min) sans redémarrer MySQL ni l'authserver."),
    var("Sauvegardes SQL conservées", "BACKUP_KEEP", "5", "required|integer|between:0,100",
        "À chaque démarrage, les bases auth + characters sont sauvegardées dans backups/ (0 = désactivé)."),
]


def build() -> str:
    install = (ROOT / "egg" / "install.sh").read_text(encoding="utf-8").replace("\r\n", "\n")
    install = install.replace("WavesOfNight/pterodactyl-azerothcore", GH_REPOSITORY)
    if len(install.encode("utf-8")) > 60000:
        sys.exit("Le script d'installation dépasse 60 Ko (limite du champ Pterodactyl)")

    egg = {
        "_comment": "DO NOT EDIT: FILE GENERATED AUTOMATICALLY BY PTERODACTYL PANEL - PTERODACTYL.IO",
        "meta": {"version": "PTDL_v2", "update_url": f"{RAW}/egg-azerothcore-wotlk.json"},
        "exported_at": EXPORTED_AT,
        "name": "AzerothCore WotLK 3.3.5a",
        "author": f"{GH_REPOSITORY.split('/')[0].lower()}@users.noreply.github.com",
        "description": (
            "AzerothCore WotLK 3.3.5a (client 12340) clé en main : compilation Clang + Ninja optimisée, modules à la "
            "carte, données client et MySQL 8 embarqué installés automatiquement, import SQL et compte MJ créés au "
            "premier démarrage, authserver + worldserver dans un seul conteneur avec arrêt propre (aucun rollback). "
            "Allocations requises : 3724 (auth) + 8085 (monde). " f"Documentation : https://github.com/{GH_REPOSITORY}"
        ),
        "features": None,
        "docker_images": {"Ubuntu 24.04 | Clang 18 | MySQL 8": IMAGE},
        "file_denylist": [],
        "startup": "bash ./start.sh",
        "config": {
            "files": "{}",
            "startup": json.dumps({"done": "(worldserver-daemon) ready"}),
            "logs": "{}",
            "stop": "server shutdown 1",
        },
        "scripts": {
            "installation": {
                "script": install,
                "container": IMAGE,
                "entrypoint": "bash",
            }
        },
        "variables": VARIABLES,
    }
    return json.dumps(egg, indent=4, ensure_ascii=False) + "\n"


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true", help="échoue si le JSON n'est pas à jour")
    args = parser.parse_args()
    content = build()
    if args.check:
        current = OUTPUT.read_text(encoding="utf-8") if OUTPUT.exists() else ""
        if current != content:
            sys.exit("egg-azerothcore-wotlk.json n'est pas à jour : lancez python3 egg/build_egg.py")
        print("egg-azerothcore-wotlk.json est à jour")
        return
    OUTPUT.write_text(content, encoding="utf-8", newline="\n")
    print(f"Écrit : {OUTPUT.relative_to(ROOT)} ({len(content)} octets, {len(VARIABLES)} variables)")


if __name__ == "__main__":
    main()
