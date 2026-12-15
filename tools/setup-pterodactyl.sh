#!/usr/bin/env bash
# =============================================================================
#  AzerothCore WotLK 3.3.5a : configuration du panel Pterodactyl en une commande
#
#  À lancer en root sur le VPS du panel :
#    bash <(curl -fsSL https://raw.githubusercontent.com/WavesOfNight/pterodactyl-azerothcore/main/tools/setup-pterodactyl.sh)
#
#   1. crée le nest « AzerothCore » et importe l'egg (ou le met à jour)
#   2. utilise le node existant, ou crée un node pour ce VPS (+ location)
#   3. ajoute les ports 3724 (connexion) et 8085 (monde) au node
#   4. si le node est ce VPS : installe / configure Wings (Docker + config.yml)
#   5. crée le serveur AzerothCore, qui s'installe puis démarre tout seul
#
#  Relançable sans risque : rien n'est dupliqué (l'egg est simplement mis à jour).
#  Toutes les questions ont une valeur par défaut (Entrée = accepter).
#  Mode automatique : AC_YES=1 (voir README, section « Script d'installation »).
# =============================================================================
set -euo pipefail

REPO_RAW="https://raw.githubusercontent.com/WavesOfNight/pterodactyl-azerothcore/main"
EGG_URL="${AC_EGG_URL:-$REPO_RAW/egg-azerothcore-wotlk.json}"
WINGS_CONFIG="${AC_WINGS_CONFIG:-/etc/pterodactyl/config.yml}"

C_B=$'\e[1m' C_G=$'\e[32m' C_Y=$'\e[33m' C_R=$'\e[31m' C_C=$'\e[36m' C_M=$'\e[35m' C_0=$'\e[0m'
say()     { printf '%s\n' "${C_C}${C_B}[AzerothCore]${C_0} $*"; }
ok()      { printf '%s\n' "${C_G}${C_B}[AzerothCore]${C_0} ${C_G}$*${C_0}"; }
warn()    { printf '%s\n' "${C_Y}${C_B}[AzerothCore]${C_0} ${C_Y}$*${C_0}" >&2; }
die()     { printf '%s\n' "${C_R}${C_B}[AzerothCore] ERREUR :${C_0} $*" >&2; exit 1; }
section() { printf '\n%s\n' "${C_M}${C_B}━━━━━━━━━━ $* ━━━━━━━━━━${C_0}"; }

has_tty() { [ "${AC_YES:-0}" != "1" ] && { : < /dev/tty; } 2> /dev/null; }

confirm() {  # <question> <o|n> [variable d'environnement]
    local q="$1" def="$2" env="${3:-}" a=""
    if [ -n "$env" ] && [ -n "${!env:-}" ]; then
        a="${!env}"
    elif has_tty; then
        printf '  %s%s%s %s : ' "$C_B" "$q" "$C_0" "$([ "$def" = o ] && echo '(O/n)' || echo '(o/N)')" > /dev/tty
        read -r a < /dev/tty || a=""
    fi
    [ -n "$a" ] || a="$def"
    case "${a,,}" in o | oui | y | yes | 1 | true) return 0 ;; *) return 1 ;; esac
}

# --------------------------------------------------------------------------
#  Prérequis
# --------------------------------------------------------------------------
[ "$(id -u)" = "0" ] || die "lancez ce script en root (par exemple : sudo -i, puis relancez la commande)."
command -v curl > /dev/null || die "curl est requis (apt install curl)."

PANEL_DIR="${AC_PANEL_DIR:-}"
if [ -z "$PANEL_DIR" ]; then
    for d in /var/www/pterodactyl /var/www/html/pterodactyl /var/www/panel /srv/pterodactyl /opt/pterodactyl; do
        if [ -f "$d/artisan" ] && grep -q '"pterodactyl/panel"' "$d/composer.json" 2> /dev/null; then PANEL_DIR="$d"; break; fi
    done
fi
if [ -z "$PANEL_DIR" ]; then
    while IFS= read -r f; do
        d=$(dirname "$f")
        if grep -q '"pterodactyl/panel"' "$d/composer.json" 2> /dev/null; then PANEL_DIR="$d"; break; fi
    done < <(find /var/www /srv /opt /home -maxdepth 4 -name artisan -type f 2> /dev/null)
fi
[ -n "$PANEL_DIR" ] && [ -f "$PANEL_DIR/artisan" ] \
    || die "panel Pterodactyl introuvable. Indiquez son dossier : AC_PANEL_DIR=/var/www/pterodactyl bash <(curl ...)"
