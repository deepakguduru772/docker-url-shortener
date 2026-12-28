#!/bin/sh
# Runs in the backup container. Commands: daily, once, list, restore [FILE]
set -eu

PGPASSWORD=$(cat /run/secrets/db_password)
export PGPASSWORD

save() {
  file="/backups/links-$(date -u +%Y%m%d-%H%M%S).dump"
  # Write to another name first, so an unfinished backup is never mistaken for a good one.
  pg_dump --format custom --file "$file.part"
  mv "$file.part" "$file"
  find /backups -name 'links-*.dump' -mtime +7 -delete
  echo "Saved $(basename "$file")"
}

case "${1:-}" in
  daily)
    while true; do
      save || echo "The backup failed, trying again tomorrow"
      sleep 86400
    done
    ;;
  once) save ;;
  list) ls -l /backups ;;
  restore)
    file=${2:-$(ls /backups | grep '^links-.*\.dump$' | tail -n 1)}
    [ -n "$file" ] || { echo "There are no backups"; exit 1; }
    # All or nothing: if anything goes wrong, the current data stays as it is.
    pg_restore --clean --if-exists --single-transaction --dbname links "/backups/$(basename "$file")"
    echo "Restored $file"
    ;;
  *) echo "Use: daily, once, list or restore [FILE]"; exit 2 ;;
esac
