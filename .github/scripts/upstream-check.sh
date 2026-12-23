#!/usr/bin/env bash
# Reports when DrKLO/Telegram has published a newer release than this fork is based on.
#
# If the repository has Issues enabled, it opens one issue per new version. GitHub turns
# Issues off on forks by default, so otherwise the run fails on purpose: GitHub e-mails the
# owner about failed scheduled runs, and the error names the new version.
set -euo pipefail

SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}
UPSTREAM=DrKLO/Telegram

prop() { sed -n "s/^$1=//p" gradle.properties; }
CURRENT=$(prop APP_VERSION_NAME)
CURRENT_CODE=$(prop APP_VERSION_CODE)

# Upstream marks each release with a commit titled "update to X.Y.Z (build)", newest first.
RELEASES=$(gh api "repos/$UPSTREAM/commits?per_page=100" \
  --jq '.[] | select(.commit.message | test("^update to [0-9.]+ \\([0-9]+\\)")) | .sha + " " + (.commit.message | split("\n")[0])')
if [ -z "$RELEASES" ]; then
  echo "::error::No \"update to X.Y.Z (build)\" commit among the last 100 in $UPSTREAM. Its commit titles may have changed; check by hand."
  exit 1
fi

NEWER=""
while read -r sha _ _ version code; do
  code=${code//[()]/}
  [ "$code" -gt "$CURRENT_CODE" ] && NEWER+="$version $code $sha"$'\n'
done <<< "$RELEASES"
NEWER=${NEWER%$'\n'}

if [ -z "$NEWER" ]; then
  echo "Up to date with Telegram $CURRENT ($CURRENT_CODE)." | tee -a "$SUMMARY"
  exit 0
fi

read -r LATEST LATEST_CODE LATEST_SHA <<< "$NEWER"
COUNT=$(wc -l <<< "$NEWER")
TITLE="Sync upstream Telegram $LATEST"
BODY=$(
  echo "Telegram $LATEST ($LATEST_CODE) is out: https://github.com/$UPSTREAM/commit/$LATEST_SHA"
  echo
  echo "This fork is on $CURRENT ($CURRENT_CODE), $COUNT release(s) behind. Follow \"Syncing upstream\" in CONTRIBUTING.md to merge it."
)
printf '## %s\n\n%s\n' "$TITLE" "$BODY" >> "$SUMMARY"

if [ "$(gh api "repos/$GITHUB_REPOSITORY" --jq .has_issues)" = "true" ]; then
  if [ "$(gh issue list --state all --search "\"$TITLE\" in:title" --json number --jq length)" != "0" ]; then
    echo "An issue for $LATEST already exists."
  else
    gh issue create --title "$TITLE" --body "$BODY"
  fi
  exit 0
fi

echo "::error title=Telegram $LATEST is out::This fork is on $CURRENT, $COUNT release(s) behind. See \"Syncing upstream\" in CONTRIBUTING.md. (This run fails on purpose, because Issues are disabled on this repository.)"
exit 1
