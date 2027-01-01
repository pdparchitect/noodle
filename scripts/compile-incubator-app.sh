#!/bin/bash
# The app, its standalone Xcode tests and its Swift package tests compile different source sets.
set -euo pipefail
app="$1"
swift build --build-tests --disable-sandbox --package-path "Incubator/$app" --scratch-path ".build/$app"
tuist="$(zsh scripts/install-tuist.sh)"
cd "Incubator/$app"
TUIST_COMPILE_ONLY=true "$tuist" generate --no-open
# Both apps compile Incubator/Shared/Backdrop.metal.
xcodebuild -downloadComponent MetalToolchain
build_scheme() {
    xcodebuild -workspace "$app.xcworkspace" -scheme "$1" -configuration Debug \
        -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation -skipMacroValidation \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO "$2"
}
build_scheme "$app" build
build_scheme "${app}AppTests" build-for-testing
