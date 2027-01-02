#!/bin/bash
# Builds Noodle Server for this machine's processor and packs it with its service and example
# configuration, as dist/server-VERSION/Noodle-Server-linux-ARCH.tar.gz and its checksum.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(tr -d '[:space:]' < "$root/Server/VERSION")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Server/VERSION: $version" >&2; exit 1; }
case "$(uname -m)" in
    aarch64 | arm64) arch=arm64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "Noodle Server is built for arm64 and x86_64 only." >&2; exit 1 ;;
esac

# The Swift runtime goes inside the program, so a server needs no Swift installed.
# The versions Package.resolved records, without rewriting it for what only a Mac builds.
transport="$root/.build/msquic/lib"
cmake -DDESTINATION="$transport" -DARCH="$arch" -P "$root/scripts/build-msquic.cmake"
build=(swift build -c release --package-path "$root/Server" --scratch-path "$root/.build/server-release" --force-resolved-versions
       --static-swift-stdlib)
python3 "$root/scripts/with-release-stamp.py" "${build[@]}" --product noodled
python3 "$root/scripts/with-release-stamp.py" "${build[@]}" --product noodlectl
binary="$("${build[@]}" --show-bin-path)/noodled"
"$binary" help > /dev/null
"$(dirname "$binary")/noodlectl" help > /dev/null

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/noodled"
install -m 755 "$binary" "$stage/noodled/noodled"
strip "$stage/noodled/noodled"
# Use Ubuntu Go for the helper, even when the guest tools have their own compiler.
(
    export GOROOT=/usr/lib/go-1.26 PATH="/usr/lib/go-1.26/bin:$PATH" GOTOOLCHAIN=local
    export GOMODCACHE="$stage/modules"
    # Module source directories are read-only, even in this private staging area.
    trap 'go clean -modcache' EXIT
    "$root/Server/webrtc-helper/build.sh" --download
    "$root/Server/webrtc-helper/build.sh" "$stage/noodled"
)
chmod 755 "$stage/noodled/webrtc-helper"
chmod 644 "$stage/noodled/webrtc-helper.NOTICE"
install -m 755 "$(dirname "$binary")/noodlectl" "$stage/noodled/noodlectl"
strip "$stage/noodled/noodlectl"
bash "$root/scripts/package-server-completions.sh" "$stage/noodled/noodlectl"
install -m 644 "$transport/msquic-LICENSE.txt" "$transport/openssl-LICENSE.txt" "$stage/noodled/"
# What redraws pictures: Wuffs decodes them and stb_image_write encodes them (Sources/CPictures).
install -m 644 "$root/Sources/CPictures/wuffs/LICENSE" "$stage/noodled/wuffs-LICENSE.txt"
install -m 644 "$root/Sources/CPictures/stb/LICENSE" "$stage/noodled/stb-LICENSE.txt"
install -m 644 "$root/Server/noodled.apparmor" "$root/Server/noodled.yaml" "$root/Server/noodled.service" "$root/Server/README.md" "$stage/noodled/"

out="$root/dist/server-$version"
archive="Noodle-Server-linux-$arch.tar.gz"
mkdir -p "$out"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$archive" noodled
(cd "$out" && sha256sum "$archive" > "$archive.sha256")
echo "Packed $out/$archive"
