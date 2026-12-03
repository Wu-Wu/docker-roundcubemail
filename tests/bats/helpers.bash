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

# --- twofactor_gauthenticator (TOTP 2FA) ---------------------------------------
# Fixed fixture secret so codes are derivable client-side; fixture-local, not a
# secret. Codes need oathtool (CI: apt oathtool; macOS: brew oath-toolkit).
TFA_SECRET=JBSWY3DPEHPK3PXP

tfa_totp() { oathtool --base32 --totp "$TFA_SECRET" --digits=6; }

request_token() {  # CSRF token of the authenticated UI; it lives in the page
                   # JSON env, the settings markup has an empty hidden _token
  body '?_task=mail' | grep -oE '"request_token":"[^"]+"' | head -1 | cut -d'"' -f4
}

tfa_save() {  # $1 = 1/0; JAR must be authenticated. The effect is asserted by
              # the caller through tfa_prefs: the save response is a plugin
              # action JSON, and its successfully_saved label also ships on
              # the anonymous login page, so the text proves nothing
  local page token
  page=$(body '?_task=mail')
  [[ "$page" == *"_task=logout"* ]] || { echo "tfa_save: jar not authenticated" >&3; return 1; }
  token=$(printf '%s' "$page" | grep -oE '"request_token":"[^"]+"' | head -1 | cut -d'"' -f4)
  [[ -n "$token" ]] || { echo "tfa_save: no request_token on authed page" >&3; return 1; }
  curl -s -b "$JAR" -c "$JAR" -o /dev/null "$BASE/?_task=settings&_action=plugin.twofactor_gauthenticator-save" \
    --data-urlencode "_token=$token" \
    --data-urlencode "2FA_activate=$1" \
    --data-urlencode "2FA_secret=$TFA_SECRET" \
    --data-urlencode '2FA_recovery_codes[0]='
}

tfa_prefs() {  # serialized user prefs mentioning the plugin (sqlite fixture)
  exec_in php83 -r '$p = new PDO("sqlite:/data/db/roundcubemail.db"); foreach ($p->query("SELECT preferences FROM users") as $r) { if (strpos($r["preferences"], "twofactor_gauthenticator") !== false) echo $r["preferences"]; }'
}

tfa_challenge() {  # $1 jar; password step while 2FA is on; echoes the page it
                   # returns (TOTP challenge) or the redirect body when 2FA is off
  local token
  token=$(curl -s -c "$1" "$BASE/?_task=login" \
    | grep -oE 'name="_token" value="[^"]+"' | head -1 | cut -d'"' -f4)
  curl -s -b "$1" -c "$1" "$BASE/?_task=login" \
    --data-urlencode "_token=$token" \
    --data-urlencode "_action=login" \
    --data-urlencode "_user=$IMAP_USER" \
    --data-urlencode "_pass=$IMAP_PASS"
}

tfa_post_code() {  # $1 jar, $2 challenge page, $3 code; echoes the Location header.
                   # NB: the code step is a FULL re-login (user+pass+code) - without
                   # credentials the core treats the request as an anonymous failed
                   # login and tears the session down before the plugin sees the code
  local token
  token=$(printf '%s' "$2" | grep -oE 'name="_token" value="[^"]+"' | head -1 | cut -d'"' -f4)
  curl -s -b "$1" -c "$1" -D "$1.h" "$BASE/?_task=login" \
    --data-urlencode "_token=$token" \
    --data-urlencode "_task=login" \
    --data-urlencode "_action=login" \
    --data-urlencode "_user=$IMAP_USER" \
    --data-urlencode "_pass=$IMAP_PASS" \
    --data-urlencode "_code_2FA=$3" >/dev/null
  grep -i '^location' "$1.h" | head -1 | tr -d '\r'
}

tfa_login() {  # $1 jar; password+TOTP login; afterwards export JAR=$1 for asserts.
               # Retries once: a code that crossed the minute boundary between
               # generation and POST counts as wrong and kills the session
  local jar="$1" page loc i
  for i in 1 2; do
    page=$(tfa_challenge "$jar")
    [[ "$page" == *"2-Factor Authentication"* ]] || { echo "password step gave no TOTP challenge" >&3; return 1; }
    loc=$(tfa_post_code "$jar" "$page" "$(tfa_totp)")
    [[ "$loc" == *"_task=mail"* ]] && return 0
    echo "TOTP rejected (landed: ${loc:-no redirect}); retrying" >&3
  done
  return 1
}
