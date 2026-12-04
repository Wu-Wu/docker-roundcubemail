#!/usr/bin/env bash
# rc-stage.sh - clone a live roundcubemail install into a staging instance on
# the same host: volume tree + database copy + grants, with an exact teardown.
#
#   MYSQL_ROOT_PASSWORD=*** RC_CREDENTIALS='***' \
#     ./contrib/rc-stage.sh --db-container mariadb \
#         --from /opt/roundcubemail --to /opt/roundcube-stage
#
#   # rollback (drops ONLY the staging entities):
#   ... ./contrib/rc-stage.sh --teardown --db-container mariadb --to /opt/roundcube-stage
#
# Run as root: `cp -a` must preserve the numeric uid/gid of the volume tree
# (the linuxserver image maps 911 -> abc inside every container; copying as a
# regular user hands the files to that user and the app cannot read them).
#
# env (required):
#   MYSQL_ROOT_PASSWORD  - mariadb root password (inside --db-container)
#   RC_CREDENTIALS       - 'login:password' for the staging DB user
#                          (split at the FIRST colon; the password may contain ':')
# env (optional):
#   RC_SRC_DB   - production database name   (default: roundcubemail)
#   RC_STAGE_DB - staging database name      (default: roundcubemail_stage)

set -euo pipefail

SRC_DB="${RC_SRC_DB:-roundcubemail}"
STAGE_DB="${RC_STAGE_DB:-roundcubemail_stage}"
DB_CTR="mariadb"
FROM=""
TO=""
MODE="setup"

die() { echo "!!! $*" >&2; exit 1; }

usage() {
    cat <<'EOF'
rc-stage.sh - clone a live roundcubemail install into a staging instance on
the same host: volume tree + database copy + grants, with an exact teardown.

  MYSQL_ROOT_PASSWORD=*** RC_CREDENTIALS='***' \
    ./contrib/rc-stage.sh --db-container mariadb \
        --from /opt/roundcubemail --to /opt/roundcube-stage

  # rollback (drops ONLY the staging entities):
  MYSQL_ROOT_PASSWORD=xxx RC_CREDENTIALS='roundcubemail_stage:pass' \
    ./contrib/rc-stage.sh --teardown --db-container mariadb --to /opt/roundcube-stage

env (required):
  MYSQL_ROOT_PASSWORD  - mariadb root password (inside --db-container)
  RC_CREDENTIALS       - 'login:password' for the staging DB user
                         (split at the FIRST colon; the password may contain ':')
env (optional):
  RC_SRC_DB   - production database name   (default: roundcubemail)
  RC_STAGE_DB - staging database name      (default: roundcubemail_stage)
options:
  --db-container NAME  container running mariadb (default: mariadb)
  --from DIR           production volume dir (subdirectories config/ and data/)
  --to DIR             staging dir (default: <parent(--from)>/roundcube-stage)
  --teardown, -x       drop the staging instance: database, user, directory

Run as root so that `cp -a` preserves the numeric uid/gid of the volumes.
EOF
    exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --db-container) DB_CTR="${2:?--db-container <name>}"; shift 2 ;;
        --from)         FROM="${2:?--from <dir>}"; shift 2 ;;
        --to)           TO="${2:?--to <dir>}"; shift 2 ;;
        --teardown|-x)  MODE="teardown"; shift ;;
        -h|--help)      usage 0 ;;
        *)              echo "unknown argument: $1" >&2; usage 1 ;;
    esac
done

[[ -n "${MYSQL_ROOT_PASSWORD:-}" ]] || die "MYSQL_ROOT_PASSWORD is not set"
[[ -n "${RC_CREDENTIALS:-}"      ]] || die "RC_CREDENTIALS is not set ('login:password')"
[[ "$RC_CREDENTIALS" == *:*      ]] || die "RC_CREDENTIALS must look like 'login:password'"

STAGE_DB_USER="${RC_CREDENTIALS%%:*}"
STAGE_DB_PASS="${RC_CREDENTIALS#*:}"
[[ -n "$STAGE_DB_USER" && -n "$STAGE_DB_PASS" ]] || die "empty login or password in RC_CREDENTIALS"

[[ -n "$TO" ]] || { [[ -n "$FROM" ]] || die "need --from (or --to)"; TO="$(dirname "$FROM")/roundcube-stage"; }
[[ "$MODE" != setup || -n "$FROM" ]] || die "setup requires --from"
[[ "$FROM" != "$TO" ]] || die "--from and --to are the same"

[[ "$(docker inspect -f '{{.State.Running}}' "$DB_CTR" 2>/dev/null)" == "true" ]] \
    || die "DB container '$DB_CTR' is not running or not found"

# mariadb images differ in client names (mariadb|mysql, mariadb-dump|mysqldump)
CLI=$(docker exec "$DB_CTR" sh -c 'command -v mariadb || command -v mysql' | tr -d '\r') || true
DMP=$(docker exec "$DB_CTR" sh -c 'command -v mariadb-dump || command -v mysqldump' | tr -d '\r') || true
[[ -n "$CLI" && -n "$DMP" ]] || die "no mariadb/mysql and dump clients found in container '$DB_CTR'"

