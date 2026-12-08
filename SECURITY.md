# Security Policy

## Reporting a vulnerability

Please use [GitHub private vulnerability
reporting](https://github.com/Wu-Wu/docker-roundcubemail/security/advisories/new)
— do not open a public issue. Single-maintainer project: expect a personal
best-effort response within a few days, no SLA.

## Scope

In scope:

- the image build pipeline (Dockerfile, CI workflows, publishing)
- the bundled extra plugins and their enablement logic
  (`twofactor_gauthenticator`, `roundcube-easy-unsubscribe`)
- the image's configuration generation (`/config/roundcubemail/*` scripts)

Out of scope (report upstream instead):

- Roundcube Webmail core — see the [Roundcube security
  page](https://roundcube.net/security/), don't route it through this repo
  except to ask for a quicker re-release
- IMAP/SMTP servers, PHP, Alpine or the linuxserver baseimage — respective
  upstreams

## Supported versions

| Version | Supported |
| --- | --- |
| latest `-re` of the current line (now `1.6.22-re5`, `latest`) | ✅ |
| older tags (`1.6.21-re2`, `1.6.16-re5`, …) | ❌ as-is, never patched |

Upstream Roundcube fixes land as a new `<roundcube-version>`; image- or
plugin-level fixes land as a `-re<N>` bump of the current line.

## Deployment notes with security impact

- 2FA enrollment is forced at first login, but TOTP secrets live in
  Roundcube user prefs **in plain text at rest** unless you enable the
  plugin's own at-rest encryption — treat database dumps and backups as
  secret material (this also applies to staging clones).
- The web UI speaks plain HTTP on port 80 by design; TLS belongs to the
  reverse proxy in front of it.
