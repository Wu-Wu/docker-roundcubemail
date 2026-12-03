# 20_crawl.bats - authorized crawl over the dovecot stand.
# Broad test: every task/section exercises the hooks of all enabled plugins;
# the assertion is absence of 5xx and absence of PHP errors, not per-feature UI.

load 'helpers'

setup_file() {
  stand_up
  JAR="$BATS_FILE_TMPDIR/cookies"
  login "$IMAP_USER" "$IMAP_PASS"
}
teardown_file() { stand_down; }

setup() { JAR="$BATS_FILE_TMPDIR/cookies"; }

@test "login through the IMAP fixture" {
  assert_authed
}

@test "crawl tasks and settings sections" {
  local urls=(
    "?_task=mail&_action=list&_mbox=INBOX"
    "?_task=mail&_action=view&_mbox=INBOX&_uid=1"
    "?_task=addressbook&_action=list"
    "?_task=settings"
    "?_task=settings&_action=section&_section=preferences"
    "?_task=settings&_action=section&_section=identities"
    "?_task=contact"
  )
  local u code bad=""
  assert_authed || { echo "session lost before crawl" >&3; return 1; }
  for u in "${urls[@]}"; do
    code="$(hit "$u")"
    [[ "$code" == "200" ]] || bad="${bad}  ${code} ${u}\n"
  done
  if [[ -n "$bad" ]]; then printf '%b' "$bad" >&3; return 1; fi
}

@test "no PHP errors after the crawl" {
  local n
  n="$(errors_count)"
  if [[ "$n" != "0" ]]; then errors_dump; return 1; fi
}

@test "fixture mail is delivered in INBOX (IMAP side)" {
  local n
  n="$(mailbox_count "$IMAP_USER" INBOX)"
  [[ "$n" == "1" ]] || { echo "INBOX has ${n:-?} messages, expected 1" >&3; return 1; }
}

@test "enabled plugin renders JS on the login page" {
  # server-side proof that the .extra wiring renders; easy_unsubscribe is a
  # pure client template/toolbar plugin and needs the browser layer (follow-up)
  curl -s "$BASE/?_task=login" | grep -q "plugins/twofactor_gauthenticator/"
}

# the TOTP 2FA flow lives in 30_twofactor.bats: it flips per-user state and
# must not interleave with the crawl session
