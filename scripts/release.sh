#!/bin/zsh
# Cuts a release in one go, so a tag never goes out without its GitHub release and zip.
#   scripts/release.sh "summary"   builds the zip, tags HEAD (already on origin/main), publishes both
#   scripts/release.sh --check     lists version tags whose release or zip is missing
# The version comes from Support/Info.plist and the notes from its CHANGELOG.md section.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:$PATH"

check() {
    local missing=0 published
    published="$(gh release list --limit 1000 --json tagName --jq '.[].tagName')"
    for tag in $(git ls-remote --tags --refs origin 'v*' | sed 's|.*refs/tags/||' | sort -V); do
        if ! grep -qx -- "$tag" <<< "$published"; then
            echo "$tag: no release"; missing=1
        elif ! gh release view "$tag" --json assets --jq '.assets[] | select(.state == "uploaded") | .name' | grep -qx -- "NotchMan-$tag.zip"; then
            echo "$tag: no NotchMan-$tag.zip"; missing=1
        fi
    done
    [[ $missing == 0 ]] && echo "Every version tag has a release with its zip."
    return $missing
}

if [[ "${1:-}" == "--check" ]]; then check; exit; fi
SUMMARY="${1:?usage: scripts/release.sh \"summary\" | --check}"
fail() { echo "$1" >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
TAG="v$VERSION"
ZIP="build/NotchMan-$TAG.zip"
NOTES="$(awk -v v="$VERSION" 'index($0, "## [" v "]") == 1 { on = 1; next } /^## \[/ { on = 0 } on' CHANGELOG.md)"

[[ -n "${NOTES//[[:space:]]/}" ]] || fail "CHANGELOG.md has no section for $VERSION."
[[ -z "$(git status --porcelain)" ]] || fail "Commit your changes first."
git fetch -q --tags origin
git merge-base --is-ancestor HEAD origin/main || fail "HEAD isn't on origin/main yet."
if git rev-parse -q --verify "refs/tags/$TAG" > /dev/null; then
    # A tag left behind by a release that stopped halfway: finish it, but never for other code.
    [[ "$(git rev-parse "$TAG^{commit}")" == "$(git rev-parse HEAD)" ]] || fail "$TAG already exists on another commit. Bump the version."
fi

# Build before tagging: a build that fails leaves nothing behind.
scripts/package.sh
git rev-parse -q --verify "refs/tags/$TAG" > /dev/null || git tag -a "$TAG" -m "NotchMan $VERSION — $SUMMARY"
git push origin "$TAG"
gh release create "$TAG" "$ZIP" --verify-tag --title "NotchMan $TAG — $SUMMARY" --notes "$NOTES"
check
