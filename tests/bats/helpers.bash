# bats helpers: test stand lifecycle + roundcube HTTP session.
# IMAP credentials here are fixture-local, not secrets.

export COMPOSE_FILE="${COMPOSE_FILE:-$BATS_TEST_DIRNAME/../fixtures/compose.test.yml}"
BASE="http://127.0.0.1:${SMOKE_PORT:-8123}"
WEB_SVC=roundcube
IMAP_USER=test
IMAP_PASS=testpass

stand_up() {
  docker compose -f "$COMPOSE_FILE" up -d
  # first container init clones .extra plugins from GitHub: allow generous time;
  # readiness marker is rcmail (the lsio fallback stub page answers 200 too)
  for _ in $(seq 1 180); do
    curl -s "$BASE/?_task=login" | grep -q rcmail && break
    sleep 1
  done
  # .extra plugins install asynchronously and opcache revalidates with a delay:
  # gate on the rendered state the tests assert, or plugin tests race the init
  for _ in $(seq 1 120); do
    curl -s "$BASE/?_task=login" | grep -q "plugins/twofactor_gauthenticator/" && return 0
    sleep 1
  done
  echo "stand not ready (twofactor assets never rendered)" >&3
  docker compose -f "$COMPOSE_FILE" logs --tail 40 >&3 || true
  return 1
}

stand_down() { docker compose -f "$COMPOSE_FILE" down -v --remove-orphans; }

exec_in() { docker compose -f "$COMPOSE_FILE" exec -T "$WEB_SVC" "$@"; }

# cookie jar shared by all tests of one file: live in $BATS_FILE_TMPDIR so the
# bats process isolation between @test blocks does not drop the session
login() {  # $1 user, $2 pass ; jar at $JAR
  local token
  token=$(curl -s -c "$JAR" "$BASE/?_task=login" \
    | grep -oE 'name="_token" value="[^"]+"' | head -1 | cut -d'"' -f4)
  [[ -n "$token" ]] || { echo "no _token on login page" >&3; return 1; }
  # NB: input ids are rcmloginuser/rcmloginpwd but POST names are _user/_pass
  curl -s -b "$JAR" -c "$JAR" -o /dev/null "$BASE/?_task=login" \
    --data-urlencode "_token=$token" \
    --data-urlencode "_action=login" \
    --data-urlencode "_user=$1" \
    --data-urlencode "_pass=$2"
  assert_authed
}

assert_authed() {
  local body
  # -L: twofactor force_enrollment 302s every task page to the 2FA settings
  # page until enrollment; the authenticated UI is only visible after follow
  body="$(curl -s -L -b "$JAR" "$BASE/?_task=mail")"
  [[ "$body" == *"Authentication Failed"* || "$body" == *"storage server failed"* ]] && return 1
  # only the authenticated UI renders a logout action; the anonymous mail page
  # embeds a login form and matched loose 'task=mail'+'rcmail' checks before
  [[ "$body" == *"_task=logout"* && "$body" == *"rcmail"* ]]
}

hit() { curl -s -L -b "$JAR" -o /dev/null -w '%{http_code}' "$BASE/$1"; }

body() { curl -s -L -b "$JAR" "$BASE/$1"; }

errors_count() {
  exec_in sh -c 'if [ -f /data/logs/errors ]; then wc -l < /data/logs/errors; else echo 0; fi' | tr -d ' '
}

errors_dump() { exec_in cat /data/logs/errors >&3 || true; }

mailbox_count() {  # $1 = user, $2 = mbox; doveadm on the dovecot fixture
  docker compose -f "$COMPOSE_FILE" exec -T dovecot \
    doveadm mailbox status -u "$1" messages "$2" | grep -oE 'messages=[0-9]+' | cut -d= -f2
}
