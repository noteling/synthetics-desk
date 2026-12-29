#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=${1:-.build/SyntheticsDesk.app}
plist="$app/Contents/Info.plist"
bin="$app/Contents/MacOS/SyntheticsDesk"
plutil -lint "$plist"
expect() {
    [[ $(plutil -extract "$1" raw -expect string -o - "$plist") == "$2" ]] ||
        { echo "Invalid $1" >&2; exit 1; }
}
expect CFBundleExecutable SyntheticsDesk
expect CFBundleIdentifier org.noteling.SyntheticsDesk
expect CFBundlePackageType APPL
expect LSMinimumSystemVersion 14.0
for key in CFBundleShortVersionString CFBundleVersion; do
    version=$(plutil -extract "$key" raw -expect string -o - "$plist")
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
done
lipo "$bin" -verify_arch arm64 x86_64
codesign --verify --strict --all-architectures --verbose "$app"
signature=$(codesign -dvv "$app" 2>&1)
[[ $signature =~ flags=0x[0-9a-f]+\([a-z,]*runtime ]] || { echo 'Not signed with the hardened runtime' >&2; exit 1; }
if [[ -n ${2-} ]]; then
    [[ $signature == *"TeamIdentifier=$2"* ]] || { echo "Not signed by team $2" >&2; exit 1; }
    [[ $signature == *"Timestamp="* ]] || { echo 'Signed without a secure timestamp' >&2; exit 1; }
else
    [[ $signature == *Signature=adhoc* ]] || { echo 'Expected an ad-hoc signature' >&2; exit 1; }
fi
result=$("$bin" --check-bundle)
[[ $result == "Desk samples OK" ]] || exit 1
echo "$bin: $result"