# Credentials via a defaults-file placed inside the DB container (mode 600,
# removed on exit). mariadb's own client does NOT honour MYSQL_PWD (that is a
# mysql-client trait), and the file keeps the password out of argv, invisible
# to `ps`, for both client families.
CNF_IN=/tmp/.rc-stage.$$.cnf
CRED_FILE="$(mktemp -t rc-stage-cnf.XXXXXX)"
cleanup() { rm -f "$CRED_FILE"; docker exec "$DB_CTR" rm -f "$CNF_IN" 2>/dev/null || true; }
trap cleanup EXIT
printf '[client]\nuser=root\npassword="%s"\nsocket="%s"\n' \
    "$MYSQL_ROOT_PASSWORD" "${RC_MARIADB_SOCKET:-/var/run/mysqld/mysqld.sock}" > "$CRED_FILE"
chmod 600 "$CRED_FILE"
docker exec -i "$DB_CTR" sh -c "cat > '$CNF_IN' && chmod 600 '$CNF_IN'" < "$CRED_FILE"

db()  { docker exec -i "$DB_CTR" "$CLI" \
            --defaults-extra-file="$CNF_IN" --default-character-set=utf8mb4 "$@"; }
# NOTE: --defaults-* options must come FIRST, before any other client option.
dump(){ docker exec -i "$DB_CTR" "$DMP" \
            --defaults-extra-file="$CNF_IN" --single-transaction --default-character-set=utf8mb4 "$@"; }

# mysql escaping for embedding into single-quoted SQL literals
sq() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e "s/'/''/g"; }

case "$MODE" in

setup)
    [[ -d "$FROM/config" && -d "$FROM/data" ]] \
        || die "expected config/ and data/ subdirectories missing in '$FROM'"
    [[ -e "$TO" ]] && die "directory '$TO' already exists (to recreate: --teardown)"

    [[ -z "$(db -N -e "SHOW DATABASES LIKE '$(sq "$STAGE_DB")'")" ]] \
        || die "database '$STAGE_DB' already exists (to recreate: --teardown)"
    [[ -z "$(db -N -e "SELECT user FROM mysql.user WHERE user='$(sq "$STAGE_DB_USER")'")" ]] \
        || die "user '$STAGE_DB_USER' already exists"

    echo "*** copying volumes: $FROM -> $TO"
    cp -a "$FROM" "$TO"

    echo "*** creating database '$STAGE_DB' and user '$STAGE_DB_USER'"
    db <<SQL
CREATE DATABASE \`$(sq "$STAGE_DB")\` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE USER '$(sq "$STAGE_DB_USER")'@'%' IDENTIFIED BY '$(sq "$STAGE_DB_PASS")';
GRANT SELECT, INSERT, UPDATE, DELETE,
      CREATE, ALTER, DROP, INDEX, LOCK TABLES
  ON \`$(sq "$STAGE_DB")\`.* TO '$(sq "$STAGE_DB_USER")'@'%';
FLUSH PRIVILEGES;
SQL

    echo "*** dumping '$SRC_DB' -> '$STAGE_DB'"
    dump "$SRC_DB" | db "$STAGE_DB"

    echo "done: volumes in $TO; point the staging container at:"
    echo "  ROUNDCUBEMAIL_DB_URL=mysql://$STAGE_DB_USER:<password>@$DB_CTR/$STAGE_DB"
    echo "and mount $TO/config:/config, $TO/data:/data"
    ;;

teardown)
    [[ "$TO" != "/" && "$TO" != "$FROM" ]] || die "suspicious --to: '$TO'"
    # Normalize via cd+pwd -P: resolves '..', '.' and symlinks into a physical
    # path. Missing dir - nothing to delete, but the guard still runs on parent.
    if [[ -d "$TO" ]]; then
        TO_N="$(cd "$TO" && pwd -P)"
    elif [[ -d "$(dirname "$TO")" ]]; then
        TO_N="$(cd "$(dirname "$TO")" && pwd -P)/$(basename "$TO")"
    else
        TO_N=""
    fi
    [[ -n "$TO_N" && "$TO_N" != "/" ]] || die "--to normalizes to the filesystem root or a nonexistent parent: '$TO'"
    # at least two path components ('/tmp', '/var', '/opt' and the like stay safe)
    [[ "${TO_N#/}" == */* ]] || die "--to normalizes too close to the filesystem root: '$TO_N'"
    # system trees - forbidden regardless of depth
    case "$TO_N" in
        /usr*|/etc*|/lib*|/bin*|/sbin*|/boot*|/dev*|/proc*|/sys*|/root*|/tmp*|/private*|/var|/opt|/home|/Users|/System*|/Library*|/Applications*)
            die "--to points at a system path: '$TO_N'" ;;
    esac
    if [[ -n "$FROM" ]]; then
        [[ "$TO_N" != "$(cd "$FROM" && pwd -P)" ]] || die "--to normalizes to the same path as --from"
    fi

    echo "*** dropping database '$STAGE_DB' and user '$STAGE_DB_USER'"
    db <<SQL
DROP DATABASE IF EXISTS \`$(sq "$STAGE_DB")\`;
DROP USER IF EXISTS '$(sq "$STAGE_DB_USER")'@'%';
FLUSH PRIVILEGES;
SQL

    if [[ -d "$TO_N" ]]; then
        echo "*** removing directory $TO_N"
        rm -rf -- "$TO_N"
    else
        echo "--- no directory $TO, skipping"
    fi
    echo "staging torn down"
    ;;

esac
