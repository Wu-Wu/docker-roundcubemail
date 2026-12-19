#!/usr/bin/env bash
# smoke.sh - runtime health of the image, no external dependencies but docker.
#
#   SMOKE_IMAGE=rc-test:local EXPECT_VERSION=1.7.7 tests/smoke.sh
#
# Starts a throwaway container (sqlite DB, ephemeral volumes), waits for s6
# init, asserts web/UI/plugin wiring, tears everything down. Exits non-zero
# on the first failing assertion group; every check prints PASS/FAIL.

set -euo pipefail

SMOKE_IMAGE="${SMOKE_IMAGE:-rc-test:local}"
SMOKE_PORT="${SMOKE_PORT:-8123}"
EXPECT_VERSION="${EXPECT_VERSION:-}"
NAME="rc-smoke-$$"
TMP="$(mktemp -d)"
BASE="http://127.0.0.1:${SMOKE_PORT}"
fail=0

# container writes into the bind mounts as abc(911); on CI runners the host
# uid differs and a plain rm -rf fails - let a root container empty the tree
# first, then drop the (host-owned) directory itself
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  if [ -d "$TMP" ]; then
    docker run --rm -v "$TMP:/scratch" --entrypoint sh "$SMOKE_IMAGE" \
      -c 'rm -rf /scratch/* /scratch/.[!.]* 2>/dev/null; true' >/dev/null 2>&1 || true
    rm -rf "$TMP" || true
  fi
}
trap cleanup EXIT

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; fail=1; }

http_code() { curl -so /dev/null -w '%{http_code}' "$1"; }

echo "smoke: image=${SMOKE_IMAGE} port=${SMOKE_PORT}"

docker run -d --name "$NAME" -p "127.0.0.1:${SMOKE_PORT}:80" \
  -e ROUNDCUBEMAIL_IMAP_URL='tls://imap.invalid' \
  -e ROUNDCUBEMAIL_DB_TYPE=sqlite \
  -v "${TMP}/config:/config" -v "${TMP}/data:/data" \
  "$SMOKE_IMAGE" >/dev/null

# wait for the real UI: the lsio fallback stub page answers HTTP 200 too,
# so poll for the rcmail marker instead of the status code
for _ in $(seq 1 180); do
  curl -s "$BASE/?_task=login" | grep -q rcmail && break
  sleep 1
done

# extra plugins are installed asynchronously (GitHub downloads) and php opcache
# revalidates config files with a delay - poll for the final visible state
# (twofactor JS on the login page) instead of file existence
for _ in $(seq 1 120); do
  curl -s "$BASE/?_task=login" | grep -q "plugins/twofactor_gauthenticator/" && break
  sleep 1
done

[[ "$(http_code "$BASE/")" == "200" ]] \
  && pass "GET /" || fail "GET /"
[[ "$(http_code "$BASE/?_task=login")" == "200" ]] \
  && pass "GET login" || fail "GET login"
[[ "$(http_code "$BASE/skins/elastic/styles/styles.css")" == "200" ]] \
  && pass "elastic skin css" || fail "elastic skin css"
# bundled gmail skin: built assets (gitignored upstream, produced by the
# image build) must be served from /data/skins through the public symlink
[[ "$(http_code "$BASE/skins/gmail/styles/styles.min.css")" == "200" ]] \
  && pass "gmail skin css" || fail "gmail skin css"
[[ "$(http_code "$BASE/skins/gmail/ui.min.js")" == "200" ]] \
  && pass "gmail skin js" || fail "gmail skin js"

ver="$(docker exec "$NAME" grep -m1 -oE "RCMAIL_VERSION', '[^']+'" \
        /app/www/src/program/include/iniset.php | grep -oE "[0-9.]+")"
if [[ -n "$EXPECT_VERSION" && "$ver" != "$EXPECT_VERSION" ]]; then
  fail "RCMAIL_VERSION=$ver, expected $EXPECT_VERSION"
else
  pass "RCMAIL_VERSION=$ver"
fi

# plugin wiring: evaluate the merged enabled-plugin list the config produces
# (php evaluates plugins.inc.php + extra.inc.php), so the check does not care
# whether the list is static or runtime-discovered
enabled="$(docker exec "$NAME" php -r '$config = ["plugins" => []]; include "/config/roundcubemail/plugins.inc.php"; include "/config/roundcubemail/extra.inc.php"; echo implode(" ", $config["plugins"]);')"
for p in easy_unsubscribe twofactor_gauthenticator; do
  case " ${enabled} " in
    *" ${p} "*) pass "plugin enabled: $p" ;;
    *) fail "plugin enabled: $p" ;;
  esac
done
for p in $(docker exec "$NAME" jq -r '.disabled[] // empty' /app/plugins.json); do
  case " ${enabled} " in
    *" ${p} "*) fail "plugin disabled: $p" ;;
    *) pass "plugin disabled: $p" ;;
  esac
done

# twofactor hook must render into the login page (JS is only referenced when
# the plugin is loaded and its login_page hook ran)
if curl -s "$BASE/?_task=login" | grep -q "plugins/twofactor_gauthenticator/"; then
  pass "twofactor assets served on login page"
else
  fail "twofactor assets served on login page"
fi

errs="$(docker exec "$NAME" sh -c 'if [ -f /data/logs/errors ]; then wc -l < /data/logs/errors; else echo 0; fi')"
if [[ "${errs// /}" == "0" ]]; then
  pass "php error log empty"
else
  fail "php error log has ${errs} lines:"
  docker exec "$NAME" cat /data/logs/errors || true
fi

if [[ -n "$(docker ps --filter "name=^${NAME}$" --format '{{.Status}}' | grep -i restarting || true)" ]]; then
  fail "container is restarting"
else
  pass "container stable"
fi

echo "smoke: $([[ $fail == 0 ]] && echo OK || echo FAILED)"
exit "$fail"
