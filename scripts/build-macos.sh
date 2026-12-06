#!/bin/bash
set -euo pipefail
umask 022

cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
  echo 'Build this release on an Apple Silicon Mac.' >&2
  exit 1
fi

default_xcode=/Applications/Xcode.app/Contents/Developer
if [[ -z "${DEVELOPER_DIR:-}" && -d "$default_xcode" ]]; then
  export DEVELOPER_DIR="$default_xcode"
fi

version=$(cat swift/VERSION)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
identity=${PRICINGKIT_SIGNING_IDENTITY:-Developer ID Application: Phu Tran Quang (8P8VF9JX8F)}
output=${PRICINGKIT_BUILD_DIR:-$PWD/build/macos}
scratch="${PRICINGKIT_SWIFT_SCRATCH:-$PWD/build/swift}"
args=(--package-path swift --scratch-path "$scratch" -c release)
xcrun swift build "${args[@]}"
bin=$(xcrun swift build "${args[@]}" --show-bin-path)
test -x "$bin/PricingKit"

mkdir -p "$output"
stage=$(mktemp -d "$output/.build.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
bundle="$stage/Pricing Kit.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$resources"
install -m 755 "$bin/PricingKit" "$bundle/Contents/MacOS/PricingKit"
xcrun strip -x "$bundle/Contents/MacOS/PricingKit"
resource_bundle=$(find "$bin" -maxdepth 1 -type d -name 'PricingKit_PricingKit.bundle' -print -quit)
test -n "$resource_bundle"
ditto "$resource_bundle" "$resources/PricingKit_PricingKit.bundle"
install -m 644 swift/install-update.sh "$resources/install-update.sh"
install -m 644 LICENSE "$resources/LICENSE"

iconset="$stage/PricingKit.iconset"
mkdir "$iconset"
icon="$stage/PricingKit.png"
xcrun swift swift/render-icon.swift "$icon"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/PricingKit.icns"

cat > "$bundle/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>vi</string>
  <key>CFBundleExecutable</key><string>PricingKit</string>
  <key>CFBundleIdentifier</key><string>asia.catgaming.pricingkit</string>
  <key>CFBundleIconFile</key><string>PricingKit</string>
  <key>CFBundleName</key><string>Pricing Kit</string>
  <key>CFBundleDisplayName</key><string>Pricing Kit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

find "$bundle" -type f -name .DS_Store -delete
xattr -cr "$bundle"
if [[ "$identity" == - ]]; then
  codesign --force --sign - "$bundle"
else
  keychain=()
  if [[ -n "${PRICINGKIT_SIGNING_KEYCHAIN:-}" ]]; then keychain=(--keychain "$PRICINGKIT_SIGNING_KEYCHAIN"); fi
  if [[ ${#keychain[@]} -gt 0 ]]; then
    codesign --force --timestamp --options runtime --sign "$identity" "${keychain[@]}" "$bundle"
  else
    codesign --force --timestamp --options runtime --sign "$identity" "$bundle"
  fi
fi
codesign --verify --deep --strict "$bundle"
if [[ "$identity" != - ]]; then
  requirement='anchor apple generic and identifier "asia.catgaming.pricingkit" and certificate leaf[subject.OU] = "8P8VF9JX8F" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
  codesign --verify --strict -R="$requirement" "$bundle"
fi

destination="$output/Pricing Kit.app"
if [[ -e "$destination" ]]; then mv "$destination" "$stage/previous.app"; fi
if ! mv "$bundle" "$destination"; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
  exit 1
fi
echo "$destination"
