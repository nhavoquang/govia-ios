#!/bin/bash
# Downloads Huawei Wear Engine iOS SDK 1.0.0.305 into Vendor/ (not committed: the SDK ships without a license file).
set -euo pipefail
cd "$(dirname "$0")/.."
URL='https://contentcenter-vali-drcn.dbankcdn.cn/pvt_2/DeveloperAlliance_package_901_9/b7/v3/3iau8jCvTz67OWqOS1jaqw/iOS_WearEngineSDK_1.0.0.305.zip?HW-CC-KV=V1&HW-CC-Date=20260611T023200Z&HW-CC-Expire=315360000&HW-CC-Sign=1BF96640F0BF2A434BD14CFABE126F103FBBDE9197A0A15CDBD6FD364E31B269'
SHA='5f3da9870877a8db970728a8a22b70f08d54d5b583fa01a933b1f576775732f1'

if [ -d Vendor/WearEngineSDK.xcframework ]; then
  echo "Wear Engine SDK already present"
  exit 0
fi
mkdir -p Vendor
curl -fL --retry 3 -o Vendor/wearengine.zip "$URL"
echo "$SHA  Vendor/wearengine.zip" | shasum -a 256 -c -
unzip -q -o Vendor/wearengine.zip -d Vendor/wearengine-unzipped
FOUND=$(find Vendor/wearengine-unzipped -name 'WearEngineSDK.xcframework' -type d | head -1)
if [ -z "$FOUND" ]; then
  echo "WearEngineSDK.xcframework not found in zip" >&2
  exit 1
fi
mv "$FOUND" Vendor/WearEngineSDK.xcframework
rm -rf Vendor/wearengine.zip Vendor/wearengine-unzipped
echo "Wear Engine SDK ready in Vendor/WearEngineSDK.xcframework"
