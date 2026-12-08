#!/bin/sh
# Publishes Peek for Homebrew: builds and signs Peek.app (bundle.sh), zips
# it, attaches the zip to a new GitHub release v<VERSION> of this repo
# (tagged at the commit that was built), and points the tap's
# Casks/peek.rb at it.
#   PEEK_SIGN_IDENTITY=<name> [PEEK_SIGN_KEYCHAIN=<path>] scripts/release.sh
# The version comes from the VERSION file. Bump it for every release: an
# existing release is never replaced. Needs gh, logged in, and a clean tree
# that is pushed.
# Releases need an explicit, stable identity: an Apple Development
# certificate carries its owner's name and team, and an ad-hoc signature
# would make every update ask for the permissions again. If the keychain is
# locked, set PEEK_SIGN_KEYCHAIN_PASSWORD_FILE to unlock it.
set -eu
cd "$(dirname "$0")/.."

: "${PEEK_SIGN_IDENTITY:?set PEEK_SIGN_IDENTITY to the identity releases are signed with}"
[ "$PEEK_SIGN_IDENTITY" != "-" ] || { echo "Releases aren't signed ad hoc." >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first." >&2; exit 1; }
git fetch --quiet origin
COMMIT=$(git rev-parse HEAD)
[ "$COMMIT" = "$(git rev-parse '@{upstream}')" ] || { echo "Push this commit first." >&2; exit 1; }

REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
TAP_REPO="${TAP_REPO:-${REPO%%/*}/homebrew-tap}"
TAP="${TAP_REPO%%/*}/${TAP_REPO#*/homebrew-}"   # owner/homebrew-x is the tap owner/x
VERSION=$(cat VERSION)
TAG="v$VERSION"
ZIP="build/Peek-$VERSION.zip"
if gh release view "$TAG" -R "$REPO" >/dev/null 2>&1; then
    echo "Release $TAG exists already: bump VERSION." >&2
    exit 1
fi

if [ -n "${PEEK_SIGN_KEYCHAIN:-}" ] && [ -n "${PEEK_SIGN_KEYCHAIN_PASSWORD_FILE:-}" ]; then
    security unlock-keychain -p "$(cat "$PEEK_SIGN_KEYCHAIN_PASSWORD_FILE")" "$PEEK_SIGN_KEYCHAIN"
fi
PEEK_BUILD_CONFIG=release scripts/bundle.sh
# The signer (codesign shows it from -dvv on). An Apple Development
# certificate carries its owner's name and team; none means ad hoc.
AUTHORITY=$(codesign -dvv build/Peek.app 2>&1 | sed -n 's/^Authority=//p' | head -1)
case "$AUTHORITY" in
    "" | "Apple Development"*)
        echo "build/Peek.app isn't signed with a release identity (${AUTHORITY:-ad hoc}); not releasing it." >&2
        exit 1 ;;
esac
# Nothing about the Mac that built it goes out: no file paths under its
# home folder (a debug map, say) anywhere in the app.
if LC_ALL=C grep -r -a -q -F "$HOME/" build/Peek.app; then
    echo "build/Peek.app mentions this Mac's home folder; not releasing it." >&2
    exit 1
fi
rm -f "$ZIP"
# ditto keeps the code signature intact (zip may not). Nothing from this
# Mac's file metadata goes in: no extended attributes, resource forks,
# quarantine flags or ACLs.
ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent build/Peek.app "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

gh release create "$TAG" "$ZIP" -R "$REPO" --target "$COMMIT" --title "Peek $VERSION" \
    --notes "Peek $VERSION for macOS 14 or later on Apple Silicon. Install with: brew install --cask $TAP/peek"

# Update the cask in a fresh clone of the tap, committing as the account's
# GitHub noreply address.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
gh repo clone "$TAP_REPO" "$TMP/tap" -- --quiet
LOGIN=$(gh api user --jq .login)
NOREPLY="$(gh api user --jq .id)+$LOGIN@users.noreply.github.com"
CASK="$TMP/tap/Casks/peek.rb"
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"
if ! git -C "$TMP/tap" diff --quiet -- Casks/peek.rb; then
    git -C "$TMP/tap" -c user.name="$LOGIN" -c user.email="$NOREPLY" commit --quiet -m "peek $VERSION" -- Casks/peek.rb
    git -C "$TMP/tap" push --quiet
fi
echo "Released Peek $VERSION ($SHA). Update with: brew update && brew upgrade --cask peek"
