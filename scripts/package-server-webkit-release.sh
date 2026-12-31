#!/bin/bash
# Builds Noodle Server Applet, nappletd with the WebKit it runs noodlets in, or Noodle Server Browser, nbrowserd with the
# WebKit it runs browsers in, for this machine's processor at Noodle Server's version, and packs it as
# dist/server-VERSION/Noodle-Server-PRODUCT-linux-ARCH.tar.gz and its checksum, beside Noodle Server's, with the source
# of what it carries beside that. Packs on Debian or Ubuntu, as CI does, which says where each bundled library's
# licence is. NOODLE_SERVER_WEBKIT names the WebKit CI built once for it and published (scripts/prebuilt.py fetch
# server-applet-webkit or server-browser-webkit): webkit/, and the sources/ its build gathered. Without it, it is built
# here (Server/WebKit/build-webkit.sh), which takes about an hour.
# Usage: package-server-webkit-release.sh Applet|Browser
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
case "${1:-}" in
    Applet) product=Applet service=nappletd ;;
    Browser) product=Browser service=nbrowserd ;;
    *) echo "Usage: package-server-webkit-release.sh Applet|Browser" >&2; exit 1 ;;
esac
build_name="server-$(echo "$product" | tr '[:upper:]' '[:lower:]')-webkit"
version="$(tr -d '[:space:]' < "$root/Server/VERSION")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Server/VERSION: $version" >&2; exit 1; }
case "$(uname -m)" in
    aarch64 | arm64) arch=arm64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "Noodle Server $product is built for arm64 and x86_64 only." >&2; exit 1 ;;
esac
if [[ "${CI:-}" == true && "$(id -u)" == 0 ]]; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends
    # WebKit's headers include xkbcommon's, which its pkg-config files don't name; libpng, which Shared/WPE writes
    # pictures with; and the graphics libraries the program loads, which a server has of its own and the check below needs to start it.
    packages=(libxkbcommon-dev libpng-dev libgbm1 libegl1 libgl1)
    # Browser draws its live toolbar with Pango and Cairo, bundled below with the rest of its libraries.
    if [[ "$product" == Browser ]]; then packages+=(libpango1.0-dev); fi
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${packages[@]}"
fi
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
out="$root/dist/server-$version"
mkdir -p "$out"

if [[ -n "${NOODLE_SERVER_WEBKIT:-}" ]]; then
    prebuilt="$NOODLE_SERVER_WEBKIT"
else
    prebuilt="$root/.build/$build_name"
    "$root/Server/WebKit/build-webkit.sh" "$service" "$prebuilt" "$root/.build/$build_name-work"
    rm -rf "$prebuilt/sources" && mv "$root/.build/$build_name-work/sources" "$prebuilt/sources"
fi
webkit="$prebuilt/webkit"

# The program built against that WebKit, whose pkg-config files name the folder it installs into: here they name where
# it is. The program finds it beside itself, in webkit/lib, through an RPATH.
pkgconfig="$stage/pkgconfig"
mkdir -p "$pkgconfig"
for file in "$webkit"/lib/pkgconfig/*.pc; do sed "s|/usr/local/lib/$service/webkit|$webkit|g" "$file" > "$pkgconfig/$(basename "$file")"; done
build=(swift build -c release --package-path "$root/Server/$product" --scratch-path "$root/.build/server-$service-release"
       --force-resolved-versions --static-swift-stdlib --product "$service"
       -Xlinker -rpath -Xlinker '$ORIGIN/webkit/lib' -Xlinker --disable-new-dtags -Xlinker -rpath-link -Xlinker "$webkit/lib")
PKG_CONFIG_PATH="$pkgconfig" python3 "$root/scripts/with-release-stamp.py" "${build[@]}"
folder="$stage/$service"
mkdir -p "$folder"
bin="$(PKG_CONFIG_PATH="$pkgconfig" "${build[@]}" --show-bin-path)"
install -m 755 "$bin/$service" "$folder/$service"
# What it reads beside itself, as SwiftPM leaves each module's resources, such as the scripts every page is given.
cp -R "$bin"/*.bundle "$folder/"
# The WebKit, without what only building against it needs.
cp -R "$webkit" "$folder/webkit"
rm -rf "$folder/webkit/include" "$folder/webkit/lib/pkgconfig" "$folder/webkit/share"
mv "$folder/webkit/licenses" "$folder/licenses"

# What else the program links, beside WebKit's libraries. curl, with what it needs, comes from the system, as for
# noodled: the system's curl knows where its certificates are. So do the graphics drivers WebKit leaves to it.
. "$root/scripts/bundle-libraries.sh"
paths() { ldd "$@" | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u; }
curl="$(paths "$folder/$service" | grep -E '/libcurl\.so' || true)"
system="$( { [[ -z "$curl" ]] || { echo "$curl"; paths "$curl"; }; } | xargs -r -n1 basename | sed 's/[.+]/\\&/g' | paste -sd'|')"
: > "$stage/source-packages.txt"
BUNDLE_SEARCH="$folder/webkit/lib" BUNDLE_OWN="$folder/webkit" \
    BUNDLE_SYSTEM="^(${system:-none}|lib(EGL|GL|GLX|GLESv2|GLdispatch|OpenGL|gbm|drm|glapi|vulkan)[._].*)$" \
    bundle_libraries "$folder/webkit/lib" "$folder/licenses" "$stage/source-packages.txt" "$folder/$service"
install -m 644 "$root/Server/$product/$service.service" "$root/Server/$product/$service.yaml" \
    "$root/Server/$product/$service.apparmor" "$root/Server/$product/NOTICE.md" \
    "$root/Server/README.md" "$folder/"
install -m 644 "$root/Shared/SurfaceEncoding/NOTICE.md" "$folder/licenses/live-views.md"
"$folder/$service" --help > /dev/null

archive="Noodle-Server-$product-linux-$arch.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$archive" "$service"
(cd "$out" && sha256sum "$archive" > "$archive.sha256")
echo "Packed $out/$archive"

# The source of everything it carries that others wrote, beside it, as the LGPL of WebKit and GStreamer asks: what
# WebKit's build gathered, and each Ubuntu source package of what the program links besides.
sources="$stage/$service-sources"
mkdir -p "$sources"
cp "$prebuilt/sources"/* "$sources/"
if command -v apt-get >/dev/null; then
    sort -u "$stage/source-packages.txt" | (cd "$sources" && xargs -r apt-get source --download-only -qq)
fi
sources_archive="Noodle-Server-$product-linux-$arch-sources.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$sources_archive" "$service-sources"
(cd "$out" && sha256sum "$sources_archive" > "$sources_archive.sha256")
echo "Packed $out/$sources_archive"
