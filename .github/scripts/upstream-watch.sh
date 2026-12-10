#!/usr/bin/env bash
# upstream-watch: weekly check whether upstream (roundcubemail) released a
# version newer than the one pinned in the Dockerfile (ARG APP_VERSION).
#
# Any uncovered newer stable release opens ONE English issue (dedup by exact
# title, skipped once this repository already has a <version>-re* tag): the
# version table, the upstream changelog (release notes) under
# <details>/<summary>, and for a new release line (X.Y bump) an explicit
# migration-audit warning. Issues only — image releases are cut by hand through tags and the
# candidate/promotion cycle, so this workflow deliberately never opens PRs
# and plain GITHUB_TOKEN (issues: write) is all it needs.
#
# Environment: GITHUB_TOKEN, GITHUB_REPOSITORY (owner/name),
# DRY_RUN=1 (plan to the log only), DOCKERFILE (path of the pinned Dockerfile).
set -euo pipefail
: "${GITHUB_TOKEN:?missing env: GITHUB_TOKEN}"
: "${GITHUB_REPOSITORY:?missing env: GITHUB_REPOSITORY (owner/name)}"

API="${GITHUB_API_URL:-https://api.github.com}"
REPO="$GITHUB_REPOSITORY"
DRY_RUN="${DRY_RUN:-0}"
DOCKERFILE="${DOCKERFILE:-Dockerfile}"

log() { printf '%s\n' "$*"; }

# api <path> [extra curl args…] — authenticated call to the GitHub API
api() {
  local path=$1; shift
  curl -sS -H "Authorization: Bearer $GITHUB_TOKEN" \
    -H 'Accept: application/vnd.github+json' "$API$path" "$@"
}

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
api "/repos/$REPO/tags?per_page=100" | jq -r '.[].name' > "$TMP/tags"

pinned=$(sed -nE 's/^ARG APP_VERSION="?([0-9A-Za-z._-]+)"?.*/\1/p' "$DOCKERFILE")
upstream=$(sed -nE 's/^ARG SOURCE_REPO="?([A-Za-z0-9._/-]+)"?.*/\1/p' "$DOCKERFILE")
[ -n "$pinned" ]   || { log "::error::$DOCKERFILE: no ARG APP_VERSION default found"; exit 1; }
[ -n "$upstream" ] || { log "::error::$DOCKERFILE: no ARG SOURCE_REPO default found"; exit 1; }
log "pinned: $pinned   upstream: $upstream"

# stable releases only (prereleases — roundcube betas/rcs — never apply)
api "/repos/$upstream/releases?per_page=50" \
  | jq -c '[.[] | select(.prerelease == false)]' > "$TMP/releases.json"

# Collect every stable release strictly newer than pinned. GitHub orders
# releases by creation date and upstream maintains two lines at once, so
# older-versioned entries sit between newer ones (1.7.7, 1.6.22, 1.7.6, …) —
# scan the whole page, then order by version descending (covers gaps when the
# watcher missed a week).
version_gt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}
: > "$TMP/missing"
while read -r r; do
  ver=$(printf '%s' "$r" | jq -r .tag_name | sed 's/^v//')
  version_gt "$ver" "$pinned" || continue
  # already built by us? a tag <ver>-re* (stable or candidate) means covered
  if grep -q "^${ver}-re" "$TMP/tags"; then
    log "$ver: covered by an existing $REPO tag — skipping"
    continue
  fi
  # ndjson is tab-free (jq escapes control chars), so a tab is a safe field sep
  printf '%s\t%s\n' "$ver" "$r" >> "$TMP/missing"
done < <(jq -c '.[]' "$TMP/releases.json")

missing=()
while IFS=$'\t' read -r _ json; do
  missing+=("$json")
done < <(sort -rV "$TMP/missing")

if [ "${#missing[@]}" -eq 0 ]; then
  log "up to date: no stable release newer than $pinned needs an issue"
  exit 0
fi

newest_json=${missing[0]}
newest=$(printf '%s' "$newest_json" | jq -r .tag_name | sed 's/^v//')

# For roundcube the release line is X.Y: a line change (1.6 -> 1.7) needs a
# migration audit before any candidate is built (webroot, config, plugin
# audit — see that cycle); a patch bump (1.7.7 -> 1.7.8) does not.
newest_line=${newest%.*}
pinned_line=${pinned%.*}
tier="patch"
[ "$newest_line" != "$pinned_line" ] && \
  [ "$(printf '%s\n%s\n' "$newest_line" "$pinned_line" | sort -V | tail -n1)" = "$newest_line" ] && \
  tier="major"
title="upstream release available: roundcubemail $newest (currently $pinned)"

dup=$(api "/repos/$REPO/issues?state=all&per_page=100" \
      | jq -r --arg t "$title" '[.[] | select(.title == $t)][0].number // empty')
if [ -n "$dup" ]; then
  log "issue #$dup for $newest already exists — skipping"
  exit 0
fi

# body: summary table, then per-release changelog blocks (newest first).
# Blank lines around <details> content are mandatory for the renderer.
body="Upstream [$upstream](https://github.com/$upstream) released \`$newest\`; the image is pinned to \`$pinned\` (\`ARG APP_VERSION\` in the Dockerfile).

## New upstream releases since \`$pinned\`

| version | released | release notes |
|---|---|---|"
for r in "${missing[@]}"; do
  ver=$(printf '%s' "$r" | jq -r .tag_name | sed 's/^v//')
  url=$(printf '%s' "$r" | jq -r .html_url)
  day=$(printf '%s' "$r" | jq -r .published_at | cut -d'T' -f1)
  body+=$'\n'"| \`$ver\` | $day | [release]($url) |"
done
for r in "${missing[@]}"; do
  ver=$(printf '%s' "$r" | jq -r .tag_name | sed 's/^v//')
  notes=$(printf '%s' "$r" | jq -r .body | tr -d '\r')
  # every newline here must be a real newline: <details> blocks need blank
  # lines around their content, literal \n would break the renderer
  body+=$'\n\n<details>\n<summary>Upstream changelog ('"$ver"')'$'</summary>\n\n'"$notes"$'\n\n</details>'
done
if [ "$tier" = major ]; then
  body+=$'\n\n'"## New upstream release line: migration audit required

\`$newest\` starts a new upstream release line. Before cutting a candidate, audit the
delta the same way as the 1.6 -> 1.7 cycle: webroot/entry-point contract,
generated config keys vs upstream defaults, bundled plugin surface, release
signature key, PHP requirements, and a full smoke+bats run on a local build."
fi
body+=$'\n\n'"When ready: cut \`$newest-re1-rc1\` and run the usual candidate/promotion cycle."

log "would file issue: $title (tier: $tier, releases: ${#missing[@]})"
if [ "$DRY_RUN" = 1 ]; then
  printf '%s\n' "---8<--- body ---8<---"; printf '%s\n' "$body"
  exit 0
fi

resp=$(api "/repos/$REPO/issues" -o "$TMP/resp" -w '%{http_code}' -X POST \
  -d "$(jq -n --arg t "$title" --arg b "$body" \
        '{title: $t, body: $b, labels: ["enhancement"]}')" )
if [ "$resp" != 201 ]; then
  log "::error=could not create the issue (HTTP $resp):"; cat "$TMP/resp"; exit 1
fi
log "issue created: $(jq -r .html_url "$TMP/resp")"
