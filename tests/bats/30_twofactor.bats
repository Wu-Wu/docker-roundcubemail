# 30_twofactor.bats - twofactor_gauthenticator TOTP flow over the dovecot stand.
# State is per-file: teardown_file tears the stack down (-v), so enabling 2FA
# here never leaks into 20_crawl.bats (which runs first, alphabetically).
# The IMAP credentials and the TOTP secret are fixture-local, not secrets.

load 'helpers'

setup_file() {
  command -v oathtool >/dev/null || { echo "oathtool not on PATH (apt: oathtool)" >&3; return 1; }
  stand_up
}
teardown_file() { stand_down; }

@test "enable 2FA writes the secret to user prefs" {
  JAR="$BATS_FILE_TMPDIR/enable"
  login "$IMAP_USER" "$IMAP_PASS"
  tfa_save 1
  local prefs
  prefs="$(tfa_prefs)"
  [[ "$prefs" == *"$TFA_SECRET"* ]] || { echo "secret not in prefs: $prefs" >&3; return 1; }
  [[ "$prefs" == *'s:8:"activate";b:1'* ]] || { echo "2FA not activated in prefs" >&3; return 1; }
}

@test "password login now yields a TOTP challenge, not the mailbox" {
  JAR="$BATS_FILE_TMPDIR/chal"
  local page
  page="$(tfa_challenge "$JAR")"
  # the _code_2FA input itself is injected by the plugin form JS, so assert
  # the server-rendered challenge identity: pagetitle + the form script tag
  [[ "$page" == *"2-Factor Authentication"* ]]
  [[ "$page" == *"twofactor_gauthenticator_form.js"* ]]
  [[ "$page" != *"_task=logout"* ]]   # must NOT be logged in yet
}

@test "wrong TOTP code tears the session down" {
  JAR="$BATS_FILE_TMPDIR/wrong"
  local page loc
  page="$(tfa_challenge "$JAR")"
  loc="$(tfa_post_code "$JAR" "$page" 000000)"
  # a rejected code sends the client back to the login task (session killed)
  [[ "$loc" == *"_task=login"* ]] || { echo "wrong code landed on: $loc" >&3; return 1; }
}

@test "valid TOTP code completes the login" {
  JAR="$BATS_FILE_TMPDIR/good"
  tfa_login "$JAR"
  assert_authed
}

@test "disable 2FA restores the plain login" {
  JAR="$BATS_FILE_TMPDIR/disable"
  tfa_login "$JAR"
  tfa_save 0
  local prefs
  prefs="$(tfa_prefs)"
  [[ "$prefs" != *"$TFA_SECRET"* ]] || { echo "secret still present after disable" >&3; return 1; }
  [[ "$prefs" == *"twofactor_gauthenticator\";a:0:{}"* ]] || { echo "prefs array not emptied: $prefs" >&3; return 1; }
  # plain login must work without any code again (the fixture image ships
  # force_enrollment, so it lands on the enrollment settings page - that is
  # the authenticated UI, just not the mailbox)
  JAR="$BATS_FILE_TMPDIR/plain"
  login "$IMAP_USER" "$IMAP_PASS"
}
