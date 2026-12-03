#!/usr/bin/env bash
# matrix.sh - per-plugin init matrix without IMAP.
#
#   SMOKE_IMAGE=rc-test:local tests/matrix.sh [plugin ...]
#
# Plugin init hooks run on every request including the unauthenticated login
# page, so a fatal (bad hook signature, missing extension, broken config) is
# visible without a mailbox. For each bundled plugin: boot the image with all
# *other* plugins disabled and this one enabled, wait for the login page,
# require a clean PHP error log. .extra plugins are excluded (smoke/20_crawl
# cover them with network + real login).

set -euo pipefail

SMOKE_IMAGE="${SMOKE_IMAGE:-rc-test:local}"
PLUGINS=()
IMAGE_TMP="$(mktemp -d)"
trap 'rm -rf "$IMAGE_TMP"' EXIT

ALL=()
# --entrypoint: bypass s6 /init, whose stage-1 migration logs would pollute stdout
while IFS= read -r line; do ALL+=("$line"); done < <(docker run --rm --entrypoint ls "$SMOKE_IMAGE" /app/www/src/plugins)
if [[ $# -gt 0 ]]; then PLUGINS=("$@"); else PLUGINS=("${ALL[@]}"); fi

run_one() {  # $1 = plugin to keep enabled; prints PASS/FAIL, returns status
  local only="$1" pj name code errs
  pj="${IMAGE_TMP}/${only}.json"
  jq -nc --arg keep "$only" --argjson all "$(printf '%s\n' "${ALL[@]}" | jq -R . | jq -s .)" \
    '{disabled: ($all - [$keep]), extra: []}' > "$pj"

  name="rc-mx-${only}-$$"
  docker run -d --name "$name" -p 127.0.0.1:0:80 \
    -e ROUNDCUBEMAIL_IMAP_URL='tls://imap.invalid' \
    -e ROUNDCUBEMAIL_DB_TYPE=sqlite \
    -v "${pj}:/app/plugins.json:ro" \
    "$SMOKE_IMAGE" >/dev/null

  local port i
  port="$(docker inspect -f '{{(index (index .NetworkSettings.Ports "80/tcp") 0).HostPort}}' "$name")"
  code=000
  for i in $(seq 1 120); do
    # rcmail marker: the lsio fallback stub answers 200 as well
    if curl -s -m 2 "http://127.0.0.1:${port}/?_task=login" | grep -q rcmail; then
      code=200; break
    fi
    sleep 1
  done

  # missing errors file == clean; only a failed exec is ERR
  errs="$(docker exec "$name" sh -c 'if [ -f /data/logs/errors ]; then wc -l < /data/logs/errors; else echo 0; fi' 2>/dev/null || echo ERR)"
  docker rm -f "$name" >/dev/null 2>&1

  if [[ "$code" == "200" && "$errs" == "0" ]]; then
    echo "PASS  ${only}"
  else
    echo "FAIL  ${only}  (login http ${code}, php errors: ${errs})"
    return 1
  fi
}

echo "matrix: image=${SMOKE_IMAGE} plugins=${#PLUGINS[@]}"
bad=0
for p in "${PLUGINS[@]}"; do
  run_one "$p" || bad=$((bad+1))
done
echo "matrix: ${#PLUGINS[@]} checked, ${bad} failed"
exit "$((bad > 0))"
