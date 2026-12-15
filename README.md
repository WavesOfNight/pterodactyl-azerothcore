# AzerothCore WotLK 3.3.5a : egg Pterodactyl clé en main

[![Image Docker](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/docker.yml/badge.svg)](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/docker.yml)
[![Test E2E](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/e2e.yml/badge.svg)](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/e2e.yml)
[![CI](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/ci.yml/badge.svg)](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/ci.yml)
[![Script panel](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/panel.yml/badge.svg)](https://github.com/WavesOfNight/pterodactyl-azerothcore/actions/workflows/panel.yml)

Un serveur **World of Warcraft 3.3.5a (AzerothCore)** prêt à jouer dans Pterodactyl, sans rien configurer :
tu importes l'egg, tu crées le serveur, tu cliques sur **Start**. Le SQL, les fichiers, les données client et
le compte MJ sont créés automatiquement.

| | |
|---|---|
| 🛠️ **Compilation** | Clang 18 + Ninja + LLD, `Release` (-O3), Boost statique, en-têtes précompilés, jobs calculés selon les vCPU/RAM |
| 🧩 **Modules** | Liste libre (`mod-ale mod-autobalance ...`), clonés, compilés et SQL importé automatiquement |
| 🗄️ **Base de données** | MySQL 8 **embarqué** dans le conteneur (zéro config) ou MySQL externe |
| 📦 **Données client** | dbc / maps / vmaps / mmaps téléchargées automatiquement (version adaptée au core) |
| 👑 **Compte MJ** | Créé au premier démarrage (niveau 3), identifiants affichés dans la console |
| ⚡ **Anti-lag** | `MapUpdate.Threads` selon les vCPU réellement alloués, TcpNodelay, tampons réseau, visibilité, threads SQL, **jemalloc** (intégré à AzerothCore) |
| 🔁 **Multi-processus** | `authserver` en arrière-plan (relance auto) + `worldserver` au premier plan (console interactive) |
| 🛡️ **Arrêt propre** | Bouton Stop = `server shutdown 1` → sauvegarde des joueurs → authserver → MySQL. Aucun rollback |
| 💾 **Sauvegardes** | Dump SQL `auth` + `characters` à chaque démarrage dans `backups/` |
| ✅ **Testé** | Chaque modification est testée en CI : installation complète, import SQL, connexion SRP6 réelle, arrêt et redémarrage |

---

## ⚡ Installation en une commande (sur le VPS du panel)

Connecte-toi en SSH au VPS où est installé ton panel Pterodactyl, passe en root, puis lance :

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/WavesOfNight/pterodactyl-azerothcore/main/tools/setup-pterodactyl.sh)
```

Le script pose quelques questions (Entrée = valeur par défaut) puis :

1. crée le nest **AzerothCore** et importe l'egg (ou le **met à jour** s'il existe déjà) ;
2. utilise ton node, ou **crée un node pour ce VPS** (+ location) s'il n'y en a pas ;
3. ajoute les ports **3724** et **8085** au node ;
4. si le node est ce VPS : installe Docker + Wings si besoin, écrit `/etc/pterodactyl/config.yml`, démarre Wings
   et ouvre les ports dans UFW ;
5. crée le serveur AzerothCore (RAM, disque, royaume, compte MJ) : il s'installe et **démarre tout seul**.

Il utilise les services officiels du panel (mêmes validations que l'interface web) et peut être relancé sans risque.
Mode sans questions : préfixe la commande par des variables, par exemple
`AC_YES=1 AC_GM_PASS=MonMotDePasse AC_REALM_NAME="Mon Serveur" bash <(curl -fsSL ...)`.

| Variable | Rôle |
|---|---|
| `AC_YES=1` | Accepte toutes les valeurs par défaut |
| `AC_PANEL_DIR` | Dossier du panel (détecté automatiquement, ex. `/var/www/pterodactyl`) |
| `AC_NODE_ID` | Node à utiliser (sinon : le seul node existant, ou création) |
| `AC_NODE_FQDN` / `AC_NODE_SCHEME` | Adresse et `https`/`http` d'un nouveau node |
| `AC_ALLOC_IP` | IP des ports 3724/8085 (`0.0.0.0` = toutes les IP du VPS) |
| `AC_WINGS` | `auto` (défaut), `skip` (ne pas toucher à Wings), `config` (écrire seulement config.yml) |
| `AC_CREATE_SERVER=0` | Ne pas créer le serveur |
| `AC_SERVER_NAME`, `AC_SERVER_MEMORY`, `AC_SERVER_CPU`, `AC_SERVER_DISK`, `AC_SERVER_OWNER` | Serveur créé |
| `AC_REALM_NAME`, `AC_GM_USER`, `AC_GM_PASS`, `AC_MODULES` | Royaume, compte MJ, modules |

> Panel en **HTTPS** : un nouveau node doit avoir un **nom de domaine avec certificat SSL** (le domaine du panel
> convient s'ils sont sur la même machine), sinon le navigateur bloque la console des serveurs.

## 🚀 Installation manuelle (5 minutes)

### 1. Importer l'egg
1. Télécharge **[egg-azerothcore-wotlk.json](https://raw.githubusercontent.com/WavesOfNight/pterodactyl-azerothcore/main/egg-azerothcore-wotlk.json)**
   (clic droit → *Enregistrer le lien sous…*).
2. Panel Pterodactyl → **Admin → Nests** → *Import Egg* → choisis le fichier → nest au choix (ex : crée un nest « World of Warcraft »).

### 2. Créer les allocations
Admin → **Nodes** → ton nœud → **Allocation** : ajoute les ports **3724** (auth) et **8085** (monde) sur l'IP publique du nœud.

### 3. Créer le serveur
Admin → **Servers → Create New** :
- **Nest / Egg** : AzerothCore WotLK 3.3.5a
- **Allocation principale** : `3724` ; **allocations supplémentaires** : `8085`
- **Ressources** : voir le tableau ci-dessous
- Les variables peuvent rester par défaut (tout est automatique). Mets juste ton **identifiant/mot de passe MJ** si tu veux les choisir.

L'installation compile AzerothCore : **15 à 60 min** selon le CPU (suis-la dans la console d'installation).

### 4. Démarrer
Clique sur **Start**. Au tout premier démarrage :
1. MySQL embarqué est initialisé, les bases `acore_auth`, `acore_world`, `acore_characters` sont créées ;
2. AzerothCore importe tout le SQL (**5 à 15 min**, une seule fois) ;
3. le royaume est enregistré avec ton IP publique et le compte MJ est créé.

Quand la console affiche **« Serveur AzerothCore prêt ! »**, c'est bon. Les infos de connexion sont aussi dans le
fichier **`CONNEXION.txt`** (gestionnaire de fichiers).

### 5. Jouer
Dans le dossier du client WoW 3.3.5a (build 12340), édite `Data/frFR/realmlist.wtf` (ou `enUS`, etc.) :
```
set realmlist <IP_DE_TON_SERVEUR>
```
Connecte-toi avec le compte MJ affiché dans la console.

---

## 📏 Ressources recommandées

| | Minimum | Recommandé | Gros serveur |
|---|---|---|---|
| **RAM** | 4 Go | 8 Go | 12 Go + |
| **CPU** | 200 % (2 vCPU) | 400 % (4 vCPU) | 600 % + |
| **Disque** | 20 Go | 30 Go | 40 Go + |

La RAM couvre MySQL embarqué + worldserver + authserver. Avec moins de 4 Go la compilation est très lente
(1 seul job) voire impossible. Le disque contient les sources + build (~6 Go), les données client (~4 Go) et MySQL (~2 Go).

---

## 👑 Comptes et commandes utiles (console du panel)

```
account create <nom> <motdepasse>        # créer un compte joueur
account set gmlevel <nom> 3 -1           # droits MJ : 3 = admin, -1 = tous les royaumes
account set password <nom> <mdp> <mdp>   # changer un mot de passe
server info                              # état du serveur
saveall                                  # sauvegarder tous les joueurs
server restart 60                        # redémarrage du worldserver dans 60 s (MySQL et auth restent actifs)
```

---

## ⚙️ Variables

| Variable | Défaut | Rôle |
|---|---|---|
| `DB_MODE` | `internal` | `internal` = MySQL 8 embarqué automatique, `external` = ton serveur MySQL 8 |
| `DB_HOST` / `DB_PORT` | `127.0.0.1` / `3306` | MySQL externe |
| `DB_USER` / `DB_PASS` | `acore` / *(vide)* | Mot de passe généré automatiquement en mode internal |
| `DB_AUTH_NAME` / `DB_WORLD_NAME` / `DB_CHAR_NAME` | `acore_auth` / `acore_world` / `acore_characters` | Noms des bases (ou chaîne `hôte;port;user;mdp;base`) |
| `DB_EXPOSE_PORT` | `0` | Port d'allocation pour ouvrir le MySQL embarqué à HeidiSQL / Keira3 |
| `AUTH_PORT` / `WORLD_PORT` | `3724` / `8085` | Doivent correspondre aux allocations |
| `REALM_NAME` / `REALM_TYPE` | `AzerothCore` / `normal` | Nom et type (`normal`, `pvp`, `rp`, `rppvp`) |
| `REALM_ADDRESS` | `auto` | IP/domaine annoncé aux joueurs (`auto` = détection) |
| `ADMIN_USERNAME` / `ADMIN_PASSWORD` | `admin` / *(aléatoire)* | Compte MJ automatique (vide = désactivé) |
| `CORE_REPO` / `CORE_BRANCH` | azerothcore-wotlk / `master` | Dépôt à compiler (fork possible) |
| `MODULES_LIST` | *(vide)* | Modules séparés par des espaces |
| `BUILD_TYPE` | `Release` | `Release`, `RelWithDebInfo`, `Debug` |
| `TOOLS_BUILD` | `none` | Extracteurs : `none`, `all`, `db-only`, `maps-only` |
| `CPU_TARGET` | `generic` | `native` = `-march=native` |
| `EXTRA_CMAKE_FLAGS` | *(vide)* | Options CMake supplémentaires |
| `AUTO_UPDATE` | `0` | `1` = mise à jour + recompilation incrémentale à chaque démarrage |
| `DATA_URL` | `auto` | Données client : `auto`, URL `.zip/.7z/.tar.*`, ou `none` |
| `USE_JEMALLOC` | `1` | Compile avec jemalloc (intégré à AzerothCore). `0` = allocateur glibc (après réinstallation) |
| `AUTO_TUNE` | `1` | Optimisations auto à chaque démarrage (`0` = réglages manuels conservés) |
| `PERF_PROFILE` | `balanced` | Visibilité : `blizzlike`, `balanced`, `performance` |
| `WORLD_AUTO_RESTART` | `1` | Relance du worldserver après crash |
| `BACKUP_KEEP` | `5` | Nombre de sauvegardes SQL gardées (`0` = off) |

### Ce que `AUTO_TUNE=1` règle à chaque démarrage
| Réglage | Valeur |
|---|---|
| `MapUpdate.Threads` | vCPU alloués − 1 (quota cgroup réel, pas les cœurs de l'hôte) |
| `UseProcessors` / `ProcessPriority` | `0` / `1` |
| `Network.Threads` / `Network.OutUBuff` / `Network.TcpNodelay` | `2` / `65536` / `1` |
| `SocketTimeOutTime` / `SocketTimeOutTimeActive` | `900000` / `60000` |
| `Visibility.Distance.*` | selon `PERF_PROFILE` |
| `*Database.WorkerThreads` / `SynchThreads` | Login 1/1, World 2/1, Characters 2 à 4/2 |
| MySQL embarqué | buffer pool selon la RAM, binlog désactivé, `flush_log_at_trx_commit=2` |

> Les options `Visibility.Notify.Period.*` ont été supprimées d'AzerothCore : elles ne sont donc pas injectées.
> `ProcessPriority = 1` demande la capacité `CAP_SYS_NICE` que Docker ne donne pas : AzerothCore l'indique
> par un message sans conséquence.

---

## 🧩 Modules

Renseigne `MODULES_LIST` puis clique sur **Réinstaller** (Paramètres → Réinstaller le serveur) :
```
mod-autobalance mod-ale mod-transmog mod-ah-bot mod-solo-lfg mod-npc-buffer
```
- un nom seul = `https://github.com/azerothcore/<nom>` ; quelques modules connus hébergés ailleurs sont trouvés tout seuls
  (`mod-individual-progression`, `mod-reagent-bank`, `mod-challenge-modes` → ZhengPeiRu21, `mod-junk-to-gold` → noisiver)