[ -f "$PANEL_DIR/vendor/autoload.php" ] || die "$PANEL_DIR/vendor absent : le panel n'est pas installé complètement."

PHP_BIN="${AC_PHP:-$(command -v php || true)}"
[ -n "$PHP_BIN" ] || die "php introuvable."
OWNER=$(stat -c %U "$PANEL_DIR/storage")

TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
chmod 700 "$TMPD"
[ "$OWNER" = "root" ] || chown "$OWNER" "$TMPD"

# PHP du panel, exécuté avec l'utilisateur propriétaire du panel (fichiers de cache/logs corrects)
run_php() {
    local envs=()
    mapfile -t envs < <(env | grep -E '^AC_[A-Z0-9_]+=' || true)
    envs+=("AC_PANEL_DIR=$PANEL_DIR" "AC_STATE_FILE=$TMPD/state" "AC_EGG_JSON=$TMPD/egg.json"
           "AC_LOCAL_IP=${LOCAL_IP:-}" "AC_PUBLIC_IP=${PUBLIC_IP:-}" "HOME=$TMPD")
    if [ "$OWNER" = "root" ]; then
        (cd "$PANEL_DIR" && env "${envs[@]}" "$PHP_BIN" "$@")
    else
        (cd "$PANEL_DIR" && runuser -u "$OWNER" -- env "${envs[@]}" "$PHP_BIN" "$@")
    fi
}

state_get() { sed -n "s/^$1=//p" "$TMPD/state" | head -n 1; }

printf '%s\n' "${C_C}${C_B}"
cat << 'EOF'
   _                   _   _      ___
  /_\  ______ _ _ ___| |_| |_   / __|___ _ _ ___
 / _ \|_ / -_) '_/ _ \  _| ' \ | (__/ _ \ '_/ -_)
/_/ \_\/__\___|_| \___/\__|_||_| \___\___/_| \___|   Installation sur Pterodactyl
EOF
printf '%s\n' "$C_0"
say "Panel : $PANEL_DIR (utilisateur $OWNER, $("$PHP_BIN" -r 'echo PHP_VERSION;'))"

LOCAL_IP=$(ip -4 route get 1.1.1.1 2> /dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}' || true)
PUBLIC_IP="${AC_PUBLIC_IP:-$(curl -4 -fsS -m 6 https://api.ipify.org 2> /dev/null || curl -4 -fsS -m 6 https://ifconfig.me 2> /dev/null || true)}"
[[ "$PUBLIC_IP" =~ ^[0-9.]+$ ]] || PUBLIC_IP=""
say "IP de ce VPS : ${LOCAL_IP:-?} (publique : ${PUBLIC_IP:-inconnue})"

# --------------------------------------------------------------------------
#  Egg
# --------------------------------------------------------------------------
if [ -n "${AC_EGG_FILE:-}" ]; then
    cp "$AC_EGG_FILE" "$TMPD/egg.json"
else
    curl -fsSL --retry 3 "$EGG_URL" -o "$TMPD/egg.json" || die "téléchargement de l'egg impossible ($EGG_URL)."
fi
"$PHP_BIN" -r '$e = json_decode(file_get_contents($argv[1]), true); exit(($e["meta"]["version"] ?? "") === "PTDL_v2" ? 0 : 1);' "$TMPD/egg.json" \
    || die "le fichier de l'egg est invalide."
[ "$OWNER" = "root" ] || chown "$OWNER" "$TMPD/egg.json"

# Script PHP (services officiels du panel : mêmes validations que l'interface web)
cat > "$TMPD/setup.php" << 'PHP'
<?php
declare(strict_types=1);

use Illuminate\Http\UploadedFile;
use Pterodactyl\Models\Allocation;
use Pterodactyl\Models\Egg;
use Pterodactyl\Models\Location;
use Pterodactyl\Models\Nest;
use Pterodactyl\Models\Node;
use Pterodactyl\Models\Server;
use Pterodactyl\Models\User;
use Pterodactyl\Repositories\Wings\DaemonConfigurationRepository;
use Pterodactyl\Services\Allocations\AssignmentService;
use Pterodactyl\Services\Eggs\Sharing\EggImporterService;
use Pterodactyl\Services\Eggs\Sharing\EggUpdateImporterService;
use Pterodactyl\Services\Locations\LocationCreationService;
use Pterodactyl\Services\Nests\NestCreationService;
use Pterodactyl\Services\Nodes\NodeCreationService;
use Pterodactyl\Services\Servers\ServerCreationService;

$panel = getenv('AC_PANEL_DIR');
require $panel . '/vendor/autoload.php';
$app = require $panel . '/bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();

final class Io
{
    private static $tty = null;

    private static function tty()
    {
        if (self::$tty === null) {
            self::$tty = getenv('AC_YES') === '1' ? false : (@fopen('/dev/tty', 'r+') ?: false);
        }

        return self::$tty;
    }

    public static function line(string $s = ''): void { fwrite(STDOUT, $s . PHP_EOL); }
    public static function say(string $s): void { self::line("\033[36;1m[AzerothCore]\033[0m $s"); }
    public static function ok(string $s): void { self::line("\033[32;1m[AzerothCore]\033[0m \033[32m$s\033[0m"); }
    public static function warn(string $s): void { self::line("\033[33;1m[AzerothCore]\033[0m \033[33m$s\033[0m"); }
    public static function title(string $s): void { self::line(''); self::line("\033[35;1m━━━━━━━━━━ $s ━━━━━━━━━━\033[0m"); }

    public static function ask(string $q, string $default = '', ?string $env = null): string
    {
        $v = $env !== null ? getenv($env) : false;
        if ($v !== false && $v !== '') {
            self::line("  $q : $v");

            return trim($v);
        }
        $tty = self::tty();
        if ($tty === false) {
            self::line("  $q : $default");

            return $default;
        }
        fwrite($tty, "  \033[1m$q\033[0m" . ($default !== '' ? " [$default]" : '') . ' : ');
        $a = fgets($tty);
        $a = $a === false ? '' : trim($a);

        return $a === '' ? $default : $a;
    }

    public static function confirm(string $q, bool $default = true, ?string $env = null): bool
    {
        $a = self::ask($q . ($default ? ' (O/n)' : ' (o/N)'), $default ? 'o' : 'n', $env);

        return in_array(strtolower($a), ['o', 'oui', 'y', 'yes', '1', 'true'], true);
    }
}

function fail(string $message, int $code = 1): never
{
    Io::line("\033[31;1m[AzerothCore] ERREUR :\033[0m $message");
    exit($code);
}

function is_public_ip(string $ip): bool
{
    return (bool) filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_NO_PRIV_RANGE | FILTER_FLAG_NO_RES_RANGE);
}

