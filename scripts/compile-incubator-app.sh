#!/bin/bash
# Compile the app's own scheme, including the files it takes directly from other apps.
set -euo pipefail
app="$1"
tuist="$(zsh scripts/install-tuist.sh)"
cd "Incubator/$app"
TUIST_COMPILE_ONLY=true "$tuist" generate --no-open
# Both apps compile Incubator/Shared/Backdrop.metal.
xcodebuild -downloadComponent MetalToolchain
xcodebuild -workspace "$app.xcworkspace" -scheme "$app" -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation -skipMacroValidation \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO build
