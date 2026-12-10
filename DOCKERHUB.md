<!-- Paste the contents of this file (below this comment) as the "Full description"
     of https://hub.docker.com/r/wuwux/roundcubemail — it is maintained by hand,
     not rendered from README. Keep it in sync with release PRs. -->

Roundcube Webmail on linuxserver alpine-nginx (PHP 8.5, s6-overlay). Multi-arch amd64/arm64, GPG-verified upstream releases, image config via env vars.

## About

[Roundcube](https://roundcube.net) webmail packaged as a hardened, multi-architecture Docker image:

- Base: [linuxserver/baseimage-alpine-nginx](https://github.com/linuxserver/docker-baseimage-alpine-nginx) — Alpine 3.24, nginx, PHP 8.5-fpm, s6-overlay
- The Roundcube release tarball is **GPG-verified** against the official release key at build time
- `linux/amd64` and `linux/arm64`, built on native runners; smoke-tested (required PHP modules, app layout) before publishing
- Built-in PHP extras: imagick, redis, ldap, zip, gd, exif, intl, dom, and pdo drivers for MySQL/PostgreSQL/SQLite
- Downloaded and enabled on first start: `twofactor_gauthenticator` (TOTP 2FA — enrollment is forced, so every account sets it up at first login) and `roundcube-easy-unsubscribe` (Neoboffin)
- All upstream core plugins ship in the image; `enigma`, `database_attachments`, `redundant_attachments`, `persistent_login` and `account_details` are disabled by default (the latter two upstream repos are archived)

## Tags

`<roundcube-version>-re<N>` (e.g. `1.7.7-re1`) plus `latest`. The `-re<N>` suffix is an image revision: bumping it rebuilds the same Roundcube version with refreshed base packages or image fixes.

Mirror: [`ghcr.io/wu-wu/roundcubemail`](https://github.com/wu-wu/docker-roundcubemail/pkgs/container/roundcubemail) — same digests.

## Quick start

```yaml
services:
  roundcube:
    image: wuwux/roundcubemail:latest
    env_file: ./roundcube.env
    volumes:
      - ./x/config:/config
      - ./x/data:/data
    ports:
      - "127.0.0.1:8081:80"
    restart: unless-stopped
```

Minimal `roundcube.env`:

```
ROUNDCUBEMAIL_IMAP_URL=tls://imap.example.com:143
ROUNDCUBEMAIL_SMTP_URL=tls://smtp.example.com:587
```

The web UI listens on port 80 inside the container; terminate TLS with a reverse proxy in front.

## Environment variables

| Variable | Default | Description |
| --- | --- | --- |
| `ROUNDCUBEMAIL_DB_URL` | `sqlite` | Roundcube `db_dsnw`. The special value `sqlite` maps to `/data/db/roundcubemail.db`; any other value is used verbatim as a DSN (`mysql://…`, `postgres://…`, …). |
| `ROUNDCUBEMAIL_IMAP_URL` | `tls://localhost:143` | IMAP server, e.g. `tls://imap.example.com:143` or `ssl://imap.example.com:993`. |
| `ROUNDCUBEMAIL_SMTP_URL` | `tls://localhost:587` | SMTP server; `smtp_user`/`smtp_pass` are bound to login credentials (`%u`/`%p`). |
| `ROUNDCUBEMAIL_SIEVE_URL` | `tls://localhost:4190` | ManageSieve server for sieve settings. |

The mail configuration is generated only if at least one of the three mail variables is set. Standard linuxserver variables (`PUID`, `PGID`, `TZ`) are supported.

## Volumes

| Path | Contents |
| --- | --- |
| `/config` | generated Roundcube config (`/config/roundcubemail/*.inc.php`) and logs |
| `/data` | mutable app data: `plugins/`, `skins/`, `temp/`, `db/`, `enigma/` |

## Configuration model

On first start the container generates `/config/roundcubemail/` (`secret`, `db`, `mail`, `logging`, `plugins`, `extra`, `custom` includes). **Existing files are never overwritten**: put your overrides into `custom.inc.php` and restart. The database schema is migrated automatically on start (`initdb.sh --update`).

## Plugins

Bundled plugins load from `/data/plugins`. On every upgrade (a fresh container over an existing volume) they are re-synced from the image into the volume; directories the image does not ship — extra and user-provided plugins — are left untouched. The enabled set is discovered from the volume at runtime, so a plugin a newer image dropped from the bundle stays active until you remove its directory. Plugins that an older image revision downloaded as extras and a newer one later disabled are dropped from the frozen `extra.inc.php` on upgrade (previous file kept as `extra.inc.php.orig`).

To toggle a plugin, add or remove its name in the `plugins_disabled` list in `/config/roundcubemail/plugins.inc.php` — once created, that file belongs to you and is never regenerated (an older statically-generated file is migrated once, previous kept as `plugins.inc.php.orig`). `plugins_disabled` is this image's key: Roundcube itself loads exactly `$config['plugins']`, so in `custom.inc.php` (included last) you can also disable a plugin the native way: `$config['plugins'] = array_diff($config['plugins'], ['name']);`.

Extra plugins can be refreshed from their `master` branches on a running container (files only; the runtime list follows the volume): `docker exec <container> bin/update_extra_plugins.sh`. To clone a live instance (volumes + database) into a staging copy on the same host: [`contrib/rc-stage.sh`](https://github.com/Wu-Wu/docker-roundcubemail/blob/main/contrib/rc-stage.sh).

## Quality

The image is gated by CI, not just a build: a smoke suite runs on every pull request, and a full suite on `main` — one boot per bundled plugin, an authorized crawl against a dovecot fixture, an end-to-end TOTP 2FA login flow and the volume upgrade path (image-refresh plugin sync, plugins list migration).

## Links

- GitHub: https://github.com/Wu-Wu/docker-roundcubemail
- Roundcube project: https://roundcube.net
