# 40_plugins_sync.bats - upgrade path for an existing volume: a new container
# refreshes bundled plugins/skins from the image into /data, migrates the
# old image-generated static plugin list, and keeps extra/user plugins.

load 'helpers'

# an image upgrade = a fresh container over the existing volumes; a plain
# restart keeps public/index.php and skips the init path entirely
recreate_web() {
  docker compose -f "$COMPOSE_FILE" up -d --force-recreate "$WEB_SVC"
  wait_web
}

setup_file() { stand_up; }
teardown_file() { stand_down; }

@test "bundled plugin refresh drops stale files and restores removals" {
  exec_in sh -c 'touch /data/plugins/zipdownload/STALE.txt'
  exec_in sh -c 'rm -rf /data/plugins/managesieve'
  recreate_web
  run exec_in sh -c 'test ! -e /data/plugins/zipdownload/STALE.txt && test -f /data/plugins/managesieve/composer.json'
  [ "$status" -eq 0 ]
}

@test "user plugin directory survives the refresh" {
  exec_in sh -c 'mkdir -p /data/plugins/my_custom && printf %s "{\"name\":\"me/my_custom\",\"version\":\"9.9.9\"}" > /data/plugins/my_custom/composer.json'
  recreate_web
  run exec_in sh -c 'grep -q my_custom /data/plugins/my_custom/composer.json'
  [ "$status" -eq 0 ]
}

@test "static plugins.inc.php is migrated with a backup" {
  exec_in sh -c 'cat > /config/roundcubemail/plugins.inc.php' <<'EOF'
<?php
// See details in /app/www/public/config/defaults.inc.php
$config['plugins_bundled'] = [
    'zipdownload', // v1.6.22
    // 'enigma', // v1.6.22
];
$config['plugins'] = array_filter(
    array_unique(
        array_merge(
            $config['plugins'],
            $config['plugins_bundled'],
        )
    )
);
EOF
  recreate_web
  exec_in grep -q "recomputed from" /config/roundcubemail/plugins.inc.php
  exec_in test -f /config/roundcubemail/plugins.inc.php.orig
  # the migrated file must not hardcode the old list any more
  ! exec_in grep -q "'zipdownload'," /config/roundcubemail/plugins.inc.php
}

@test "generated config files evaluate without the loader context" {
  # the merge chains must not fatal when the files are included standalone
  # (manual evaluation); defaults.inc.php normally seeds plugins
  run exec_in php <<'PHP'
<?php
include "/config/roundcubemail/plugins.inc.php";
include "/config/roundcubemail/extra.inc.php";
echo "OK";
PHP
  [ "$output" = "OK" ]
}

@test "legacy extra.inc.php loses plugins the image later disabled" {
  # stock state: no legacy cleanup has happened
  exec_in sh -c 'test ! -e /config/roundcubemail/extra.inc.php.orig'
  # reproduce a volume first initialized when persistent_login/account_details
  # were image-downloaded extras, before later revisions disabled them
  exec_in php <<'PHP'
<?php
$f = "/config/roundcubemail/extra.inc.php";
$s = file_get_contents($f);
file_put_contents($f, str_replace(
    "plugins_extra'] = [",
    "plugins_extra'] = [\n    'persistent_login', // v1.0.2\n    'account_details', // v1.0.0",
    $s
));
PHP
  recreate_web
  exec_in grep -q "'persistent_login'," /config/roundcubemail/extra.inc.php.orig
  ! exec_in grep -q "persistent_login\|account_details" /config/roundcubemail/extra.inc.php
  # the merged list must not load them either
  run exec_in php <<'PHP'
<?php
$config = ["plugins" => []];
include "/config/roundcubemail/plugins.inc.php";
include "/config/roundcubemail/extra.inc.php";
echo in_array("persistent_login", $config["plugins"]) ? "YES" : "NO";
PHP
  [ "$output" = "NO" ]
}

@test "plugins_disabled list controls loading" {
  exec_in php <<'PHP'
<?php
$f = "/config/roundcubemail/plugins.inc.php";
$s = file_get_contents($f);
file_put_contents($f, str_replace(
    "plugins_disabled'] = [",
    "plugins_disabled'] = [\n    'zipdownload',",
    $s
));
PHP
  recreate_web
  run exec_in php <<'PHP'
<?php
$config = ["plugins" => []];
include "/config/roundcubemail/plugins.inc.php";
echo in_array("zipdownload", $config["plugins"]) ? "YES" : "NO";
PHP
  [ "$output" = "NO" ]
  # put the file back so later tests see the stock state
  exec_in php <<'PHP'
<?php
$f = "/config/roundcubemail/plugins.inc.php";
$s = file_get_contents($f);
file_put_contents($f, str_replace(
    "plugins_disabled'] = [\n    'zipdownload',",
    "plugins_disabled'] = [",
    $s
));
PHP
  recreate_web
}

@test "webmail still works after the volume refresh" {
  JAR="$BATS_FILE_TMPDIR/cookies"
  login "$IMAP_USER" "$IMAP_PASS"
  assert_authed
}