- `utilisateur/depot` = `https://github.com/utilisateur/depot`
- URL complète acceptée, suffixe `#branche` possible (`mod-autobalance#master`)
- `mod-eluna` a été renommé `mod-ale` (moteur Lua) : les deux noms marchent, le dossier est nommé `mod-ale`

Le SQL des modules (`data/sql/db-*`) est importé automatiquement au démarrage, les fichiers `.conf` des modules
sont créés dans `server/etc/modules/`. Avec **mod-ale** (ex-Eluna), place tes scripts Lua dans `lua_scripts/`.

**Playerbots** : `CORE_REPO=https://github.com/mod-playerbots/azerothcore-wotlk.git`, `CORE_BRANCH=Playerbot`,
`MODULES_LIST=mod-playerbots/mod-playerbots`.

---

## 🔄 Mises à jour

- **Bouton Réinstaller** = mise à jour : sources du core et des modules récupérées, recompilation **incrémentale**
  (seuls les fichiers modifiés sont recompilés). Configs, données, bases et comptes sont conservés.
- **`AUTO_UPDATE=1`** : la même chose automatiquement à chaque démarrage.
- Les mises à jour SQL sont appliquées toutes seules par AzerothCore au démarrage suivant.
- Les scripts de l'egg se mettent à jour avec l'image Docker (créer `.egg/no-script-sync` pour les figer).

