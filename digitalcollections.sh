#!/usr/bin/env bash
# Upgrade www.digitalcollections.library.appstate.edu from Omeka S 4.1.1 to 4.2.1,
# keeping the 3D (ThingLink) embeds and fixing Folksonomy, Feed and CSS Editor.
#
# Run as yourself (not sudo), from anywhere:
#   bash digitalcollections.sh            # everything up to the browser steps, pausing to ask
#   bash digitalcollections.sh rollback   # undo the upgrade (old code + pre-upgrade database)
#   bash digitalcollections.sh cleanup    # a week or so later
#
# Safe to run again: steps already done are skipped. Lives next to update.sh in omeka-s-update.

[ -n "$BASH_VERSION" ] || { echo "Run this with bash: bash $0"; exit 1; }

export OMEKA=${OMEKA:-/var/www/html}
export SITE_URL=${SITE_URL:-https://www.digitalcollections.library.appstate.edu}
SME=${SME:-$HOME/Site-Media-Embed}          # clone of candelariajr/Site-Media-Embed
SME_REPO=https://github.com/candelariajr/Site-Media-Embed.git
UPDATE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/update.sh"
THEME=centerrow

die()     { echo "STOP: $*" >&2; exit 1; }
heading() { printf '\n== %s\n' "$*"; }
ask()     { local a; read -rp "$1 [y/N] " a; [[ $a == [yY]* ]]; }

[ "$(id -u)" != 0 ] || die "run this as yourself, not with sudo"
[ -f "$UPDATE" ] || die "update.sh isn't next to this script ($UPDATE)"
[ -f "$OMEKA/config/database.ini" ] || die "OMEKA=$OMEKA isn't the Omeka S folder"

case "${1:-run}" in
  rollback|cleanup) exec bash "$UPDATE" "$1" ;;
  run) ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac

# The swap renames things in the site folder, so this account must be able to write to it
# and to everything at its top level except files/ (uploads) and logs/.
noaccess=()
[ -w "$OMEKA" ] || noaccess+=("$OMEKA")
while IFS= read -r e; do
  [ -w "$e" ] || noaccess+=("$e")
