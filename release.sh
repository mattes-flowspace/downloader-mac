#!/bin/zsh
# Publishes a GitHub release that the app's built-in updater picks up.
#
#   zsh release.sh 1.1.0 "What changed"
#
# Bumps VERSION, commits, tags, builds, zips and uploads Downloader.zip.
set -e
cd "$(dirname "$0")"

NEW=$1
NOTES=${2:-"Downloader $1"}
[[ -z "$NEW" ]] && { echo "usage: zsh release.sh <version> [notes]"; exit 1; }
[[ -n "$(git status --porcelain)" ]] && { echo "Commit or stash your changes first."; exit 1; }

echo "$NEW" > VERSION
git add VERSION
git commit -m "Release $NEW"
git tag "v$NEW"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
zsh build.sh "$STAGE"
ditto -c -k --keepParent "$STAGE/Downloader.app" "$STAGE/Downloader.zip"

git push origin HEAD "v$NEW"
gh release create "v$NEW" "$STAGE/Downloader.zip" --title "Downloader $NEW" --notes "$NOTES"

# Install the same build locally
zsh build.sh
echo "Released v$NEW"
