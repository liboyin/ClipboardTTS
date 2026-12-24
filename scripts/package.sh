#!/usr/bin/env bash
# Builds the app from an empty directory, archives it, and checks the app inside that archive.
# An archive exists only after every check has passed: the version is project.yml's, the commit is the
# checkout's, the program holds no coverage instrumentation, and the signature is valid.
# scripts/verify-package.py verifies this.
set -euo pipefail
CDPATH= cd -- "$(dirname -- "$0")/.."

fail() {
  echo "error: $*" >&2
  exit 1
}

# This comes before anything that can fail: nothing of an earlier build can end up in this one,
# and a failed run leaves no archive of an earlier one.
OUTPUT="$(pwd)/build/package"
rm -rf "$OUTPUT"

VERSION="$(sed -n 's/^ *CFBundleShortVersionString: "\([^"]*\)" *$/\1/p' project.yml)"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]] || fail "project.yml must set CFBundleShortVersionString to one version"

xcodegen generate

# The About panel shows this commit. It is read after the generation, which can itself change a tracked file. A
# copy of the sources outside their own Git checkout has no commit, and the app then says that it names none.
#
# Git variables of a caller, such as a hook, could name another repository or index. No setting of the user, such as
# status.showUntrackedFiles or a global ignore file, may hide a file under Sources either: the build takes them all.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
COMMIT=""
if git ls-files --error-unmatch project.yml >/dev/null 2>&1; then
  COMMIT="$(git rev-parse --short=12 HEAD)"
  CHANGES="$(git status --porcelain --untracked-files=all && git ls-files --others --exclude=.DS_Store -- Sources)"
  [ -z "$CHANGES" ] || COMMIT="$COMMIT-modified"
fi

xcodebuild \
  -project ClipboardTTSApp.xcodeproj \
  -scheme ClipboardTTSApp \
  -configuration Release \
  -derivedDataPath "$OUTPUT" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=YES \
  CODE_SIGNING_ALLOWED=YES \
  CLIPBOARDTTS_COMMIT="$COMMIT" \
  build

APP="$OUTPUT/Build/Products/Release/ClipboardTTS.app"
ARCHIVE="$OUTPUT/ClipboardTTS.zip"
ditto -c -k --norsrc --noextattr --keepParent "$APP" "$OUTPUT/unchecked.zip"

# The checks read the app that a user will unpack, not the one in the build directory.
ditto -x -k "$OUTPUT/unchecked.zip" "$OUTPUT/unpacked"
UNPACKED="$OUTPUT/unpacked/ClipboardTTS.app"
BUILT_VERSION="$(plutil -extract CFBundleShortVersionString raw "$UNPACKED/Contents/Info.plist")" \
  || fail "the built app states no version"
[ "$BUILT_VERSION" = "$VERSION" ] || fail "the built app says version $BUILT_VERSION, and project.yml says $VERSION"
BUILT_COMMIT="$(plutil -extract ClipboardTTSCommit raw "$UNPACKED/Contents/Info.plist")" \
  || fail "the built app has no place for its commit"
[ "$BUILT_COMMIT" = "$COMMIT" ] || fail "the built app names commit '$BUILT_COMMIT', and the checkout is at '$COMMIT'"
LOAD_COMMANDS="$(otool -l "$UNPACKED/Contents/MacOS/ClipboardTTS")" || fail "the built program cannot be read"
if grep -qiE '__llvm_(cov|prf)' <<< "$LOAD_COMMANDS"; then
  fail "the built program holds coverage instrumentation, which belongs only in a test build"
fi
codesign --verify --strict --deep "$UNPACKED" || fail "the signature of the built app is not valid"
rm -rf "$OUTPUT/unpacked"
mv "$OUTPUT/unchecked.zip" "$ARCHIVE"

cat <<EOT

Built and checked: ClipboardTTS $VERSION
Commit:  ${COMMIT:-none, because this is not a Git checkout of the project}
App:     $APP
Archive: $ARCHIVE

--- Share the following with users ---

ClipboardTTS first-run instructions:

1. Move ClipboardTTS.app to /Applications.
2. In Terminal, run:
     xattr -dr com.apple.quarantine /Applications/ClipboardTTS.app
3. Launch ClipboardTTS from /Applications. Look for its icon in the menu bar
   (the app has no Dock icon).

Step 2 is required because the app is ad-hoc signed, not notarized by Apple;
without it, Gatekeeper will refuse to open it.
EOT