## 💾 Sauvegardes

- À chaque démarrage : `backups/sql-AAAAMMJJ-HHMMSS.sql.gz` (bases auth + characters), les 5 derniers sont gardés.
- Les sauvegardes Pterodactyl excluent `azerothcore/build/` (reconstruit automatiquement) via `.pteroignore`.
- Restaurer : `gunzip -c backups/sql-XXXX.sql.gz | mysql ...` (ou via HeidiSQL avec `DB_EXPOSE_PORT`).

## 🗄️ MySQL externe

`DB_MODE=external` + `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASS`. MySQL **8.0 ou plus** requis (exigence d'AzerothCore).
Si l'utilisateur a le droit `CREATE`, les bases sont créées toutes seules. Avec les bases de l'onglet *Databases*
du panel (un utilisateur différent par base), mets dans chaque variable de base la chaîne complète
`hôte;port;utilisateur;motdepasse;nom_de_la_base`.

---

## 📁 Arborescence du serveur

```
/home/container
├── start.sh              lanceur (commande de démarrage)
├── CONNEXION.txt         realmlist + compte MJ
├── scripts/              logique de l'egg (synchronisée avec l'image)
├── azerothcore/          sources git (+ build/)
│   └── modules/          modules clonés
├── server/
│   ├── bin/              authserver, worldserver
│   └── etc/              authserver.conf, worldserver.conf, modules/*.conf   ← tes réglages
├── data/                 dbc, maps, vmaps, mmaps
├── mysql/                MySQL embarqué
├── logs/                 Server.log, Errors.log, DBErrors.log, Auth.log, mysql-error.log ...
├── backups/              dumps SQL
└── lua_scripts/          scripts Lua (mod-ale / Eluna)
```

Les clés suivantes sont réécrites à chaque démarrage (variables du panel) : connexions aux bases, ports, `BindIP`,
`DataDir`, `LogsDir`, `SourceDirectory`, `Updates.*`, `GameType`, et, si `AUTO_TUNE=1`, les réglages de performance.
Tout le reste de `worldserver.conf` (rates XP, drop, etc.) est à toi.

---

## 🧯 Dépannage

| Problème | Solution |
|---|---|
| Installation qui échoue en compilation | Plus de RAM (4 Go mini) puis Réinstaller ; voir `logs/cmake-configure.log` |
| Bloqué sur « Starting » au 1er démarrage | Normal : import SQL (5 à 15 min). Suis la console |
| « Unable to connect » dans le client | Vérifie les allocations 3724/8085, le pare-feu, et `REALM_ADDRESS` |
| Le royaume apparaît hors ligne | Le worldserver démarre encore, ou le port 8085 n'est pas alloué |
| Mot de passe MJ perdu | `account set password admin <mdp> <mdp>` dans la console, ou change `ADMIN_PASSWORD` |
| Image Docker introuvable | Le paquet GHCR doit être **public** (voir ci-dessous) |

---

## 🏗️ Pour les mainteneurs

```
docker/      Dockerfile de l'image (compilation + exécution) et entrypoint Pterodactyl
scripts/     common.sh, build.sh, server.sh, create_account.py (copiés dans /opt/azerothcore-egg)
egg/         install.sh (script d'installation de l'egg), start.sh, build_egg.py (génère le JSON)
tests/       test E2E : simule Wings, connexion SRP6 réelle, arrêt propre ; test du script sur un vrai panel
tools/       setup-pterodactyl.sh : configuration du panel en une commande (nest, egg, node, ports, Wings, serveur)
```
- `python3 egg/build_egg.py` régénère `egg-azerothcore-wotlk.json`.
- L'image `ghcr.io/wavesofnight/pterodactyl-azerothcore:ubuntu-24.04` est construite par GitHub Actions (amd64 + arm64)
  à chaque modification et chaque lundi (correctifs de sécurité). Elle est publique : aucun identifiant n'est nécessaire.
- Le test E2E reproduit Wings (conteneur d'installation root, conteneur de jeu UID 988 en lecture seule), compile le
  core, importe les bases, se connecte avec un vrai client SRP6, arrête proprement puis redémarre sans réimport.

Licence MIT. AzerothCore est sous licence GPL-2.0 ; World of Warcraft est une marque de Blizzard Entertainment.
Ce projet n'est affilié ni à Blizzard ni à AzerothCore.
