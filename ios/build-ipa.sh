#!/usr/bin/env bash
# The IPA is unsigned. A sideloading tool signs it on install.
set -euo pipefail
cd "$(dirname "$0")"

rm -rf build
xcodebuild build -quiet -project Peebify.xcodeproj -scheme Peebify -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/derived \
  DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES \
  CODE_SIGNING_ALLOWED=NO CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" ${VERSION:+MARKETING_VERSION="$VERSION"}

mkdir build/Payload
cp -R build/derived/Build/Products/Release-iphoneos/Peebify.app build/Payload/
(cd build && zip -qry Peebify.ipa Payload)
# The app has no symbols, so crash reports need these.
(cd build/derived/Build/Products/Release-iphoneos && zip -qry "$OLDPWD/build/Peebify-symbols.zip" Peebify.app.dSYM)
echo "Built $PWD/build/Peebify.ipa"
