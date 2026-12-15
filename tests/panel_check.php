<?php
// Vérifie l'état du panel après tools/setup-pterodactyl.sh (CI).
// Usage : php tests/panel_check.php <dossier du panel>
declare(strict_types=1);

use Pterodactyl\Models\Allocation;
use Pterodactyl\Models\Egg;
use Pterodactyl\Models\Nest;
use Pterodactyl\Models\Node;
use Pterodactyl\Models\Server;

$panel = $argv[1] ?? '/var/www/pterodactyl';
require $panel . '/vendor/autoload.php';
$app = require $panel . '/bootstrap/app.php';
$app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();

$errors = 0;
function check(string $label, bool $ok, string $detail = ''): void
{
    global $errors;
    echo ($ok ? 'OK    ' : 'ÉCHEC ') . $label . ($detail !== '' ? " ($detail)" : '') . PHP_EOL;
    if (!$ok) {
        ++$errors;
        echo "::error title=Panel::$label $detail" . PHP_EOL;
    }
}

$egg = json_decode((string) file_get_contents(__DIR__ . '/../egg-azerothcore-wotlk.json'), true);

$nests = Nest::query()->where('name', 'AzerothCore')->get();
check('un seul nest AzerothCore', $nests->count() === 1, 'trouvés : ' . $nests->count());

$eggs = Egg::query()->where('name', $egg['name'])->get();
check("un seul egg « {$egg['name']} »", $eggs->count() === 1, 'trouvés : ' . $eggs->count());
$e = $eggs->first();
check('egg dans le nest AzerothCore', $e && $nests->first() && (int) $e->nest_id === (int) $nests->first()->id);
check('variables de l\'egg', $e && $e->variables()->count() === count($egg['variables']), $e ? (string) $e->variables()->count() : '-');
check('image Docker', $e && array_values($e->docker_images) === array_values($egg['docker_images']));
check('commande d\'arrêt', $e && $e->config_stop === $egg['config']['stop'], $e->config_stop ?? '-');
check('script d\'installation', $e && $e->script_install === $egg['scripts']['installation']['script']);

$nodes = Node::query()->get();
check('un seul node', $nodes->count() === 1, 'trouvés : ' . $nodes->count());
$node = $nodes->first();
check('node 127.0.0.1 en http', $node && $node->fqdn === '127.0.0.1' && $node->scheme === 'http');

foreach ([3724, 8085] as $port) {
    $allocs = Allocation::query()->where('port', $port)->get();
    check("port $port créé une seule fois", $allocs->count() === 1, 'trouvés : ' . $allocs->count());
}

$servers = Server::query()->where('egg_id', $e->id ?? 0)->get();
check('un seul serveur AzerothCore', $servers->count() === 1, 'trouvés : ' . $servers->count());
$s = $servers->first();
if ($s) {
    $ports = Allocation::query()->where('server_id', $s->id)->orderBy('port')->pluck('port')->map(fn ($p) => (int) $p)->all();
    check('ports attribués au serveur', $ports === [3724, 8085], implode(',', $ports));
    check('port principal 3724', (int) $s->allocation->port === 3724);
    check('propriétaire admin', $s->user->email === 'admin@example.com');
    check('ressources', (int) $s->memory === 8192 && (int) $s->disk === 30720 && (int) $s->cpu === 0, "{$s->memory} Mo / {$s->disk} Mo / {$s->cpu} %");
    $vars = $s->variables()->get()->mapWithKeys(fn ($v) => [$v->env_variable => $v->server_value])->all();
    $stored = Pterodactyl\Models\ServerVariable::query()->where('server_id', $s->id)->count();
    check('variables du serveur enregistrées', $stored === count($egg['variables']), (string) $stored);
    check('compte MJ', ($vars['ADMIN_USERNAME'] ?? null) === 'admin' && ($vars['ADMIN_PASSWORD'] ?? null) === 'Test1234');
    check('ports dans les variables', ($vars['AUTH_PORT'] ?? null) === '3724' && ($vars['WORLD_PORT'] ?? null) === '8085');
    check('royaume', ($vars['REALM_NAME'] ?? null) === 'CI Realm', $vars['REALM_NAME'] ?? '-');
    check('valeurs par défaut', ($vars['DB_MODE'] ?? null) === 'internal' && ($vars['BUILD_TYPE'] ?? null) === 'Release');
}

echo $errors === 0 ? 'Panel : tout est correct' . PHP_EOL : "Panel : $errors erreur(s)" . PHP_EOL;
exit($errors === 0 ? 0 : 1);
