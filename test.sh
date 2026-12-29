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
if [[ $# -gt 0 ]]; then swift test "${args[@]}" "$@"; exit; fi
# These keep the main thread for seconds at a time. Beside them, tests with a time limit can fail for no fault of theirs.
swift test "${args[@]}" --skip longChat
swift test "${args[@]}" --filter longChat
