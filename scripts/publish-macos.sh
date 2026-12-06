#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
bucket=${1:?Pass the R2 bucket for data.catgaming.asia}
release="$PWD/build/macos/release"
manifest="$release/latest.json"
prefix=PricingKit/release
url=https://data.catgaming.asia/$prefix
wrangler=${PRICINGKIT_WRANGLER:-wrangler}

file=$(plutil -extract file raw -o - "$manifest")
sha=$(plutil -extract sha256 raw -o - "$manifest")
if [[ ! "$file" =~ ^Pricing-Kit-[0-9]+\.[0-9]+\.[0-9]+-arm64\.zip$ || ! "$sha" =~ ^[a-f0-9]{64}$ ]]; then
  echo 'The release manifest is invalid.' >&2
  exit 1
fi
archive="$release/$file"
[[ $(shasum -a 256 "$archive" | awk '{print $1}') == "$sha" ]]

archive_url="$url/$file"
probe_url="$archive_url?check=$(uuidgen)"
status=$(curl -sS --head -o /dev/null -w '%{http_code}' -H 'Cache-Control: no-cache' "$probe_url")
case "$status" in
  200)
    ;;
  404)
    "$wrangler" r2 object put "$bucket/$prefix/$file" --remote --file "$archive" \
      --content-type application/zip --cache-control 'public, max-age=31536000, immutable'
    ;;
  *)
    echo "Could not check the release ZIP (HTTP $status)." >&2
    exit 1
    ;;
esac

if ! public_sha=$(curl -fsS -H 'Cache-Control: no-cache' "$archive_url?verify=$(uuidgen)" | shasum -a 256 | awk '{print $1}'); then
  echo 'Could not download the public ZIP for verification.' >&2
  exit 1
fi
if [[ "$public_sha" != "$sha" ]]; then
  echo "The public ZIP does not match the release manifest. Use a new version if this version is already published." >&2
  exit 1
fi

"$wrangler" r2 object put "$bucket/$prefix/latest.json" --remote --file "$manifest" \
  --content-type application/json --cache-control 'no-store'
curl -fsS "$url/latest.json?release=$sha" | cmp "$manifest" -
echo "$url/$file"
