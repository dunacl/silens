#!/bin/zsh
# Archive → sign (hardened runtime) → DMG → notarize + staple (when configured).
#
# Environment:
#   SIGN_IDENTITY   codesign identity. Default "-" (ad-hoc, development build: runs only on this Mac without warnings).
#                   For distribution: "Developer ID Application: <Name> (<TEAM_ID>)".
#   TEAM_ID         Apple team ID (required with a Developer ID identity).
#   NOTARY_PROFILE  notarytool keychain profile (xcrun notarytool store-credentials), for local use; or, in CI:
#   NOTARY_KEY_PATH / NOTARY_KEY_ID / NOTARY_ISSUER_ID  App Store Connect API key (.p8 file path, key ID, issuer ID).
#   Without either, notarization is skipped.
#
# Output: build/release/Silens-<version>.dmg
set -euo pipefail
cd "${0:A:h}/.."

SIGN_IDENTITY=${SIGN_IDENTITY:--}
OUT=build/release
rm -rf "$OUT"
mkdir -p "$OUT"

VERSION=$(xcodebuild -project Silens.xcodeproj -scheme Silens -configuration Release -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/ MARKETING_VERSION /{print $2; exit}')
echo "→ Silens $VERSION, identity: $SIGN_IDENTITY"

SIGN_FLAGS="--options runtime"
[[ $SIGN_IDENTITY != "-" ]] && SIGN_FLAGS="$SIGN_FLAGS --timestamp"
EXTRA=()
[[ -n ${TEAM_ID:-} ]] && EXTRA+=(DEVELOPMENT_TEAM="$TEAM_ID")

echo "→ archive"
xcodebuild -project Silens.xcodeproj -scheme Silens -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$OUT/DerivedData" -archivePath "$OUT/Silens.xcarchive" \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" $EXTRA \
  archive -quiet

APP="$OUT/Silens.xcarchive/Products/Applications/Silens.app"
# Xcode drops the hardened runtime for ad-hoc ("-") signing, so (re)sign explicitly. No embedded frameworks to sign first.
echo "→ sign"
codesign --force --sign "$SIGN_IDENTITY" ${=SIGN_FLAGS} --entitlements App/Silens.entitlements "$APP"
echo "→ verify signature"
codesign --verify --strict --deep "$APP"
SIGINFO=$(codesign -dv "$APP" 2>&1)
if [[ $SIGINFO != *"runtime"* ]]; then
  echo "✗ hardened runtime flag missing" >&2; exit 1
fi
print -r -- "$SIGINFO" | grep -E 'Identifier|flags|TeamIdentifier'

echo "→ DMG"
STAGE="$OUT/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/Silens-$VERSION.dmg"
hdiutil create -quiet -volname "Silens $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
[[ $SIGN_IDENTITY != "-" ]] && codesign --sign "$SIGN_IDENTITY" --timestamp "$DMG"

NOTARY_AUTH=()
if [[ -n ${NOTARY_KEY_PATH:-} ]]; then
  NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER_ID:?}")
elif [[ -n ${NOTARY_PROFILE:-} ]]; then
  NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
fi
if (( ${#NOTARY_AUTH} )) && [[ $SIGN_IDENTITY != "-" ]]; then
  echo "→ notarize"
  xcrun notarytool submit "$DMG" $NOTARY_AUTH --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG"
else
  echo "⚠ not notarized (needs a Developer ID identity + notary credentials). Development build only."
fi
shasum -a 256 "$DMG" | tee "$DMG.sha256"

echo "✓ $DMG"