function write_state(array $state): void
{
    $lines = [];
    foreach ($state as $k => $v) {
        $lines[] = $k . '=' . preg_replace('/[^A-Za-z0-9.:_\/-]/', '', (string) $v);
    }
    file_put_contents(getenv('AC_STATE_FILE'), implode("\n", $lines) . "\n");
}

function read_state(): array
{
    $state = [];
    foreach (file(getenv('AC_STATE_FILE'), FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [] as $line) {
        [$k, $v] = array_pad(explode('=', $line, 2), 2, '');
        $state[$k] = $v;
    }

    return $state;
}

function memory_total_mb(): int
{
    $info = @file_get_contents('/proc/meminfo') ?: '';

    return preg_match('/MemTotal:\s+(\d+)/', $info, $m) ? intdiv((int) $m[1], 1024) : 4096;
}

// ---------------------------------------------------------------------------
//  Étape 1 : nest + egg + node + ports
// ---------------------------------------------------------------------------
function phase_setup(): void
{
    Io::say('Pterodactyl ' . config('app.version') . ' - ' . config('app.url'));

    // ----- Egg
    Io::title('Nest et egg');
    $file = getenv('AC_EGG_JSON');
    $json = json_decode((string) file_get_contents($file), true, 512, JSON_THROW_ON_ERROR);
    $eggName = (string) $json['name'];
    $upload = new UploadedFile($file, 'egg-azerothcore-wotlk.json', 'application/json', null, true);

    $egg = Egg::query()->where('name', $eggName)->orderBy('id')->first();
    if ($egg) {
        $egg = app(EggUpdateImporterService::class)->handle($egg, $upload);
        Io::ok("Egg « $eggName » mis à jour (nest « {$egg->nest->name} », id {$egg->id})");
    } else {
        $nestName = Io::ask('Nom du nest', 'AzerothCore', 'AC_NEST_NAME');
        $nest = Nest::query()->where('name', $nestName)->first();
        if (!$nest) {
            $author = (string) (config('pterodactyl.service.author') ?: 'admin@example.com');
            $nest = app(NestCreationService::class)->handle([
                'name' => $nestName,
                'description' => 'World of Warcraft 3.3.5a (AzerothCore)',
            ], filter_var($author, FILTER_VALIDATE_EMAIL) ? $author : 'admin@example.com');
            Io::ok("Nest « $nestName » créé (id {$nest->id})");
        }
        $egg = app(EggImporterService::class)->handle($upload, $nest->id);
        Io::ok("Egg « $eggName » importé dans le nest « $nestName » (id {$egg->id})");
    }
    Io::say($egg->variables()->count() . ' variables, image ' . implode(', ', array_values($egg->docker_images ?? [])));

    // ----- Node
    Io::title('Node (machine qui fait tourner les serveurs)');
    $nodes = Node::query()->orderBy('id')->get();
    $node = null;
    $created = false;
    if ($id = getenv('AC_NODE_ID')) {
        $node = Node::query()->find((int) $id) ?? fail("node $id introuvable");
    } elseif ($nodes->count() === 1) {
        $n = $nodes->first();
        if (Io::confirm("Utiliser le node existant « {$n->name} » ({$n->fqdn})", true, 'AC_USE_EXISTING_NODE')) {
            $node = $n;
        }
    } elseif ($nodes->count() > 1) {
        foreach ($nodes as $n) {
            Io::line(sprintf('    %d) %s (%s)', $n->id, $n->name, $n->fqdn));
        }
        $choice = Io::ask('Numéro du node à utiliser, ou « nouveau »', (string) $nodes->first()->id, 'AC_NODE_CHOICE');
        if (ctype_digit($choice)) {
            $node = $nodes->firstWhere('id', (int) $choice) ?? fail("node $choice introuvable");
        }
    } else {
        Io::say('Aucun node : création d\'un node pour ce VPS.');
    }
    if (!$node) {
        $node = create_node();
        $created = true;
    } else {
        Io::ok("Node « {$node->name} » (id {$node->id}, {$node->scheme}://{$node->fqdn}:{$node->daemonListen})");
    }

    // ----- Ports
    $authPort = (int) (getenv('AC_AUTH_PORT') ?: 3724);
    $worldPort = (int) (getenv('AC_WORLD_PORT') ?: 8085);
    Io::title("Ports $authPort (connexion) et $worldPort (monde)");
    $local = (string) getenv('AC_LOCAL_IP');
    $public = (string) getenv('AC_PUBLIC_IP');
    $existing = Allocation::query()->where('node_id', $node->id)->where('port', $authPort)->orderBy('id')->first();
    $usedIps = Allocation::query()->where('node_id', $node->id)
        ->selectRaw('ip, COUNT(*) AS n')->groupBy('ip')->orderByDesc('n')->pluck('ip')->all();
    $default = $existing->ip ?? ($usedIps[0] ?? (is_public_ip($local) ? $local : '0.0.0.0'));
    $ip = Io::ask('IP des ports (IP de la carte réseau du node, 0.0.0.0 = toutes)', $default, 'AC_ALLOC_IP');
    $alias = ($ip === '0.0.0.0' || !is_public_ip($ip)) && $public !== '' ? $public : null;

    app(AssignmentService::class)->handle($node, [
        'allocation_ip' => $ip,
        'allocation_ports' => [(string) $authPort, (string) $worldPort],
        'allocation_alias' => $alias,
    ]);
    $auth = Allocation::query()->where('node_id', $node->id)->where('ip', $ip)->where('port', $authPort)->firstOrFail();
    $world = Allocation::query()->where('node_id', $node->id)->where('ip', $ip)->where('port', $worldPort)->firstOrFail();
    Io::ok("Ports prêts : $ip:$authPort et $ip:$worldPort" . ($alias ? " (affichés comme $alias)" : ''));

    write_state([
        'NODE_ID' => $node->id,
        'NODE_UUID' => $node->uuid,
        'NODE_NEW' => $created ? 1 : 0,
        'NODE_FQDN' => $node->fqdn,
        'NODE_SCHEME' => $node->scheme,
        'NODE_LISTEN' => $node->daemonListen,
        'NODE_SFTP' => $node->daemonSFTP,
        'EGG_ID' => $egg->id,
        'ALLOC_IP' => $ip,
        'ALLOC_ALIAS' => $alias ?? '',
        'ALLOC_AUTH' => $auth->id,
        'ALLOC_WORLD' => $world->id,
        'AUTH_PORT' => $authPort,
        'WORLD_PORT' => $worldPort,
    ]);
}

function create_node(): Node
{
    $location = Location::query()->orderBy('id')->first();
    if (!$location) {
        $location = app(LocationCreationService::class)->handle(['short' => 'local', 'long' => 'Ce VPS']);
        Io::ok('Location « local » créée');
    }
    $appUrl = (string) config('app.url');
    $panelHost = (string) (parse_url($appUrl, PHP_URL_HOST) ?: '');
    $panelHttps = str_starts_with($appUrl, 'https://');
    $public = (string) getenv('AC_PUBLIC_IP');
    $local = (string) getenv('AC_LOCAL_IP');
    $hostIsDomain = $panelHost !== '' && !filter_var($panelHost, FILTER_VALIDATE_IP) && $panelHost !== 'localhost';

    Io::line('  Le node sera ce VPS. Panel en HTTPS => le node doit avoir un nom de domaine avec certificat SSL');
    Io::line('  (le domaine du panel convient : même machine, même certificat Let\'s Encrypt).');
    $fqdn = Io::ask('Adresse du node (domaine ou IP)', $panelHttps && $hostIsDomain ? $panelHost : ($public ?: ($local ?: $panelHost)), 'AC_NODE_FQDN');
    $isIp = (bool) filter_var($fqdn, FILTER_VALIDATE_IP);
    $scheme = strtolower(Io::ask('Connexion à Wings (https ou http)', ($panelHttps && !$isIp) ? 'https' : 'http', 'AC_NODE_SCHEME'));
    $scheme = $scheme === 'https' ? 'https' : 'http';
    if ($scheme === 'https' && $isIp) {
        Io::warn('HTTPS impossible avec une adresse IP : http sera utilisé.');
        $scheme = 'http';
    }
    if ($panelHttps && $scheme === 'http') {
        Io::warn('Panel en HTTPS mais node en HTTP : le navigateur bloquera la console des serveurs.');
        Io::warn('Utilisez plutôt un nom de domaine avec certificat SSL pour le node.');
    }
    $mem = memory_total_mb();
    $disk = intdiv((int) (@disk_free_space('/') ?: 0), 1048576);
    $memory = (int) Io::ask('Mémoire allouable aux serveurs (Mo)', (string) max(2048, $mem - 1024), 'AC_NODE_MEMORY');
    $diskMb = (int) Io::ask('Disque allouable aux serveurs (Mo)', (string) max(20480, $disk - 5120), 'AC_NODE_DISK');
    $name = substr(trim((string) preg_replace('/[^\w .-]/', '-', gethostname() ?: 'vps')), 0, 100) ?: 'vps';

    $node = app(NodeCreationService::class)->handle([
        'name' => $name,
        'description' => 'Créé par le script AzerothCore',
        'location_id' => $location->id,
        'fqdn' => $fqdn,
        'scheme' => $scheme,
        'behind_proxy' => false,
        'public' => true,
        'maintenance_mode' => false,
        'memory' => $memory,
        'memory_overallocate' => 0,
        'disk' => $diskMb,
        'disk_overallocate' => 0,
        'upload_size' => 100,
        'daemonListen' => (int) (getenv('AC_WINGS_PORT') ?: 8080),
        'daemonSFTP' => (int) (getenv('AC_SFTP_PORT') ?: 2022),
        'daemonBase' => '/var/lib/pterodactyl/volumes',
    ]);
    Io::ok("Node « {$node->name} » créé (id {$node->id}, $scheme://$fqdn:{$node->daemonListen})");

    return $node;
}

// ---------------------------------------------------------------------------
//  Étape 2 : serveur AzerothCore (Wings doit répondre)
// ---------------------------------------------------------------------------
function phase_server(): void
{
    $state = read_state();
    $node = Node::query()->findOrFail((int) $state['NODE_ID']);
    $egg = Egg::query()->with('variables')->findOrFail((int) $state['EGG_ID']);
    $auth = Allocation::query()->findOrFail((int) $state['ALLOC_AUTH']);
    $world = Allocation::query()->findOrFail((int) $state['ALLOC_WORLD']);
    $address = $state['ALLOC_ALIAS'] !== '' ? $state['ALLOC_ALIAS'] : $auth->ip;

    Io::title('Serveur AzerothCore');
    foreach ([$auth, $world] as $a) {
        if ($a->server_id) {
            $srv = Server::query()->find($a->server_id);
            if ($srv && (int) $srv->egg_id === (int) $egg->id) {
                Io::ok("Le serveur « {$srv->name} » utilise déjà ce port : rien à créer.");
                Io::say('Panel : ' . rtrim((string) config('app.url'), '/') . '/server/' . $srv->uuidShort);
                summary_line("set realmlist $address");

                return;
            }
            fail("le port {$a->port} est déjà utilisé par le serveur « " . ($srv->name ?? '?') . ' ». Libérez-le ou relancez avec AC_AUTH_PORT / AC_WORLD_PORT.', 3);
        }
    }
    if (!Io::confirm('Créer le serveur AzerothCore maintenant', true, 'AC_CREATE_SERVER')) {
        Io::say('Serveur non créé : Admin -> Servers -> Create New (nest AzerothCore, ports déjà prêts).');

        return;
    }

    try {
        $info = app(DaemonConfigurationRepository::class)->setNode($node)->getSystemInformation();
        Io::ok('Wings répond sur ' . $node->getConnectionAddress() . ' (version ' . ($info['version'] ?? '?') . ')');
    } catch (Throwable $e) {
        Io::warn('Wings ne répond pas sur ' . $node->getConnectionAddress() . ' : ' . $e->getMessage());
        fail('démarrez Wings (systemctl status wings) puis relancez ce script : il reprendra à cette étape.', 3);
    }

    $admins = User::query()->where('root_admin', true)->orderBy('id')->get();
    $who = Io::ask('Propriétaire du serveur (e-mail ou nom d\'utilisateur)', (string) ($admins->first()->email ?? ''), 'AC_SERVER_OWNER');
    $owner = User::query()->where('email', $who)->orWhere('username', $who)->first() ?? fail("utilisateur « $who » introuvable");

    $used = (int) Server::query()->where('node_id', $node->id)->sum('memory');
    $limit = $node->memory_overallocate < 0 ? PHP_INT_MAX : (int) ($node->memory * (1 + $node->memory_overallocate / 100));
    $memDefault = (string) max(4096, min(8192, $limit - $used));
    $name = Io::ask('Nom du serveur', 'AzerothCore WotLK', 'AC_SERVER_NAME');
    $memory = (int) Io::ask('RAM du serveur en Mo (4096 minimum, 8192 conseillé)', $memDefault, 'AC_SERVER_MEMORY');
    $cpu = (int) Io::ask('CPU en % (100 = 1 cœur, 0 = illimité)', '0', 'AC_SERVER_CPU');
    $disk = (int) Io::ask('Disque en Mo (20480 minimum, 30720 conseillé)', '30720', 'AC_SERVER_DISK');
    $realm = mb_substr(Io::ask('Nom du royaume', 'AzerothCore', 'AC_REALM_NAME'), 0, 32);
    $gmUser = Io::ask('Compte MJ : identifiant', 'admin', 'AC_GM_USER');
    preg_match('/^[A-Za-z0-9_-]{1,16}$/', $gmUser) || fail('identifiant MJ invalide (1 à 16 lettres, chiffres, _ ou -)');
    $alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';
    $generated = '';
    for ($i = 0; $i < 12; ++$i) {
        $generated .= $alphabet[random_int(0, strlen($alphabet) - 1)];
    }
    $gmPass = Io::ask('Compte MJ : mot de passe (4 à 16 caractères)', $generated, 'AC_GM_PASS');
    preg_match('/^[A-Za-z0-9!@#$%^&*()_+=.,:?\/-]{4,16}$/', $gmPass) || fail('mot de passe MJ invalide (4 à 16 caractères, sans espace ni guillemet)');
    $modules = Io::ask('Modules à ajouter (ex. « mod-autobalance mod-eluna », vide = aucun)', '', 'AC_MODULES');

    $environment = [];
    foreach ($egg->variables as $v) {
        $environment[$v->env_variable] = (string) ($v->default_value ?? '');
    }
    $environment = array_merge($environment, [
        'AUTH_PORT' => (string) $auth->port,
        'WORLD_PORT' => (string) $world->port,
        'REALM_NAME' => $realm,
        'ADMIN_USERNAME' => $gmUser,
        'ADMIN_PASSWORD' => $gmPass,
        'MODULES_LIST' => $modules,
    ]);

    $server = app(ServerCreationService::class)->handle([
        'name' => $name,
        'description' => 'World of Warcraft 3.3.5a (AzerothCore)',
        'owner_id' => $owner->id,
        'egg_id' => $egg->id,
        'nest_id' => $egg->nest_id,
        'node_id' => $node->id,
        'allocation_id' => $auth->id,
        'allocation_additional' => [$world->id],
        'memory' => $memory,
        'swap' => 0,
        'disk' => $disk,
        'io' => 500,
        'cpu' => $cpu,
        'threads' => null,
        'oom_disabled' => true,
        'startup' => $egg->startup,
        'image' => array_values($egg->docker_images ?? [])[0] ?? fail("l'egg n'a pas d'image Docker"),
        'environment' => $environment,
        'database_limit' => 0,
        'allocation_limit' => 0,
        'backup_limit' => 3,
        'start_on_completion' => true,
    ]);

    Io::ok("Serveur « {$server->name} » créé (id {$server->id}) : installation lancée, il démarrera tout seul.");
    Io::line('');
    Io::line("  \033[1mPanel\033[0m          : " . rtrim((string) config('app.url'), '/') . '/server/' . $server->uuidShort);
    Io::line("  \033[1mCompte MJ\033[0m      : $gmUser / $gmPass");
    Io::line("  \033[1mPorts\033[0m          : {$auth->port} (connexion) et {$world->port} (monde)");
    summary_line("set realmlist $address");
    Io::line('  Installation : 10 à 60 min selon le CPU (compilation), puis 2 à 10 min au premier démarrage.');
}

function summary_line(string $realmlist): void
{
    Io::line("  \033[1mrealmlist.wtf\033[0m  : $realmlist");
}

try {
    match ($argv[1] ?? '') {
        'setup' => phase_setup(),
        'server' => phase_server(),
        default => fail('usage : setup.php setup|server'),
    };
} catch (Throwable $e) {
    $details = [];
    if (method_exists($e, 'errors')) {
        $details = array_merge(...array_values($e->errors()));
    } elseif (method_exists($e, 'getMessageBag')) {
        $details = $e->getMessageBag()->all();
    }
    fail(get_class($e) . ' : ' . $e->getMessage() . ($details ? ' - ' . implode(' ; ', $details) : ''));
}
PHP
[ "$OWNER" = "root" ] || chown "$OWNER" "$TMPD/setup.php"

# --------------------------------------------------------------------------
#  Étape 1 : nest, egg, node, ports
# --------------------------------------------------------------------------
run_php "$TMPD/setup.php" setup || die "configuration du panel interrompue (voir ci-dessus)."
NODE_ID=$(state_get NODE_ID)
NODE_UUID=$(state_get NODE_UUID)
NODE_NEW=$(state_get NODE_NEW)
NODE_FQDN=$(state_get NODE_FQDN)
NODE_SCHEME=$(state_get NODE_SCHEME)
NODE_LISTEN=$(state_get NODE_LISTEN)
NODE_SFTP=$(state_get NODE_SFTP)
AUTH_PORT=$(state_get AUTH_PORT)
WORLD_PORT=$(state_get WORLD_PORT)

# --------------------------------------------------------------------------
#  Wings (seulement si le node est ce VPS)
# --------------------------------------------------------------------------
install_wings() {
    if ! command -v docker > /dev/null 2>&1; then
        confirm "Docker n'est pas installé : l'installer maintenant (script officiel get.docker.com) ?" o AC_INSTALL_DOCKER \
            || die "Docker est nécessaire pour Wings."
        curl -fsSL https://get.docker.com | CHANNEL=stable sh
        systemctl enable --now docker
    fi
    if [ ! -x /usr/local/bin/wings ]; then
        local arch
        case "$(uname -m)" in
            x86_64) arch=amd64 ;;
            aarch64 | arm64) arch=arm64 ;;
            *) die "architecture $(uname -m) non supportée par Wings." ;;
        esac
        say "Téléchargement de Wings (dernière version officielle)..."
        curl -fsSL -o /usr/local/bin/wings "https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_$arch"
        chmod u+x /usr/local/bin/wings
    fi
    if [ ! -f /etc/systemd/system/wings.service ]; then
        cat > /etc/systemd/system/wings.service << 'UNIT'
