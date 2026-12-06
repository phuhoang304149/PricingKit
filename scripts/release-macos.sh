#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
bundle="$PWD/build/macos/Pricing Kit.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")
if [[ ! "$version" =~ ^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$ ]]; then
  echo 'The app version must be in x.y.z format.' >&2
  exit 1
fi
: "${PRICINGKIT_NOTARY_PROFILE:?Set PRICINGKIT_NOTARY_PROFILE to your notarytool Keychain profile}"

requirement='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and identifier "asia.catgaming.pricingkit"'
if ! codesign --verify --deep --strict -R="$requirement" "$bundle"; then
  echo 'The app must be signed with a valid Developer ID Application certificate and bundle ID asia.catgaming.pricingkit.' >&2
  exit 1
fi

output="$PWD/build/macos/release"
mkdir -p "$output"
staging=$(mktemp -d "$output/.release.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT
file="Pricing-Kit-$version-arm64.zip"

if ! xcrun stapler validate "$bundle" >/dev/null 2>&1; then
  ditto -c -k --keepParent "$bundle" "$staging/notarize.zip"
  xcrun notarytool submit "$staging/notarize.zip" --keychain-profile "$PRICINGKIT_NOTARY_PROFILE" --wait
  xcrun stapler staple "$bundle"
fi
xcrun stapler validate "$bundle"
ditto -c -k --keepParent "$bundle" "$staging/$file"
sha=$(shasum -a 256 "$staging/$file" | awk '{print $1}')
size=$(stat -f %z "$staging/$file")
manifest="$staging/latest.json"
plutil -create xml1 "$manifest"
plutil -insert version -string "$version" "$manifest"
plutil -insert file -string "$file" "$manifest"
plutil -insert size -integer "$size" "$manifest"
plutil -insert sha256 -string "$sha" "$manifest"
plutil -convert json "$manifest"
mv "$staging/$file" "$staging/latest.json" "$output/"
echo "$output"
