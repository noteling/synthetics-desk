#!/bin/bash
# Compile only the shared target and its resources. No signing or simulator boot.
set -euo pipefail
cd "$(dirname "$0")"

# SwiftPM can cross-compile with an implicit deployment floor even if the
# package stops declaring iOS support. Check the evaluated manifest too.
if ! xcrun swift package dump-package | grep -E '"platformName"[[:space:]]*:[[:space:]]*"ios"' >/dev/null; then
    echo "Expected an explicit iOS platform in Package.swift" >&2
    exit 1
fi

sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun swift build --target DeskCore --sdk "$sdk" \
    --triple "$(uname -m)-apple-ios17.0-simulator"
