#!/bin/bash
# Builds Noodle Server Applet, nappletd with the WebKit it runs noodlets in, for this machine's processor at Noodle
# Server's version, and packs it as dist/server-VERSION/Noodle-Server-Applet-linux-ARCH.tar.gz and its checksum, beside
# Noodle Server's, with the source of what it carries beside that. Packs on Debian or Ubuntu, as CI does, which says
# where each bundled library's licence is. NOODLE_SERVER_APPLET_WEBKIT names the WebKit CI built once and published
# (scripts/prebuilt.py fetch server-applet-webkit): webkit/, and the sources/ its build gathered. Without it, it is built
# here (Server/Applet/WebKit/build-webkit.sh), which takes about an hour.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(tr -d '[:space:]' < "$root/Server/VERSION")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Server/VERSION: $version" >&2; exit 1; }
case "$(uname -m)" in
    aarch64 | arm64) arch=arm64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "Noodle Server Applet is built for arm64 and x86_64 only." >&2; exit 1 ;;
esac
if [[ "${CI:-}" == true && "$(id -u)" == 0 ]]; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends
    # WebKit's headers include xkbcommon's, which its pkg-config files don't name; and the graphics libraries nappletd
    # loads, which a server has of its own and the check below needs to start it.
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends libxkbcommon-dev libgbm1 libegl1 libgl1
fi
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
out="$root/dist/server-$version"
mkdir -p "$out"

if [[ -n "${NOODLE_SERVER_APPLET_WEBKIT:-}" ]]; then
    prebuilt="$NOODLE_SERVER_APPLET_WEBKIT"
else
    prebuilt="$root/.build/server-applet-webkit"
    "$root/Server/Applet/WebKit/build-webkit.sh" "$prebuilt" "$root/.build/server-applet-webkit-work"
    rm -rf "$prebuilt/sources" && mv "$root/.build/server-applet-webkit-work/sources" "$prebuilt/sources"
fi
webkit="$prebuilt/webkit"

# nappletd built against that WebKit, whose pkg-config files name the folder it installs into: here they name where it
# is. nappletd finds it beside itself, in webkit/lib, through an RPATH.
pkgconfig="$stage/pkgconfig"
mkdir -p "$pkgconfig"
for file in "$webkit"/lib/pkgconfig/*.pc; do sed "s|/usr/local/lib/nappletd/webkit|$webkit|g" "$file" > "$pkgconfig/$(basename "$file")"; done
build=(swift build -c release --package-path "$root/Server/Applet" --scratch-path "$root/.build/server-applet-release"
       --force-resolved-versions --static-swift-stdlib --product nappletd
       -Xlinker -rpath -Xlinker '$ORIGIN/webkit/lib' -Xlinker --disable-new-dtags -Xlinker -rpath-link -Xlinker "$webkit/lib")
PKG_CONFIG_PATH="$pkgconfig" "${build[@]}"
applet="$stage/nappletd"
mkdir -p "$applet"
applet_bin="$(PKG_CONFIG_PATH="$pkgconfig" "${build[@]}" --show-bin-path)"
install -m 755 "$applet_bin/nappletd" "$applet/nappletd"
# What it reads beside itself, as SwiftPM leaves each module's resources: the scripts every page is given.
cp -R "$applet_bin"/*.bundle "$applet/"
# The WebKit, without what only building against it needs.
cp -R "$webkit" "$applet/webkit"
rm -rf "$applet/webkit/include" "$applet/webkit/lib/pkgconfig" "$applet/webkit/share"
mv "$applet/webkit/licenses" "$applet/licenses"

# What else nappletd links, beside WebKit's libraries. curl, with what it needs, comes from the system, as for noodled:
# the system's curl knows where its certificates are. So do the graphics drivers WebKit leaves to it.
. "$root/scripts/bundle-libraries.sh"
paths() { ldd "$@" | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u; }
curl="$(paths "$applet/nappletd" | grep -E '/libcurl\.so' || true)"
system="$( { [[ -z "$curl" ]] || { echo "$curl"; paths "$curl"; }; } | xargs -r -n1 basename | sed 's/[.+]/\\&/g' | paste -sd'|')"
: > "$stage/source-packages.txt"
BUNDLE_SEARCH="$applet/webkit/lib" BUNDLE_OWN="$applet/webkit" \
    BUNDLE_SYSTEM="^(${system:-none}|lib(EGL|GL|GLX|GLESv2|GLdispatch|OpenGL|gbm|drm|glapi|vulkan)[._].*)$" \
    bundle_libraries "$applet/webkit/lib" "$applet/licenses" "$stage/source-packages.txt" "$applet/nappletd"
install -m 644 "$root/Server/Applet/nappletd.service" "$root/Server/Applet/nappletd.yaml" "$root/Server/Applet/NOTICE.md" \
    "$root/Server/README.md" "$applet/"
install -m 644 "$root/Shared/SurfaceEncoding/NOTICE.md" "$applet/licenses/live-views.md"
"$applet/nappletd" --help > /dev/null

applet_archive="Noodle-Server-Applet-linux-$arch.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$applet_archive" nappletd
(cd "$out" && sha256sum "$applet_archive" > "$applet_archive.sha256")
echo "Packed $out/$applet_archive"

# The source of everything it carries that others wrote, beside it, as the LGPL of WebKit and GStreamer asks: what
# WebKit's build gathered, and each Ubuntu source package of what nappletd links besides.
sources="$stage/nappletd-sources"
mkdir -p "$sources"
cp "$prebuilt/sources"/* "$sources/"
if command -v apt-get >/dev/null; then
    sort -u "$stage/source-packages.txt" | (cd "$sources" && xargs -r apt-get source --download-only -qq)
fi
sources_archive="Noodle-Server-Applet-linux-$arch-sources.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$sources_archive" nappletd-sources
(cd "$out" && sha256sum "$sources_archive" > "$sources_archive.sha256")
echo "Packed $out/$sources_archive"
