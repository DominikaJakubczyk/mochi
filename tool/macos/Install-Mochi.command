#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ ! -d 'Mochi.app' ]; then
  echo 'Nie znaleziono Mochi.app obok instalatora.'
  exit 1
fi
destination="$HOME/Applications"
mkdir -p "$destination"
backup=''
if [ -e "$destination/Mochi.app" ]; then
  backup="$destination/Mochi-backup-$(date +%Y%m%d-%H%M%S).app"
  mv "$destination/Mochi.app" "$backup"
fi
if ! /usr/bin/ditto 'Mochi.app' "$destination/Mochi.app"; then
  rm -rf "$destination/Mochi.app"
  if [ -n "$backup" ]; then mv "$backup" "$destination/Mochi.app"; fi
  exit 1
fi
echo 'Usuwam kwarantannę wyłącznie z zainstalowanej kopii Mochi.app.'
/usr/bin/xattr -dr com.apple.quarantine "$destination/Mochi.app" || true
/usr/bin/open "$destination/Mochi.app"
echo "Mochi zainstalowane w $destination"
