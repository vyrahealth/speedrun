#!/usr/bin/env bash
# Fork: builds the iOS agent for a real iPhone, signed for your team, and packs it into one file.
# Needs a Mac with Xcode, once: the machine that runs the flows only needs the file it makes
# (SPEEDRUN_IPHONE_HELPER, docs/iphone.md), until the profile in it runs out.
#   SPEEDRUN_IPHONE_TEAM=ABCDE12345 SPEEDRUN_IPHONE_BUNDLE_ID=com.example.speedrun agent/ios/build-iphone.sh
# SPEEDRUN_IPHONE_TEAM       your Apple team's id (10 characters)
# SPEEDRUN_IPHONE_BUNDLE_ID  an app id of yours; the app on the phone is this plus ".xctrunner"
# SPEEDRUN_IPHONE_XCODE_ARGS more arguments for xcodebuild, such as -allowProvisioningUpdates: lets
#                            Xcode ask Apple for the app id and the profile. Without it, only
#                            profiles already on this Mac are used and nothing is registered.
# SPEEDRUN_IPHONE_OUT        the file to make (dist/speedrun-iphone-helper.zip)
set -euo pipefail
out=${SPEEDRUN_IPHONE_OUT:-}
case "$out" in '' | /*) ;; *) out=$PWD/$out ;; esac # from the caller's folder
cd "$(dirname "$0")"
root=$(cd ../.. && pwd)

team=${SPEEDRUN_IPHONE_TEAM:?set SPEEDRUN_IPHONE_TEAM to your Apple team id}
bundle=${SPEEDRUN_IPHONE_BUNDLE_ID:?set SPEEDRUN_IPHONE_BUNDLE_ID to an app id of yours}
out=${out:-$root/dist/speedrun-iphone-helper.zip}
data=build/iphone

read -r -a more <<< "${SPEEDRUN_IPHONE_XCODE_ARGS:-}"
xcodebuild build-for-testing -quiet -project SpeedrunAgent.xcodeproj -scheme SpeedrunAgent \
  -destination 'generic/platform=iOS' -derivedDataPath "$data" \
  DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" CODE_SIGN_IDENTITY="Apple Development" \
  ${more[@]+"${more[@]}"}

app=$data/Build/Products/Release-iphoneos/SpeedrunAgentUITests-Runner.app
codesign --verify --deep --strict "$app"
profile=$(security cms -D -i "$app/embedded.mobileprovision" 2>/dev/null)
ends=$(plutil -extract ExpirationDate raw - <<< "$profile")
phones=$(plutil -extract ProvisionedDevices raw - <<< "$profile" 2>/dev/null || echo 0)

mkdir -p "$(dirname "$out")"
rm -f "$out"
# As an .ipa: Payload/<app>. The bridge installs it from this file.
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/"
./source-id.sh > "$stage/speedrun-agent" # next to the app, outside what is signed
(cd "$stage" && COPYFILE_DISABLE=1 zip -qry -X "$out" Payload speedrun-agent)
echo "$out"
echo "  on the phone: $(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"
echo "  works until $ends, on the $phones devices its profile lists"
