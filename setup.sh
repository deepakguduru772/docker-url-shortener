#!/usr/bin/env bash
# Creates a random database password. Run once, before "docker compose up".
set -euo pipefail
cd "$(dirname "$0")"

if [ -s secrets/db_password ]; then
  echo "secrets/db_password already exists, keeping it"
  exit 0
fi
mkdir -p secrets
chmod 700 secrets # Other users of this computer cannot look inside.
od -An -N24 -tx1 /dev/urandom | tr -d ' \n' >secrets/db_password
chmod 644 secrets/db_password # The containers' own users have to read it.
echo "Created secrets/db_password"