[Unit]
Description=Pterodactyl Wings Daemon
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
User=root
WorkingDirectory=/etc/pterodactyl
LimitNOFILE=4096
PIDFile=/var/run/wings/daemon.pid
ExecStart=/usr/local/bin/wings
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
UNIT
        systemctl daemon-reload
    fi
    ok "Wings installé."
}

write_wings_config() {
    mkdir -p "$(dirname "$WINGS_CONFIG")"
    run_php "$PANEL_DIR/artisan" p:node:configuration "$NODE_ID" > "$TMPD/config.yml" \
        || die "génération de la configuration Wings impossible."
    if [ -f "$WINGS_CONFIG" ] && ! cmp -s "$TMPD/config.yml" "$WINGS_CONFIG"; then
        cp -p "$WINGS_CONFIG" "$WINGS_CONFIG.bak-$(date +%Y%m%d-%H%M%S)"
        say "Ancienne configuration sauvegardée : $WINGS_CONFIG.bak-*"
    fi
    install -m 600 "$TMPD/config.yml" "$WINGS_CONFIG"
    ok "Configuration Wings écrite : $WINGS_CONFIG"
    if [ "$NODE_SCHEME" = "https" ]; then
        local cert
        cert=$(sed -n 's/^ *cert: *//p' "$WINGS_CONFIG" | head -n 1)
        if [ -n "$cert" ] && [ ! -f "$cert" ]; then
            warn "Certificat SSL introuvable : $cert"
            warn "Créez-le (ex. certbot certonly --standalone -d $NODE_FQDN) ou utilisez le certificat du panel."
        fi
    fi
}

