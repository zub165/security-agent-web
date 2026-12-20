#!/usr/bin/env bash
# Builds verified store artifacts (Play AAB + App Store IPA) into releases/.
#   ./scripts/build-release.sh            bump patch + build number, then build
#   ./scripts/build-release.sh --no-bump  build the current pubspec version
# Web deploys through .github/workflows/deploy-pages.yml on push to main.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "${1:-}" != "--no-bump" ]]; then
  current=$(rg -o '^version: (\d+)\.(\d+)\.(\d+)\+(\d+)' -r '$1 $2 $3 $4' pubspec.yaml)
  read -r major minor patch build <<<"$current"
  next="$major.$minor.$((patch + 1))+$((build + 1))"
  sed -i '' "s/^version: .*/version: $next/" pubspec.yaml
fi

version=$(rg -o '^version: (\S+)\+' -r '$1' pubspec.yaml)
echo "==> Security Agent $version"

# Keep in-app, web and website version strings in sync with pubspec.
sed -i '' "s/^const appVersion = '.*';/const appVersion = '$version';/" lib/src/settings.dart
sed -i '' -E "s/\?v=[0-9.]+/?v=$version/g" web/index.html
sed -i '' -E "s/Version [0-9]+\.[0-9]+\.[0-9]+/Version $version/" website/index.html website/support.html

[[ -f android/key.properties ]] || { echo "Missing android/key.properties (upload keystore)"; exit 1; }

flutter clean
flutter pub get
flutter analyze
flutter test

flutter build appbundle --release
flutter build ipa --release --export-options-plist=ios/ExportOptionsAppStore.plist

aab=build/app/outputs/bundle/release/app-release.aab
signer=$(jarsigner -verify -verbose -certs "$aab" | rg -m1 -o 'CN=[^,]+' || true)
if [[ -z "$signer" || "$signer" == *"Android Debug"* ]]; then
  echo "AAB is not signed with the upload key ($signer)"; exit 1
fi
echo "AAB signer: $signer"

ipa=$(ls build/ios/ipa/*.ipa | head -1)
rm -rf /tmp/sa-ipacheck && mkdir -p /tmp/sa-ipacheck
unzip -q -o "$ipa" -d /tmp/sa-ipacheck
authority=$(codesign -dvv /tmp/sa-ipacheck/Payload/Runner.app 2>&1 | rg -m1 'Authority=' || true)
if [[ "$authority" != *"Apple Distribution"* ]]; then
  echo "IPA is not Apple Distribution signed ($authority)"; exit 1
fi
echo "IPA $authority"

mkdir -p releases
cp "$aab" "releases/security-agent-$version-release.aab"
cp "$ipa" "releases/security-agent-$version-appstore.ipa"
echo "==> releases/security-agent-$version-release.aab"
echo "==> releases/security-agent-$version-appstore.ipa"
