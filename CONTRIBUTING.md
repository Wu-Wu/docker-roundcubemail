# Contributing

Thanks for taking the time! For anything that might need design discussion
first (new plugins, behavior changes), please open an issue before sending a
PR.

## Development setup

- Docker (with buildx) and `make`; for the end-to-end suite additionally
  `bats` and `oathtool` (`brew install bats-core oathtool`).
- Local build: `docker build .` works; `make build REGISTRY=… REPOSITORY=…`
  builds one local image for the host architecture (the default
  `REGISTRY`/`REPOSITORY` are the maintainer's private registry — override
  them). Multi-arch builds and pushing are done by the CI/CD workflow.
  Always pass `APP_VERSION` through the Makefile — a bare build without it
  resolves the *latest* upstream Roundcube and is not what the tests expect.

## Testing

Everything is driven from the `tests/` stack:

| Target | What it covers | Run it when you touched |
| --- | --- | --- |
| `make test` | smoke: boots with the shipping `plugins.json`, HTTP up, version matches, plugins wired, error log clean | anything that ends up inside the image |
| `make test-matrix` | every bundled plugin boots alone (one container per plugin) | `rootfs/app/plugins.json`, plugin install/enable logic, Dockerfile |
| `make test-integration` | bats end-to-end against a dovecot fixture: authorized crawl + full TOTP 2FA login flow | login/2FA/settings behavior, or the tests themselves |
| `make test-all` | all of the above against one build | before requesting review of any image change |

CI mirrors this: the smoke suite gates every pull request; the matrix and the
bats suites run on `main` pushes and nightly.

## Conventions

- English everywhere: commits, code comments, docs, PR bodies.
- Work on a branch and open a PR against `main`; no direct pushes.
- Keep the change scoped to what the PR says it does.
- No real secrets, tokens or credentials anywhere. The integration fixtures
  use fixture-local values (`test`/`testpass`, a fixed TOTP seed) that are
  documented as such in `tests/README.md` — do not reuse them for anything
  real.
- Image releases are tag-driven (`<roundcube-version>-re<N>`), see the CI/CD
  section of the README; do not push images by hand.

## Known gotchas

- The test stand (`tests/fixtures/compose.test.yml`) runs the *pre-built*
  image — run `make test-img` first; the Makefile targets do it for you.
- Bind-mounted volumes carry numeric uid/gid 911 (linuxserver `abc`); CI
  cleans them with a root container before checkout — if you reproduce a CI
  failure locally, clean with the same care.
- The bats suites tear the stand down with volumes after each file; the 2FA
  suite flips per-user state and relies on that isolation.
- Smoke asserts the final *visible* HTTP state (login page markers), not file
  existence — PHP opcache makes file-based checks racy.
