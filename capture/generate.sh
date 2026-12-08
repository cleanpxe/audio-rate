#!/usr/bin/env bash
# capture/generate.sh — regenerate AudioRateCapture.xcodeproj from project.yml.
set -euo pipefail
cd "$(dirname "$0")"
[ -f Local.xcconfig ] || cp Local.xcconfig.example Local.xcconfig
grep -q '^AUDIORATE_BUNDLE_ID' Local.xcconfig || echo 'AUDIORATE_BUNDLE_ID = com.cleanpxe.audiorate.capture' >> Local.xcconfig
xcodegen generate
echo "Open capture/AudioRateCapture.xcodeproj"
