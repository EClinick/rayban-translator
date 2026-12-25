#!/bin/bash
# Archives the iPhone app and uploads it to TestFlight for internal testing. See ios/README.md.
# Uses the account signed in to Xcode, or an App Store Connect API key if ASC_KEY_ID,
# ASC_ISSUER_ID and ASC_KEY_PATH are all set.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAILED: $*" >&2; exit 1; }

config=ios/Config/Local.xcconfig
[ -f "$config" ] || fail "$config is missing. Run: cp ios/Config/Local.example.xcconfig $config"
setting() { sed -n "s|//.*||; s|^[[:space:]]*$1[[:space:]]*=[[:space:]]*||p" "$config" | tail -1 | tr -d '[:space:]'; }
bundle_id=$(setting APP_BUNDLE_ID)
team=$(setting DEVELOPMENT_TEAM)
case "$bundle_id" in
  ''|com.yourname.*|com.example.*) fail "set APP_BUNDLE_ID in $config to your app's bundle ID (now: '${bundle_id}')" ;;
esac
[[ "$team" =~ ^[A-Z0-9]{10}$ && "$team" != ABCDE12345 ]] ||
  fail "set DEVELOPMENT_TEAM in $config to your paid team's 10-character ID (now: '${team}')"

auth=(-allowProvisioningUpdates)
if [ -n "${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_KEY_PATH:-}" ]; then
  [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -f "${ASC_KEY_PATH:-}" ] ||
    fail "set all of ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (an existing .p8 file), or none"
  key_path="$(cd "$(dirname "$ASC_KEY_PATH")" && pwd)/$(basename "$ASC_KEY_PATH")"
  auth+=(-authenticationKeyPath "$key_path" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

build=$(date +%Y%m%d%H%M)
out="$PWD/ios/build/testflight/$build"
archive="$out/RayBanTranslator.xcarchive"
mkdir -p "$out"
cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>testFlightInternalTestingOnly</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

echo "Archiving $bundle_id, build $build, team $team"
# The team is passed again because choosing one in Xcode writes it to the project, which would win.
xcodebuild archive -quiet -project ios/RayBanTranslator.xcodeproj -scheme RayBanTranslator \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
  "${auth[@]}" DEVELOPMENT_TEAM="$team" CURRENT_PROJECT_VERSION="$build" ||
  fail "archive of build $build. Nothing was uploaded."
echo "Archive: $archive"

xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" \
  -exportOptionsPlist "$out/ExportOptions.plist" "${auth[@]}" ||
  fail "upload of build $build. The archive is kept at $archive"
echo "SUCCESS: uploaded build $build of $bundle_id. It appears in TestFlight after processing."
