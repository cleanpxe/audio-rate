#!/usr/bin/env bash
# capture/testflight.sh — archive AudioRate Capture and upload it to App Store Connect for TestFlight.
#
#   ./testflight.sh            archive + upload
#   ./testflight.sh --no-upload   archive + export an .ipa only (a dry run of the signing)
#
# Needs: Xcode signed in to the team in Local.xcconfig (Settings → Accounts), and an App Store Connect
# app record for com.cleanpxe.audiorate.capture. Build number = commit count on HEAD, so every upload
# from a new commit is unique; the working tree must be clean so the number names real code.
set -euo pipefail
cd "$(dirname "$0")"
upload=1; [ "${1:-}" = "--no-upload" ] && upload=0
[ -z "$(git status --porcelain -- . ../eval)" ] || { echo "commit first: the build number must name a commit"; exit 1; }
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Local.xcconfig); [ -n "$team" ] || { echo "no DEVELOPMENT_TEAM in Local.xcconfig"; exit 1; }
build=$(git rev-list --count HEAD); out=build/testflight/$build; mkdir -p "$out"
./generate.sh >/dev/null
xcodebuild -project AudioRateCapture.xcodeproj -scheme AudioRateCapture -configuration Release \
  -destination 'generic/platform=iOS' -archivePath "$out/AudioRateCapture.xcarchive" \
  -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$build" archive -quiet
dest=export; [ $upload = 1 ] && dest=upload
cat > "$out/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$dest</string>
  <key>teamID</key><string>$team</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$out/AudioRateCapture.xcarchive" -exportPath "$out/export" \
  -exportOptionsPlist "$out/ExportOptions.plist" -allowProvisioningUpdates
echo "build $build: $([ $upload = 1 ] && echo 'uploaded — processing takes ~5–15 min in App Store Connect → TestFlight' || echo "ipa in $out/export")"
