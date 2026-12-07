#!/usr/bin/env bash
# Builds an unsigned Fikel.ipa for sideloading (Sideloadly / AltStore re-sign it with a free Apple ID).
# Usage: ios-app/scripts/build-ipa.sh [--carplay]
set -euo pipefail

cd "$(dirname "$0")/.."
EXTRA=()
if [[ "${1:-}" == "--carplay" ]]; then
  EXTRA=(FIKEL_CARPLAY_CONDITION=ENABLE_CARPLAY CODE_SIGN_ENTITLEMENTS=Fikel/Resources/CarPlay.entitlements)
fi

command -v xcodegen >/dev/null || { echo "Install XcodeGen: brew install xcodegen" >&2; exit 1; }
xcodegen generate --quiet

BUILD=build
rm -rf "$BUILD/Payload" "$BUILD/Fikel.ipa"
xcodebuild -project Fikel.xcodeproj -scheme Fikel -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" ${EXTRA[@]+"${EXTRA[@]}"} \
  build | xcpretty 2>/dev/null || true

APP="$BUILD/DerivedData/Build/Products/Release-iphoneos/Fikel.app"
[[ -d "$APP" ]] || { echo "Build failed: $APP not found (re-run without xcpretty for details)" >&2; exit 1; }
mkdir -p "$BUILD/Payload"
cp -R "$APP" "$BUILD/Payload/"
(cd "$BUILD" && zip -qr Fikel.ipa Payload)
echo "Built $(pwd)/$BUILD/Fikel.ipa"
