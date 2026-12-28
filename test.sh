#!/usr/bin/env bash
# Starts everything and proves that it works. For CI: it DELETES this project's data at the start.
set -euo pipefail
cd "$(dirname "$0")"

[ "${CI:-}" = true ] || [ "${1:-}" = --delete-data ] || {
  echo "This deletes all links and backups of this project. To go ahead: ./test.sh --delete-data"
  exit 1
}

url=http://127.0.0.1:8080
pass() { echo "PASS  $1"; }
fail() {
  echo "FAIL  $1"
  docker compose ps --all
  docker compose logs --tail 25
  exit 1
}
status() { curl --silent --output /dev/null --max-time 10 --write-out '%{http_code}' "$1"; }
shorten() {
  curl --silent --fail --max-time 10 --json "{\"url\": \"$1\"}" "$url/api/links" |
    sed -E 's/.*"code":"([^"]+)".*/\1/'
}
clicks() { curl --silent --fail "$url/api/links/$1" | sed -E 's/.*"clicks":([0-9]+).*/\1/'; }
# Usage: until_true SECONDS COMMAND...
until_true() {
  local end=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 1
  done
}
sql() { docker compose exec -T db psql --username app --dbname links --quiet --tuples-only --command "$1"; }

bash setup.sh
docker compose down --volumes --remove-orphans
docker compose up --build --detach --wait --wait-timeout 180 || fail "the containers did not become healthy"

# 1. The app
code=$(shorten "https://example.com/hello?x=1")
target=$(curl --silent --output /dev/null --write-out '%{redirect_url}' "$url/$code")
[ "$target" = "https://example.com/hello?x=1" ] || fail "wrong redirect: $target"
has_click() { [ "$(clicks "$code")" = 1 ]; }
until_true 15 has_click || fail "the click was not counted"
pass "App: the link redirects, and the worker counted the click"

# 2. Load balancing
hosts=$(for _ in $(seq 20); do curl --silent "$url/health"; echo; done | sort -u | wc -l)
[ "$hosts" = 2 ] || fail "$hosts copies answered instead of 2"
pass "Load balancing: 2 copies of the API share the requests"

# 3. Networks
docker compose exec -T proxy nc -z -w 3 api 8000 || fail "the proxy cannot reach the API"
if docker compose exec -T proxy nc -z -w 3 db 5432 2>/dev/null; then fail "the proxy can reach the database"; fi
if docker compose exec -T db nc -z -w 3 1.1.1.1 443 2>/dev/null; then fail "the database can reach the internet"; fi
docker compose exec -T proxy nc -z -w 5 1.1.1.1 443 || fail "no internet at all, so the last check proves nothing"
pass "Networks: only the API can reach the database, and the database has no internet access"

# 4. Permissions and secrets
for service in proxy api worker cache; do
  [ "$(docker compose exec -T "$service" id -u)" != 0 ] || fail "$service runs as root"
  if docker compose exec -T "$service" touch /test 2>/dev/null; then fail "$service can change its own files"; fi
done
for container in $(docker compose ps --quiet); do
  if docker inspect "$container" | grep --quiet --file secrets/db_password; then fail "the password is visible in a container's settings"; fi
done
if docker image history --no-trunc url-shortener | grep --quiet --file secrets/db_password; then fail "the password is in the image"; fi
pass "Security: no root in 4 services, read-only files, and the password is not in settings or the image"

# 5. A crash while visitors keep coming
before=$(docker inspect --format '{{.RestartCount}}' "$(docker compose ps --quiet api | head -n 1)")
crashed=$(docker compose ps --quiet api | head -n 1)
failed=0
for i in $(seq 200); do
  [ "$i" != 20 ] || docker exec "$crashed" python -c 'import os, signal; os.kill(1, signal.SIGTERM)'
  [ "$(status "$url/$code")" = 302 ] || failed=$((failed + 1))
  sleep 0.05
done
[ "$failed" = 0 ] || fail "$failed of 200 visits failed"
restarted() {
  [ "$(docker inspect --format '{{.RestartCount}}' "$crashed")" -gt "$before" ] &&
    [ "$(docker inspect --format '{{.State.Health.Status}}' "$crashed")" = healthy ]
}
until_true 40 restarted || fail "the stopped copy was not restarted"
pass "Recovery: Docker restarted a stopped copy, and 0 of 200 visits failed"

# 6. Life without the cache
docker compose stop cache
[ "$(status "$url/$code")" = 302 ] || fail "links do not work without the cache"
docker compose start cache
until_true 30 docker compose exec -T cache redis-cli ping >/dev/null || fail "the cache did not come back"
pass "Cache down: links keep working from the database"

# 7. Data survives new containers
docker compose down
docker compose up --detach --wait --wait-timeout 120 || fail "the containers did not start again"
[ "$(status "$url/api/links/$code")" = 200 ] || fail "the link is gone"
pass "Volumes: links survived deleting and recreating every container"

# 8. Backup and restore
docker compose run --rm backup once
sql "DELETE FROM links"
[ "$(status "$url/api/links/$code")" = 404 ] || fail "the link was not deleted, so this proves nothing"
docker compose run --rm backup restore
[ "$(status "$url/api/links/$code")" = 200 ] || fail "the link was not restored"
pass "Backup: every link was deleted, then restored from the backup"

# 9. Too many requests
limited=0
for _ in $(seq 60); do
  answer=$(curl --silent --output /dev/null --write-out '%{http_code}' --json '{"url": "https://example.com"}' "$url/api/links")
  [ "$answer" != 429 ] || limited=$((limited + 1))
done
[ "$limited" -gt 0 ] || fail "nothing was limited"
pass "Rate limit: $limited of 60 quick requests were refused"

# 10. Image size
docker build --quiet --file Dockerfile.simple --tag url-shortener:simple . >/dev/null
megabytes() { echo $(($(docker image inspect --format '{{.Size}}' "$1") / 1000000)); }
small=$(megabytes url-shortener)
large=$(megabytes url-shortener:simple)
[ "$small" -lt $((large / 2)) ] || fail "the image is $small MB, against $large MB for the simple one"
pass "Image size: $small MB instead of $large MB"

echo "All 10 checks passed"