done < <(find "$OMEKA" -mindepth 1 -maxdepth 1 -type d ! -name files ! -name logs ! -name .upgrade; echo "$OMEKA/config")
if [ ${#noaccess[@]} -gt 0 ]; then
  echo "STOP: $(id -un) can't write to:"; printf '  %s\n' "${noaccess[@]}" | head -10
  [ ${#noaccess[@]} -gt 10 ] && echo "  ...and $(( ${#noaccess[@]} - 10 )) more"
  echo "Nothing was changed. Ask the server admin to run this, then run this script again:"
  echo "  sudo setfacl -m u:$(id -un):rwx ${noaccess[*]}"
  exit 1
fi

ver=$(sed -n "s/.*const VERSION = '\([^']*\)'.*/\1/p" "$OMEKA/application/Module.php")
echo "Site folder: $OMEKA (Omeka S $ver)"
echo "Site URL:    $SITE_URL"
if [ "$ver" = 4.2.1 ]; then
  echo "Already on 4.2.1. If you haven't yet, in the browser:"
  echo "  $SITE_URL/admin -> log in -> \"Update database\" -> log in again"
  echo "  Admin -> Modules -> \"Upgrade\" on every module that shows it"
  echo "Undo: bash $0 rollback    Later: bash $0 cleanup"
  exit 0
fi
[ -d "$OMEKA/.upgrade/old" ] && die "an upgrade is already swapped in; finish it, or: bash $0 rollback"


heading "Site-Media-Embed files ($SME)"
if [ -d "$SME/.git" ]; then git -C "$SME" pull -q || die "git pull failed in $SME"
else git clone -q "$SME_REPO" "$SME" || die "couldn't clone $SME_REPO"; fi
for f in application/view/omeka/site/item/show.phtml application/view/common/block-layout/file.phtml \
         patches/folksonomy-4.2.patch patches/feed-autoload.patch patches/csseditor-no-site.patch; do
  [ -f "$SME/$f" ] || die "$SME/$f is missing (are the patches committed to Site-Media-Embed?)"
done
echo "OK"


heading "3D templates into themes/$THEME (survive upgrades)"
for rel in omeka/site/item/show.phtml common/block-layout/file.phtml; do
  src="$SME/application/view/$rel"; dst="$OMEKA/themes/$THEME/view/$rel"
  if cmp -s "$src" "$dst"; then echo "already there: $dst"
  else mkdir -p "$(dirname "$dst")" && cp "$src" "$dst" || die "couldn't copy to $dst"; echo "copied: $dst"; fi
done


heading "Serve files over https (replaces the VideoRenderer.php hack)"
cfg="$OMEKA/config/local.config.php"
if grep -q "'file_store'" "$cfg"; then
  echo "already set: $(grep -o "'base_uri' => '[^']*'" "$cfg")"
  grep -q "'base_uri' => '$SITE_URL/files'" "$cfg" || echo "(note: that isn't $SITE_URL/files; check it's right)"
else
  cp "$cfg" "$HOME/local.config.php.bak"
  sed -i "0,/^return \[/s##return [\n    'file_store' => ['local' => ['base_uri' => '$SITE_URL/files']],#" "$cfg"
  if php -l "$cfg" >/dev/null; then echo "added base_uri $SITE_URL/files (backup: ~/local.config.php.bak)"
  else cp "$HOME/local.config.php.bak" "$cfg"; die "config/local.config.php broke; put the backup back"; fi
fi


heading "Module patches"
# Folksonomy fallback: the same one-line fix as folksonomy-4.2.patch, done by search
# and replace, so line endings or spacing don't matter. Exit 0 = fixed or already fixed.
folksonomy_fix() {
  local f="$1/src/View/Helper/TagCount.php"
  [ -f "$f" ] || return 1
  grep -q "method_exists(\$adapter, 'createQueryBuilder')" "$f" && return 0
  cp "$f" "$f.pre-fix" || return 1
  if php -r '
      $f = $argv[1]; $s = file_get_contents($f);
      $re = "/\\\$subQb\s*=\s*\\\$adapter->getEntityManager\(\)\s*->createQueryBuilder\(\)/";
      if (preg_match_all($re, $s) !== 1) exit(1);
      $new = "\$subQb = (method_exists(\$adapter, \x27createQueryBuilder\x27) ? \$adapter->createQueryBuilder() : \$adapter->getEntityManager()->createQueryBuilder())";
      file_put_contents($f, preg_replace($re, str_replace("\\", "\\\\", $new), $s)) or exit(1);
    ' "$f" && php -l "$f" >/dev/null 2>&1; then
    rm -f "$f.pre-fix"; return 0
  fi
  mv "$f.pre-fix" "$f"; return 1
}

SKIPPED=()
for p in Folksonomy:folksonomy-4.2 Feed:feed-autoload CSSEditor:csseditor-no-site; do
  m=${p%%:*}; file="$SME/patches/${p#*:}.patch"; dir="$OMEKA/modules/$m"
  [ -d "$dir" ] || { echo "skip $m (not installed)"; continue; }
  if (cd "$dir" && patch -p1 -R --dry-run -s -f < "$file" >/dev/null 2>&1) ||
     { [ "$m" = Folksonomy ] && grep -q "method_exists(\$adapter, 'createQueryBuilder')" "$dir/src/View/Helper/TagCount.php" 2>/dev/null; }; then
    echo "already patched: $m"
  elif (cd "$dir" && patch -p1 --dry-run -s -f < "$file" >/dev/null 2>&1) &&
       (cd "$dir" && patch -p1 -s -f --no-backup-if-mismatch < "$file" >/dev/null 2>&1); then
    echo "patched: $m"
  elif [ "$m" = Folksonomy ] && folksonomy_fix "$dir"; then
    echo "patched: $m (search-and-replace; the .patch file didn't fit this copy)"
  else
    echo "WARNING: couldn't patch $m; leaving it as it is and carrying on"
    SKIPPED+=("$m")
  fi
done
for m in "${SKIPPED[@]}"; do
  case $m in
    Folksonomy) echo "  -> Folksonomy unpatched: on 4.2.1 its Tag Cloud block will show an error page. Everything else works." ;;
    Feed)       echo "  -> Feed unpatched: RSS/Atom feeds stay broken, as they are today." ;;
    CSSEditor)  echo "  -> CSS Editor unpatched: Universal Viewer's full-screen page stays broken, as it is today." ;;
  esac
done
sudo -n systemctl reload php-fpm 2>/dev/null && echo "reloaded php-fpm" ||
  echo "(couldn't reload php-fpm; ask the admin to, then continue)"

echo
echo "Still on $ver. Check the live site now: a 3D item, a page with a Media block,"
echo "a video, a tag cloud, and $SITE_URL/s/<site-slug>/rss"
ask "Does it all look right?" || die "stopped before the upgrade; nothing else changed. Backup of the config: ~/local.config.php.bak"


heading "Pre-flight check (takes a minute)"
out=$(bash "$UPDATE" check 2>&1); rc=$?
echo "$out"
broken=$(echo "$out" | grep '^BROKEN')
[ -z "$broken" ] || [ "$ALLOW_INCOMPATIBLE" = yes ] ||
  die "a module above is BROKEN; to go ahead anyway: ALLOW_INCOMPATIBLE=yes bash $0"
[ $rc = 0 ] || die "the pre-flight check found a problem (see above); nothing on the live site changed"
echo
ask "Pre-flight OK. Back up the database, stage 4.2.1 and swap it in now?" || die "stopped; the live site hasn't changed"


heading "Back up and stage (live site untouched)"
bash "$UPDATE" prepare || die "prepare failed; the live site hasn't changed"

heading "Swap"
bash "$UPDATE" swap || die "swap failed; see the message above"
for m in "${SKIPPED[@]}"; do echo "Reminder: $m wasn't patched (see the WARNING above)."; done
