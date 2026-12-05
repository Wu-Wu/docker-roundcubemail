<!-- Describe what the PR does, English, completed work only. Link related
     issues. -->

## Test evidence

- [ ] image change: `make test-all` passes locally (or list the run targets
      and why the rest is untouched)
- [ ] touched `rootfs/app/plugins.json`, plugin logic or Dockerfile:
      `make test-matrix` included
- [ ] touched login/2FA/settings behavior or `tests/`: `make test-integration`
      included

## Hygiene

- [ ] comments, docs and commit messages are English
- [ ] no secrets, tokens or real credentials (fixture values are
      fixture-local, see `tests/README.md`)
- [ ] README / `tests/README.md` updated when they now describe something
      else
