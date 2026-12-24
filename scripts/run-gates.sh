#! /bin/bash
# The gates: CI, the main agent and the review procedure run this script and nothing else.
set -euo pipefail
CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
.agents/tools/sync.py --check
.agents/tools/check_docs.py
scripts/verify-coverage-gate.py
scripts/verify-package.py
# The toolchain, for the completion record. A missing tool stops the script here.
sw_vers -productVersion
xcodebuild -version
swiftlint version
xcodegen --version
xcodegen generate
# The app builds alone, with complete strict concurrency and SwiftLint, and without signing. A source warning
# fails it. A file that failed is compiled again in the next run, so an incremental build hides no warning.
xcodebuild -quiet \
  -project ClipboardTTSApp.xcodeproj \
  -scheme ClipboardTTSApp \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath build/debug \
  CODE_SIGNING_ALLOWED=NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
  build
scripts/check-coverage.sh
