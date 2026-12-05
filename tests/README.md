# tests/

Two bash suites (only dependency: docker) plus bats for the authorized crawl:

    tests/smoke.sh     health of a build: HTTP, version, plugin wiring, clean log
    tests/matrix.sh    per-plugin init matrix (each bundled plugin boots alone)
    tests/bats/        authorized crawl, TOTP 2FA flow and the volume
                       upgrade path (image-refresh plugin sync, plugins
                       list migration) over a dovecot stand
                       (brew: bats-core, oathtool)

Run everything against a local build:

    make test-all                    # build once, smoke + matrix + crawl
    SMOKE_IMAGE=ghcr.io/wu-wu/roundcubemail:latest tests/smoke.sh   # any image

Manual stand (same one bats 20_crawl.bats uses):

    docker compose -f tests/fixtures/compose.test.yml up -d --build
    # webmail http://127.0.0.1:8123, IMAP user test / password testpass
    docker compose -f tests/fixtures/compose.test.yml down -v

Conventions:

- smoke and matrix answer opposite questions about the same plugin: smoke
  checks the shipping plugins.json (disabled stays off), matrix boots each
  bundled plugin alone (it must init clean when enabled). A plugin PASSing
  both is expected, not a contradiction.
- CI shape: smoke on every PR (one boot, ~40s), matrix on schedule/release
  (35 boots, ~8min, localizes init failures to one plugin).
- IMAP credentials in fixtures/ are stand-local, never secrets.
- matrix.sh keeps .extra plugins out (they need GitHub network per boot; they
  are covered by smoke.sh and 20_crawl.bats which boot once).
- dovecot fixture is plaintext on the docker network only, one mailbox,
  one seeded message (List-Unsubscribe header drives the unsubscribe assert).
