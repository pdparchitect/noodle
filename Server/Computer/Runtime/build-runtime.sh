#!/bin/bash
# Builds what ncomputerd runs computers on, from pinned upstream sources, into OUTPUT_FOLDER: QEMU and qemu-img, swtpm
# for Windows' TPM, Cloud Hypervisor for Linux computers, and the firmware Windows starts on (../Firmware), with the
# libraries they link that a Linux machine may lack and every licence. ncomputerd finds it in runtime/ beside itself.
# Usage: build-runtime.sh OUTPUT_FOLDER [WORK_FOLDER]. Arm only for now. Needs, as Ubuntu names them: build-essential,
# git, curl, xz-utils, python3-venv, ninja-build, flex, bison, pkg-config, autoconf, automake, libtool, patchelf,
# libglib2.0-dev, libpixman-1-dev, libslirp-dev, libfdt-dev, zlib1g-dev, libjson-glib-dev, libssl-dev, and what the
# firmware needs.
# On Debian or Ubuntu, each library's licence comes from its package.
set -euo pipefail
qemu=11.1.4
qemu_sha256=2ec793f6eb71425797906837e05f7539df2ba580810d5bcfcbb06f2dc9b07458
libtpms=v0.10.3 libtpms_commit=e09759c53e2184f5a4865f21aa03ef7036e29bbb
swtpm=v0.10.2 swtpm_commit=32b5a0575991a73398de9749d63cafd847008af2
hypervisor=v55.0
hypervisor_sha256=446de7552dacc83bc86d1137e7ffa7c2d204cdda4850eac4f2d2666d63c0f697

here=$(cd "$(dirname "$0")" && pwd)
output=$(mkdir -p "$1" && cd "$1" && pwd)
work=${2:-$(mktemp -d)}
work=$(mkdir -p "$work" && cd "$work" && pwd)
[ "$(uname -m)" = aarch64 ] || { echo "build-runtime.sh: builds the Arm runtime, on Arm" >&2; exit 1; }
prefix=$work/prefix
jobs=$(nproc)
log() { "$@" >>"$work/build.log" 2>&1 || { tail -40 "$work/build.log" >&2; exit 1; }; }

# A tag at the commit pinned for it.
fetch() {
    local url=$1 tag=$2 commit=$3 folder=$work/$(basename "$1" .git)
    [ -d "$folder" ] || git clone -q --depth 1 --branch "$tag" "$url" "$folder" 2>/dev/null
    [ "$(git -C "$folder" rev-parse HEAD)" = "$commit" ] || { echo "$url $tag is not $commit" >&2; exit 1; }
    echo "$folder"
}

cd "$work"
libtpms_src=$(fetch https://github.com/stefanberger/libtpms.git "$libtpms" "$libtpms_commit")
(cd "$libtpms_src" && log ./autogen.sh --prefix="$prefix" --with-openssl --with-tpm2 && log make -j"$jobs" && log make install)
# Only `swtpm socket` is run: none of what swtpm_setup and the CUSE device need.
swtpm_src=$(fetch https://github.com/stefanberger/swtpm.git "$swtpm" "$swtpm_commit")
(cd "$swtpm_src" && PKG_CONFIG_PATH=$prefix/lib/pkgconfig log ./autogen.sh --prefix="$prefix" --without-gnutls \
    --without-seccomp --without-cuse --without-selinux --disable-tests && log make -j"$jobs" && log make install)

# QEMU with only what ncomputerd's Windows machine uses: KVM, user networking, the TPM, its screens, and qemu-img.
[ -f "qemu-$qemu.tar.xz" ] || curl -fsSLO "https://download.qemu.org/qemu-$qemu.tar.xz"
echo "$qemu_sha256  qemu-$qemu.tar.xz" | sha256sum -c --quiet
[ -d "qemu-$qemu" ] || tar xf "qemu-$qemu.tar.xz"
mkdir -p "qemu-$qemu/build"
(cd "qemu-$qemu/build" && log ../configure --prefix="$prefix" --target-list=aarch64-softmmu --without-default-features \
    --enable-kvm --enable-slirp --enable-tpm --enable-pixman --enable-tools --enable-fdt=system --disable-docs \
    --disable-install-blobs \
    && log make -j"$jobs" && log make install)

[ -f cloud-hypervisor ] || curl -fsSL -o cloud-hypervisor \
    "https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$hypervisor/cloud-hypervisor-static-aarch64"
echo "$hypervisor_sha256  cloud-hypervisor" | sha256sum -c --quiet

rm -rf "$output" && mkdir -p "$output/bin" "$output/lib" "$output/share/qemu" "$output/licenses"
install -m 755 "$prefix/bin/qemu-system-aarch64" "$prefix/bin/qemu-img" "$prefix/bin/swtpm" "$output/bin/"
install -m 755 cloud-hypervisor "$output/bin/"
# virtio-net-pci will not start without its option ROM, though the firmware does not need it.
install -m 644 "qemu-$qemu/pc-bios/efi-virtio.rom" "$output/share/qemu/"
"$here/../Firmware/build-firmware.sh" "$output/firmware" "$work/firmware"

# The libraries they link, but for the C library and the compiler's runtime, which every Linux machine has. Each
# program and library looks in lib/ first.
for library in $(LD_LIBRARY_PATH=$prefix/lib:$prefix/lib/swtpm ldd "$output"/bin/{qemu-system-aarch64,qemu-img,swtpm} |
                 awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u); do
    name=$(basename "$library")
    case "$name" in
        libc.so.* | libm.so.* | libdl.so.* | libpthread.so.* | librt.so.* | libresolv.so.* | libutil.so.* | ld-linux* | \
            libstdc++.so.* | libgcc_s.so.*) continue ;;
    esac
    install -m 644 "$(readlink -f "$library")" "$output/lib/$name"
    case "$library" in "$prefix"/*) continue ;; esac
    if command -v dpkg-query >/dev/null; then
        package=$(dpkg-query -S "$(readlink -f "$library")" | sed -n '1s/:.*//p')
        cp -L "/usr/share/doc/$package/copyright" "$output/licenses/$package.txt"
    fi
done
for program in "$output"/bin/{qemu-system-aarch64,qemu-img,swtpm}; do patchelf --force-rpath --set-rpath '$ORIGIN/../lib' "$program"; done
for library in "$output"/lib/*; do patchelf --force-rpath --set-rpath '$ORIGIN' "$library"; done
strip "$output"/bin/{qemu-system-aarch64,qemu-img,swtpm} "$output"/lib/*

cp "qemu-$qemu/COPYING" "$output/licenses/qemu.txt"
cp "$libtpms_src/LICENSE" "$output/licenses/libtpms.txt"
cp "$swtpm_src/LICENSE" "$output/licenses/swtpm.txt"
curl -fsSL "https://raw.githubusercontent.com/cloud-hypervisor/cloud-hypervisor/$hypervisor/LICENSES/Apache-2.0.txt" \
    -o "$output/licenses/cloud-hypervisor-Apache-2.0.txt"
curl -fsSL "https://raw.githubusercontent.com/cloud-hypervisor/cloud-hypervisor/$hypervisor/LICENSES/BSD-3-Clause.txt" \
    -o "$output/licenses/cloud-hypervisor-BSD-3-Clause.txt"
cp "$work/firmware/edk2/License.txt" "$output/licenses/edk2.txt"

"$output/bin/qemu-system-aarch64" --version | head -1
"$output/bin/qemu-img" --version | head -1
"$output/bin/swtpm" --version
"$output/bin/cloud-hypervisor" --version
