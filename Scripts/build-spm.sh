#!/bin/bash
# Release FTPlayer as a Swift Package:
#   build FTPlayer.xcframework -> zip -> write url/checksum into Package.swift
#   -> commit Package.swift -> tag <version> -> push branch + tag -> upload zip to the GitHub Release.
# Usage: ./Scripts/build-spm.sh <version>   (e.g. 1.0.0)
# Set FTPLAYER_SPM_YES=1 to skip the confirmation before pushing.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?Usage: $0 <version>}"
REPOSITORY_URL="${FTPLAYER_SPM_REPOSITORY_URL:-https://github.com/TrucPham0502/FTPlayer}"
REMOTE="${FTPLAYER_SPM_REMOTE:-origin}"
OUTPUT_DIR="$ROOT/build/spm/$VERSION"
ZIP="$OUTPUT_DIR/FTPlayer.xcframework.zip"
cd "$ROOT"

# Check everything before the long build so a release never stops half way.
fail() { echo "error: $*" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "version must look like 1.2.3 (no 'v' prefix): $VERSION"
[[ -e "$OUTPUT_DIR" ]] && fail "output already exists: $OUTPUT_DIR. Remove it only if this version was never uploaded."
[[ -z "$(git status --porcelain)" ]] || fail "working tree is not clean; commit or stash changes first"
BRANCH="$(git symbolic-ref --short HEAD)" || fail "not on a branch"
git rev-parse -q --verify "refs/tags/$VERSION" >/dev/null && fail "tag $VERSION already exists locally"
[[ -n "$(git ls-remote --tags "$REMOTE" "refs/tags/$VERSION")" ]] && fail "tag $VERSION already exists on $REMOTE"
command -v gh >/dev/null || fail "gh (GitHub CLI) is required to upload the release"
gh auth status >/dev/null 2>&1 || fail "gh is not logged in; run: gh auth login"

mkdir -p "$OUTPUT_DIR"
"$ROOT/Scripts/build-sdk.sh" "$OUTPUT_DIR/FTPlayer.xcframework"
(cd "$OUTPUT_DIR" && ditto -c -k --sequesterRsrc --keepParent FTPlayer.xcframework FTPlayer.xcframework.zip)
CHECKSUM="$(swift package compute-checksum "$ZIP")"
URL="$REPOSITORY_URL/releases/download/$VERSION/FTPlayer.xcframework.zip"
python3 - "$ROOT/Package.swift" "$URL" "$CHECKSUM" <<'EOF'
import re, sys
path, url, checksum = sys.argv[1:]
text = open(path).read()
text, urls = re.subn(r'url: "[^"]*"', f'url: "{url}"', text)
text, sums = re.subn(r'checksum: "[^"]*"', f'checksum: "{checksum}"', text)
if urls != 1 or sums != 1:
    sys.exit("Package.swift must contain exactly one binaryTarget url and checksum")
open(path, "w").write(text)
EOF
echo "Built SPM zip: $ZIP"
echo "Checksum: $CHECKSUM"

git add Package.swift
git commit -m "Release FTPlayer $VERSION"
git tag "$VERSION"
echo "Committed Package.swift and tagged $VERSION locally."

if [[ "${FTPLAYER_SPM_YES:-}" != "1" ]]; then
  read -r -p "Push $BRANCH and tag $VERSION to $REMOTE and upload the zip to GitHub Release $VERSION? [y/N] " ANSWER
  if [[ "$ANSWER" != "y" && "$ANSWER" != "Y" ]]; then
    echo "Stopped before publishing. To publish later:"
    echo "  git push $REMOTE $BRANCH $VERSION"
    echo "  gh release create $VERSION \"$ZIP\" --title \"FTPlayer $VERSION\""
    echo "To undo instead: git tag -d $VERSION && git reset --hard HEAD~1 && rm -rf \"$OUTPUT_DIR\""
    exit 0
  fi
fi
git push "$REMOTE" "$BRANCH" "$VERSION"
gh release create "$VERSION" "$ZIP" --repo "${REPOSITORY_URL#https://github.com/}" --title "FTPlayer $VERSION" --notes "FTPlayer $VERSION"
echo "Released FTPlayer $VERSION: $URL"