start_wings() {
    systemctl enable wings > /dev/null 2>&1 || true
    systemctl restart wings
    say "Démarrage de Wings..."
    for _ in $(seq 1 30); do
        if curl -sk -o /dev/null -m 3 "$NODE_SCHEME://127.0.0.1:$NODE_LISTEN/api/system" \
            || curl -sk -o /dev/null -m 3 "$NODE_SCHEME://$NODE_FQDN:$NODE_LISTEN/api/system"; then
            ok "Wings est démarré (port $NODE_LISTEN)."
            return 0
        fi
        sleep 2
    done
    warn "Wings ne répond pas encore : vérifiez avec « journalctl -u wings -n 50 »."
}

open_firewall() {
    command -v ufw > /dev/null 2>&1 && ufw status 2> /dev/null | grep -q "Status: active" || return 0
    if confirm "Pare-feu UFW actif : ouvrir les ports $AUTH_PORT, $WORLD_PORT, $NODE_LISTEN (Wings) et $NODE_SFTP (SFTP) ?" o AC_OPEN_FIREWALL; then
        for p in "$AUTH_PORT" "$WORLD_PORT" "$NODE_LISTEN" "$NODE_SFTP"; do ufw allow "$p/tcp" > /dev/null; done
        ok "Ports ouverts dans UFW."
    fi
}

