#!/bin/bash
# Builds the WPE WebKit nappletd runs noodlets in and nbrowserd its browsers, from WebKit's pinned release, into
# OUTPUT_FOLDER/webkit: WebKit and its helper processes, the GStreamer plugins its media and sound play through, the
# TLS module its network process fetches with, and the libraries they link that a Linux machine may lack, with every
# licence. The machine's own graphics drivers stay its own (BUNDLE_SYSTEM below), as do bubblewrap, which sandboxes
# each page, and its fonts.
# WebKit finds its helper processes where it was installed, so it is built for the folder of the program that carries
# it, /usr/local/lib/SERVICE/webkit, and works only there: SERVICE is nappletd, for Noodle Server Applet, or nbrowserd,
# for Noodle Server Browser.
# Usage: build-webkit.sh SERVICE OUTPUT_FOLDER [WORK_FOLDER]. Needs, as Ubuntu names them, what
# .github/workflows/server-webkit.yml installs. WORK_FOLDER/sources gets WebKit's release and, on Debian or Ubuntu
# with deb-src, each bundled library's source package, which the release packs beside it.
# CI builds this once for what it is built from (scripts/prebuilt.py) and releases fetch it. Bumping this revision
# rebuilds it unchanged, on the libraries Ubuntu has fixed since. Revision 1.
set -euo pipefail
webkit=2.54.6
webkit_sha256=4f13364740c9fb2d406fb838f5d0369cfc7e9e8037fee5f42b3c7283ac36ffcb
case "${1:-}" in
    nappletd | nbrowserd) prefix=/usr/local/lib/$1/webkit ;;
    *) echo "Usage: build-webkit.sh nappletd|nbrowserd OUTPUT_FOLDER [WORK_FOLDER]" >&2; exit 1 ;;
esac

here=$(cd "$(dirname "$0")" && pwd)
output=$(mkdir -p "$2" && cd "$2" && pwd)
work=${3:-$(mktemp -d)}
work=$(mkdir -p "$work" && cd "$work" && pwd)
log() { "$@" >>"$work/build.log" 2>&1 || { tail -60 "$work/build.log" >&2; exit 1; }; }
cd "$work"

[ -f "wpewebkit-$webkit.tar.xz" ] || curl -fsSLO "https://wpewebkit.org/releases/wpewebkit-$webkit.tar.xz"
echo "$webkit_sha256  wpewebkit-$webkit.tar.xz" | sha256sum -c --quiet
rm -rf "wpewebkit-$webkit" build stage && tar -xf "wpewebkit-$webkit.tar.xz"

# What a page needs on a server, headless: JavaScript with its JIT, WebAssembly, WebGL, media through GStreamer and
# Web Audio. Not the platforms for a screen, nor what only someone at one uses.
log cmake -S "wpewebkit-$webkit" -B build -G Ninja -DPORT=WPE -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_LIBEXECDIR=lib \
    -DENABLE_WPE_PLATFORM=ON -DENABLE_WPE_PLATFORM_HEADLESS=ON -DENABLE_WPE_PLATFORM_DRM=OFF -DENABLE_WPE_PLATFORM_WAYLAND=OFF \
    -DENABLE_WPE_LEGACY_API=OFF -DENABLE_DOCUMENTATION=OFF -DENABLE_INTROSPECTION=OFF -DENABLE_MINIBROWSER=OFF \
    -DENABLE_SPEECH_SYNTHESIS=OFF -DENABLE_WEB_RTC=OFF -DENABLE_SPELLCHECK=OFF -DENABLE_WEBDRIVER=OFF -DUSE_ATK=OFF \
    -DUSE_FLITE=OFF -DUSE_LIBBACKTRACE=OFF -DUSE_SYSTEM_SYSPROF_CAPTURE=OFF
log ninja -C build -j"$(nproc)"
DESTDIR="$work/stage" log cmake --install build
rm -rf "$output/webkit" && mkdir -p "$output" && mv "$work/stage$prefix" "$output/webkit"
out=$output/webkit
# Its headers and pkg-config files stay, for the program to build against; the release leaves them out.
rm -rf "$out/bin"

# The GStreamer plugins pages play media and sound through, from the system's GStreamer: decoders free of patent
# licences only, and fakeaudiosink, which pages play into, as nobody listens on a server. The program points GStreamer
# here, so the system's own plugins are never mixed with these.
triplet=$(gcc -dumpmachine)
plugins=/usr/lib/$triplet/gstreamer-1.0
mkdir -p "$out/lib/gstreamer-1.0" "$out/libexec" "$out/lib/gio/modules"
for plugin in coreelements app audioconvert audioresample audiomixer playback typefindfunctions videoconvertscale volume \
    ogg opus vorbis theora rawparse pbtypes subparse isomp4 matroska vpx wavparse audioparsers autodetect flac mpg123 \
    id3demux apetag debugutilsbad videoparsersbad opengl; do
    install -m 644 "$plugins/libgst$plugin.so" "$out/lib/gstreamer-1.0/"
done
install -m 755 "/usr/lib/$triplet/gstreamer1.0/gstreamer-1.0/gst-plugin-scanner" "$out/libexec/"
# HTTPS for the network process, from glib-networking.
install -m 644 "/usr/lib/$triplet/gio/modules/libgiognutls.so" "$out/lib/gio/modules/"

# The machine's graphics drivers must match its kernel and GPU, so they and what loads them stay its own.
. "$here/../../scripts/bundle-libraries.sh"
: > "$work/source-packages.txt"
programs=("$out"/lib/libWPEWebKit-2.0.so.* "$out"/lib/wpe-webkit-2.0/WPE*Process "$out"/lib/wpe-webkit-2.0/injected-bundle/*.so \
    "$out"/lib/gstreamer-1.0/*.so "$out"/lib/gio/modules/*.so "$out/libexec/gst-plugin-scanner")
BUNDLE_SEARCH=$out/lib BUNDLE_OWN=$out BUNDLE_SYSTEM='^lib(EGL|GL|GLX|GLESv2|GLdispatch|OpenGL|gbm|drm|glapi|vulkan)[._]' \
    bundle_libraries "$out/lib" "$out/licenses" "$work/source-packages.txt" "${programs[@]}"
for package in gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-gl libgstreamer1.0-0 \
    glib-networking; do
    cp -L "/usr/share/doc/$package/copyright" "$out/licenses/$package.txt"
    dpkg-query -W -f='${source:Package}=${source:Version}\n' "$package" >> "$work/source-packages.txt"
done
# WebKit's own licences, and those of what it builds in, as Skia, each by where it is in WebKit's source.
(cd "wpewebkit-$webkit" && find Source -type f \( -name 'LICENSE*' -o -name 'COPYING*' \) | sort | while read -r file; do
    cp "$file" "$out/licenses/webkit-$(echo "${file#Source/}" | tr / -)"
done)

# As WebKit's LGPL, and that of libraries such as GStreamer, asks: WebKit's release and each bundled library's source
# package, taken now, while Ubuntu still lists the version bundled.
rm -rf "$work/sources" && mkdir -p "$work/sources"
cp "wpewebkit-$webkit.tar.xz" "$work/sources/"
if command -v apt-get >/dev/null; then
    sort -u "$work/source-packages.txt" | (cd "$work/sources" && xargs -r apt-get source --download-only -qq)
fi
du -sh "$out"
