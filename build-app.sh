#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
umask 022
version=${1-0.1.0}
identity=${2--} # "-" is ad hoc; otherwise a codesign identity name or SHA-1
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    { echo 'Expected version like 0.1.0' >&2; exit 2; }

bins=()
for arch in arm64 x86_64; do
    args=(-c release --triple "$arch-apple-macosx14.0")
    swift build "${args[@]}" --product SyntheticsDesk
    bins+=("$(swift build "${args[@]}" --show-bin-path)/SyntheticsDesk")
done

app=.build/SyntheticsDesk.app
rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources}
lipo -create "${bins[@]}" -output "$app/Contents/MacOS/SyntheticsDesk"
cp Sources/DeskCore/{fixture-r1,chat-v1,blockers-v1,tags}.json "$app/Contents/Resources/"
chmod 644 "$app"/Contents/Resources/*.json # a private checkout must not make a release only its builder can read
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Synthetics Desk</string>
    <key>CFBundleIdentifier</key><string>org.noteling.SyntheticsDesk</string>
    <key>CFBundleExecutable</key><string>SyntheticsDesk</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict>
</plist>
PLIST
# Apple notarizes only the hardened runtime with a secure timestamp. An ad-hoc signature can't have a timestamp.
signing=(--force --options runtime)
[[ $identity == - ]] || signing+=(--timestamp)
codesign "${signing[@]}" --sign "$identity" "$app"
if [[ $identity == - ]]; then ./check-app.sh "$app"; else ./check-app.sh "$app" "${3:?Give the expected team ID after the identity}"; fi
ditto -c -k --keepParent "$app" .build/SyntheticsDesk.zip
