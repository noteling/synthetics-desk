#!/bin/bash
set -eu
cd "$(dirname "$0")"
args=(--disable-xctest)
# Standalone Command Line Tools place Swift Testing outside the default search path.
developer="$(xcode-select -p)/Library/Developer"
frameworks="$developer/Frameworks"
if [[ -d "$frameworks/Testing.framework" ]]; then
    args+=(-Xswiftc -F -Xswiftc "$frameworks"
           -Xlinker -rpath -Xlinker "$frameworks"
           -Xlinker -rpath -Xlinker "$developer/usr/lib")
fi
swift test "${args[@]}" "$@"
