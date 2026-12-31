#!/bin/bash
# Build a Linux WebKit service and run its tests as the invoking user, under Ubuntu's user namespace restrictions.
# Each prebuilt WebKit must already be in the folder it was built for. Shared/WPE uses Browser's.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
    Browser) package=Server/Browser product=Browser service=nbrowserd suite=NBrowserKitTests ;;
    Applet) package=Server/Applet product=Applet service=nappletd suite=NAppletKitTests ;;
    WPE) package=Shared/WPE product=Browser service=nbrowserd suite=NoodleWPETests ;;
    *) echo "Usage: test-server-webkit.sh Browser|Applet|WPE" >&2; exit 1 ;;
esac
webkit="/usr/local/lib/$service/webkit"
export PKG_CONFIG_PATH="$webkit/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
build=(swift build --package-path "$package" -c release --force-resolved-versions
       -Xlinker -rpath -Xlinker "$webkit/lib" -Xlinker --disable-new-dtags -Xlinker -rpath-link -Xlinker "$webkit/lib")
if [[ "$1" != WPE ]]; then
    # Check the shipping configuration separately. XCTest's @testable imports need a different build.
    "${build[@]}" --static-swift-stdlib --product "$service"
    bin=$("${build[@]}" --static-swift-stdlib --product "$service" --show-bin-path)
    "$bin/$service" --help >/dev/null
    if [[ "$1" == Browser ]]; then test -s "$bin/ServerBrowser_NBrowserKit.bundle/Frames.so"; fi
fi
"${build[@]}" --build-tests -Xswiftc -enable-testing
bin=$("${build[@]}" --build-tests -Xswiftc -enable-testing --show-bin-path)

# The test runner, not the service, starts Bubblewrap. Give only these exact executables the service's
# permission. Keep them and their bundles in a root-owned directory alongside the service, outside the checkout.
work=$(mktemp -d)
stage=$(sudo mktemp -d /usr/local/lib/noodle-wpe-tests.XXXXXXXX)
profiles=()
cleanup() {
    for profile in "${profiles[@]}"; do sudo apparmor_parser -R "$profile"; done
    sudo rm -r "$stage"
    rm -r "$work"
}
trap cleanup EXIT
sudo chmod 755 "$stage"
install_test() {
    local executable=$1 name=$2 profile="$work/$2.apparmor"
    sudo install -m 755 "$executable" "$stage/$name"
    sed "s|^profile $service /usr/local/lib/$service/$service |profile ${stage##*/}-$name $stage/$name |" \
        "Server/$product/$service.apparmor" >"$profile"
    grep -Fq "profile ${stage##*/}-$name $stage/$name " "$profile"
    sudo apparmor_parser -a "$profile"
    profiles+=("$profile")
}

export GST_PLUGIN_SYSTEM_PATH_1_0="$webkit/lib/gstreamer-1.0" GST_PLUGIN_PATH_1_0=''
export GST_PLUGIN_SCANNER="$webkit/libexec/gst-plugin-scanner" GST_REGISTRY_1_0="$work/gstreamer-registry.bin"
export GST_PLUGIN_FEATURE_RANK="fakeaudiosink:MAX" GIO_MODULE_DIR="$webkit/lib/gio/modules"
sudo install -m 644 "$bin/$suite.so" "$stage/"
sudo cp -r "$bin"/*.bundle "$stage/"
install_test "$bin/$suite-test-runner" "$suite"
timeout 180 "$stage/$suite"

if [[ "$1" == WPE ]]; then
    fixture=Shared/WPE/Tests/Proxy/fixture.py
    LDFLAGS="-Wl,--disable-new-dtags,-rpath,$webkit/lib,-rpath-link,$webkit/lib" python3 "$fixture" --build "$work/proxy"
    install_test "$work/proxy" proxy
    python3 "$fixture" --run "$stage/proxy"
fi
