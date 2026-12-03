#!/usr/bin/env bash
# Read-only: prints what's needed to plan the Omeka S upgrade. Changes nothing.
#   bash omeka-s-update/server-info.sh
cd "${OMEKA:-/var/www/html}" || exit 1
echo "== who"; id -un; ls -ld . application themes modules files
echo "== config mentions"; grep -n -i "itemshowcase\|item-showcase\|semver\|block_layouts" config/local.config.php
echo "== sites and blocks"
php -r '
$c = parse_ini_file("config/database.ini");
$dsn = !empty($c["unix_socket"]) ? "mysql:unix_socket={$c["unix_socket"]};dbname={$c["dbname"]}"
     : "mysql:host=" . ($c["host"] ?: "localhost") . (!empty($c["port"]) ? ";port={$c["port"]}" : "") . ";dbname={$c["dbname"]}";
$p = new PDO($dsn, $c["user"], $c["password"]);
foreach ($p->query("SELECT slug, theme FROM site ORDER BY theme, slug") as $r) echo "site  $r[0]  theme=$r[1]\n";
foreach ($p->query("SELECT layout, COUNT(*) n FROM site_page_block GROUP BY layout ORDER BY layout") as $r) echo "block $r[0]  x$r[1]\n";
'
echo "== theme overrides present"
for t in themes/*/; do t=$(basename "$t"); printf "%-14s" "$t"
  for f in omeka/site/item/show.phtml common/block-layout/file.phtml common/block-layout/item-with-metadata.phtml common/block-layout/item-showcase.phtml; do
    [ -f "themes/$t/view/$f" ] && printf " %s" "$(basename "$f")"; done; echo; done
echo "== uses of semver.min.js"; grep -rln "semver.min.js" application modules themes 2>/dev/null | head -5
echo "== done"
