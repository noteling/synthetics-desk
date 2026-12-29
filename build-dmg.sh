#!/bin/bash
# build-dmg.sh APP DMG [IDENTITY TEAMID PROFILE] : the download people open, with the app and an Applications link.
# Without an identity the dmg is unsigned, for trying it out. For a release, APP must already carry Apple's
# ticket; the dmg is then signed, sent to Apple with the notarytool keychain PROFILE, and gets its own ticket.
# DMG only appears when every check has passed.
set -euo pipefail
umask 022
stop() { echo "$*" >&2; exit 1; }
# An unset variable in a release command must not quietly give an unsigned dmg.
usage="Give APP and DMG, or all of APP DMG IDENTITY TEAMID PROFILE, none of them empty"
[[ $# == 2 || $# == 5 ]] || stop "$usage"
for value in "$@"; do [[ -n $value ]] || stop "$usage"; done
app=$1 dmg=$2 identity=${3-} team=${4-} profile=${5-}
[[ $(basename "$app") == SyntheticsDesk.app && -d $app ]] || stop "Expected SyntheticsDesk.app"
[[ ! -e $dmg ]] || stop "$dmg already exists"
if [[ -n $identity ]]; then
    xcrun stapler validate "$app" || stop "Notarize and staple the app first"
fi

work=$(mktemp -d) mounted=
finish() {
    if [[ -n $mounted ]]; then hdiutil detach -quiet "$work/mount" || hdiutil detach -quiet -force "$work/mount" || return; fi
    rm -rf "$work"
}
trap finish EXIT
mkdir "$work/stage" "$work/mount"
# The staging folder becomes the top of the dmg, so another account on the Mac must be able to open it.
chmod 755 "$work/stage"
ditto "$app" "$work/stage/SyntheticsDesk.app"
ln -s /Applications "$work/stage/Applications"
hdiutil create -quiet -volname "Synthetics Desk" -srcfolder "$work/stage" -format UDZO "$work/new.dmg"

if [[ -n $identity ]]; then
    codesign --force --timestamp --sign "$identity" "$work/new.dmg"
    xcrun notarytool submit "$work/new.dmg" --keychain-profile "$profile" --wait
    xcrun stapler staple "$work/new.dmg"
    xcrun stapler validate "$work/new.dmg"
    signature=$(codesign -dvv "$work/new.dmg" 2>&1)
    [[ $signature == *"TeamIdentifier=$team"* ]] || stop "The dmg isn't signed by team $team"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$work/new.dmg"
fi

hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$work/mount" "$work/new.dmg"
mounted=yes
diff -r "$app" "$work/mount/SyntheticsDesk.app" || stop "The app in the dmg differs"
codesign --verify --strict --all-architectures "$work/mount/SyntheticsDesk.app"
[[ $(readlink "$work/mount/Applications") == /Applications ]] || stop "The Applications link is missing"
closed=$(find "$work/mount" -maxdepth 0 ! -perm -005; find "$work/mount/SyntheticsDesk.app" \( -type d ! -perm -005 \) -o \( -type f ! -perm -004 \))
[[ -z $closed ]] || stop "Other accounts on the Mac can't open:"$'\n'"$closed"
hdiutil detach -quiet "$work/mount"
mounted=
mv "$work/new.dmg" "$dmg"
shasum -a 256 "$dmg"
