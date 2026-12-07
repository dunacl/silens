#!/bin/zsh
# CI: select the newest installed Xcode ≥ 26 (needed for the macOS 26 SDK and Swift 6.2), including on macos-15 runners.
set -euo pipefail
XCODE=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -E 'Xcode_(2[6-9]|[3-9][0-9])' | grep -v -i beta | sort -V | tail -1 || true)
[[ -z $XCODE ]] && XCODE=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -E 'Xcode_(2[6-9]|[3-9][0-9])' | sort -V | tail -1 || true)
if [[ -z $XCODE ]]; then
  echo "::error::No Xcode 26+ on this runner. Installed:"; ls -d /Applications/Xcode*.app; exit 1
fi
sudo xcode-select -s "$XCODE/Contents/Developer"
echo "Selected $XCODE"
xcodebuild -version
swift --version