WINGS_MODE="${AC_WINGS:-auto}"
section "Wings (démon du node)"
if [ "$WINGS_MODE" = "skip" ]; then
    say "Wings ignoré (AC_WINGS=skip)."
elif [ "$WINGS_MODE" = "config" ]; then
    write_wings_config
else
    LOCAL_NODE=0
    if [ "$NODE_NEW" = "1" ]; then
        LOCAL_NODE=1
    elif [ -f "$WINGS_CONFIG" ] && grep -q "$NODE_UUID" "$WINGS_CONFIG"; then
        LOCAL_NODE=1
        say "Ce VPS fait déjà tourner Wings pour ce node."
    elif confirm "Ce node tourne-t-il sur CE VPS (installer / configurer Wings ici) ?" n AC_NODE_IS_LOCAL; then
        LOCAL_NODE=1
    fi
    if [ "$LOCAL_NODE" = "1" ]; then
        command -v systemctl > /dev/null 2>&1 || die "systemd est requis pour Wings."
        if [ "$NODE_NEW" = "1" ] || ! grep -q "$NODE_UUID" "$WINGS_CONFIG" 2> /dev/null; then
            install_wings
            write_wings_config
            start_wings
        elif ! systemctl is-active --quiet wings; then
            [ -x /usr/local/bin/wings ] || install_wings
            start_wings
        else
            ok "Wings est actif."
        fi
        open_firewall
    else
        say "Node distant : Wings n'est pas modifié ici."
    fi
fi

# --------------------------------------------------------------------------
#  Étape 2 : serveur
# --------------------------------------------------------------------------
set +e
run_php "$TMPD/setup.php" server
rc=$?
set -e
[ "$rc" = "0" ] || exit "$rc"

section "Terminé"
ok "Tout est prêt. Suivez l'installation dans la console du serveur sur le panel."
say "Dans le client WoW 3.3.5a, mettez la ligne realmlist ci-dessus dans Data/frFR/realmlist.wtf (ou enUS)."
say "Ce script peut être relancé à tout moment (mise à jour de l'egg, rien n'est dupliqué)."
