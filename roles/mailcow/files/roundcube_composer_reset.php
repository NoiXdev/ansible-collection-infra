<?php
// Composer updates a package in the way it was installed. A package installed
// from source whose .git is gone (as in a -complete tarball) cannot be
// updated; forget it so that the update installs it again. Only packages
// inside vendor/; plugins and their configuration stay.
$f = 'vendor/composer/installed.json';
if (!is_file($f)) { exit(0); }
$j = json_decode(file_get_contents($f), true);
if (!is_array($j)) { fwrite(STDERR, "$f is not JSON\n"); exit(1); }
$wrapped = isset($j['packages']);
$keep = []; $reset = [];
foreach ($wrapped ? $j['packages'] : $j as $p) {
    $rel = $p['install-path'] ?? ('../' . $p['name']);
    $path = 'vendor/composer/' . $rel;
    $inside = strpos($rel, '../') === 0 && strpos(substr($rel, 3), '../') === false;
    if ($inside && ($p['installation-source'] ?? '') === 'source' && !is_dir($path . '/.git')) {
        $reset[] = $p['name'];
        if (is_dir($path)) { exec('rm -rf ' . escapeshellarg($path), $o, $rc); if ($rc !== 0) { exit(1); } }
        continue;
    }
    $keep[] = $p;
}
if ($reset) {
    if ($wrapped) {
        $j['packages'] = $keep;
        $j['dev-package-names'] = array_values(array_diff($j['dev-package-names'] ?? [], $reset));
    } else {
        $j = $keep;
    }
    file_put_contents($f, json_encode($j, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES) . "\n");
}
echo implode("\n", $reset);
