#!/bin/bash
# Builds what ncomputerd runs computers on, from pinned upstream sources, into OUTPUT_FOLDER: QEMU and qemu-img, swtpm
# for Windows' TPM, the firmware Windows starts on, and on Arm Cloud Hypervisor for Linux computers, with the libraries
# they link that a Linux machine may lack and every licence. ncomputerd finds it in runtime/ beside itself.
# For this machine's processor: on Arm the firmware is ours (../Firmware); on x86_64 it is the OVMF QEMU's release
# carries, built with TPM 2 from the edk2 in the same tarball.
# Usage: build-runtime.sh OUTPUT_FOLDER [WORK_FOLDER]. Needs, as Ubuntu names them: build-essential,
# git, curl, xz-utils, python3-venv, ninja-build, flex, bison, pkg-config, autoconf, automake, libtool, patchelf,
# libglib2.0-dev, libpixman-1-dev, libslirp-dev, libfdt-dev, zlib1g-dev, libjson-glib-dev, libtasn1-6-dev, libssl-dev, bzip2, and on Arm
# what the firmware needs.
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
target=$(uname -m)
case "$target" in
    aarch64 | x86_64) ;;
    *) echo "build-runtime.sh: builds for aarch64 and x86_64 only" >&2; exit 1 ;;
esac
system=qemu-system-$target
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
(cd "qemu-$qemu/build" && log ../configure --prefix="$prefix" --target-list="$target-softmmu" --without-default-features \
    --enable-kvm --enable-slirp --enable-tpm --enable-pixman --enable-tools --enable-fdt=system --disable-docs \
    --disable-install-blobs \
    && log make -j"$jobs" && log make install)

rm -rf "$output" && mkdir -p "$output/bin" "$output/lib" "$output/share/qemu" "$output/firmware" "$output/licenses"
install -m 755 "$prefix/bin/$system" "$prefix/bin/qemu-img" "$prefix/bin/swtpm" "$output/bin/"
# Devices will not start without their option ROMs, though the firmware does not need them: virtio-net-pci's, and on a
# PC the VGA adapter's and the one KVM's APIC loads.
roms=(efi-virtio.rom)
[ "$target" = aarch64 ] || roms+=(vgabios-stdvga.bin kvmvapic.bin)
for rom in "${roms[@]}"; do install -m 644 "qemu-$qemu/pc-bios/$rom" "$output/share/qemu/"; done
if [ "$target" = aarch64 ]; then
    # Linux computers run on Arm alone for now.
    [ -f cloud-hypervisor ] || curl -fsSL -o cloud-hypervisor \
        "https://github.com/cloud-hypervisor/cloud-hypervisor/releases/download/$hypervisor/cloud-hypervisor-static-aarch64"
    echo "$hypervisor_sha256  cloud-hypervisor" | sha256sum -c --quiet
    install -m 755 cloud-hypervisor "$output/bin/"
    "$here/../Firmware/build-firmware.sh" "$output/firmware" "$work/firmware"
    cp "$work/firmware/edk2/License.txt" "$output/licenses/edk2.txt"
else
    bzip2 -dc "qemu-$qemu/pc-bios/edk2-x86_64-code.fd.bz2" > "$output/firmware/QEMU_EFI.fd"
    bzip2 -dc "qemu-$qemu/pc-bios/edk2-i386-vars.fd.bz2" > "$output/firmware/QEMU_VARS.fd"
    cp "qemu-$qemu/pc-bios/edk2-licenses.txt" "$output/licenses/edk2.txt"
fi

# The libraries they link, but for the C library and the compiler's runtime, which every Linux machine has. Each
# program and library looks in lib/ first.
for library in $(LD_LIBRARY_PATH=$prefix/lib:$prefix/lib/swtpm ldd "$output"/bin/{"$system",qemu-img,swtpm} |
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
for program in "$output"/bin/{"$system",qemu-img,swtpm}; do patchelf --force-rpath --set-rpath '$ORIGIN/../lib' "$program"; done
for library in "$output"/lib/*; do patchelf --force-rpath --set-rpath '$ORIGIN' "$library"; done
strip "$output"/bin/{"$system",qemu-img,swtpm} "$output"/lib/*

cp "qemu-$qemu/COPYING" "$output/licenses/qemu.txt"
cp "$libtpms_src/LICENSE" "$output/licenses/libtpms.txt"
cp "$swtpm_src/LICENSE" "$output/licenses/swtpm.txt"
if [ "$target" = aarch64 ]; then
    for licence in Apache-2.0 BSD-3-Clause; do
        curl -fsSL "https://raw.githubusercontent.com/cloud-hypervisor/cloud-hypervisor/$hypervisor/LICENSES/$licence.txt" \
            -o "$output/licenses/cloud-hypervisor-$licence.txt"
    done
fi

"$output/bin/$system" --version | head -1
"$output/bin/qemu-img" --version | head -1
"$output/bin/swtpm" --version
[ "$target" != aarch64 ] || "$output/bin/cloud-hypervisor" --version
