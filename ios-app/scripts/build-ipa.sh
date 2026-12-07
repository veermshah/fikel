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
APP="$BUILD/DerivedData/Build/Products/Release-iphoneos/Fikel.app"
mkdir -p "$BUILD"
rm -rf "$BUILD/Payload" "$BUILD/Fikel.ipa" "$APP"
if ! xcodebuild -project Fikel.xcodeproj -scheme Fikel -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$BUILD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" ${EXTRA[@]+"${EXTRA[@]}"} \
  build > "$BUILD/xcodebuild.log" 2>&1; then
  grep -E "error:" "$BUILD/xcodebuild.log" | head -20 >&2
  echo "Build failed; full log: $(pwd)/$BUILD/xcodebuild.log" >&2
  exit 1
fi
mkdir -p "$BUILD/Payload"
cp -R "$APP" "$BUILD/Payload/"
(cd "$BUILD" && zip -qr Fikel.ipa Payload)
echo "Built $(pwd)/$BUILD/Fikel.ipa"
