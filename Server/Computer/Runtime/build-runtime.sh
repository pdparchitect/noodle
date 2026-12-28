#!/bin/bash
# Builds what ncomputerd runs computers on, from pinned upstream sources, into OUTPUT_FOLDER: QEMU and qemu-img, swtpm
# for Windows' TPM, the firmware Windows starts on, and on Arm Cloud Hypervisor for Linux computers and, in macos/,
# reims' QEMU, reims-ctl and Ambrosia's firmware for macOS computers, with the libraries they link that a Linux machine
# may lack and every licence. ncomputerd finds it in runtime/ beside itself.
# For this machine's processor: on Arm the firmware is ours (../Firmware); on x86_64 it is the OVMF QEMU's release
# carries, built with TPM 2 from the edk2 in the same tarball.
# Usage: build-runtime.sh OUTPUT_FOLDER [WORK_FOLDER]. Needs, as Ubuntu names them: build-essential,
# git, curl, xz-utils, python3-venv, ninja-build, flex, bison, pkg-config, autoconf, automake, libtool, patchelf,
# libglib2.0-dev, libpixman-1-dev, libslirp-dev, libfdt-dev, zlib1g-dev, libjson-glib-dev, libtasn1-6-dev, libssl-dev, bzip2, and on Arm
# what the firmware needs, and for macOS rustup and what reims' scripts/install-ctl.sh installs on Ubuntu.
# On Debian or Ubuntu, each library's licence comes from its package. WORK_FOLDER/sources gets the source of what it
# carries that others wrote, which the release packs beside it; on Debian or Ubuntu with deb-src, each library's too.
# CI builds this once for what it is built from (scripts/prebuilt.py) and releases fetch it. Bumping this revision
# rebuilds it unchanged, on the libraries Ubuntu has fixed since. Revision 1.
set -euo pipefail
qemu=11.1.4
qemu_sha256=2ec793f6eb71425797906837e05f7539df2ba580810d5bcfcbb06f2dc9b07458
libtpms=v0.10.3 libtpms_commit=e09759c53e2184f5a4865f21aa03ef7036e29bbb
swtpm=v0.10.2 swtpm_commit=32b5a0575991a73398de9749d63cafd847008af2
hypervisor=v55.0
hypervisor_sha256=446de7552dacc83bc86d1137e7ffa7c2d204cdda4850eac4f2d2666d63c0f697
# reims-vgpu, with its QEMU and reims-ctl, and the Ambrosia release reims-ctl at that commit runs.
reims_commit=633c1892302052f75f506c5177008e7c019768a4
ambrosia=0.1.5
ambrosia_sha256=46eebb6dd82b0a7890480590c6c3fddbfff159c303aaf64ddc3c5e6709f9491a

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
: > "$work/source-packages.txt"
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

# The libraries PROGRAMS link into LIBRARIES, but for the C library and the compiler's runtime, which every Linux
# machine has. Each program and library looks in LIBRARIES first.
bundle() {
    local libraries=$1 library name package; shift
    mkdir -p "$libraries"
    for library in $(LD_LIBRARY_PATH=$prefix/lib:$prefix/lib/swtpm ldd "$@" |
                     awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u); do
        name=$(basename "$library")
        case "$name" in
            libc.so.* | libm.so.* | libdl.so.* | libpthread.so.* | librt.so.* | libresolv.so.* | libutil.so.* | ld-linux* | \
                libstdc++.so.* | libgcc_s.so.*) continue ;;
        esac
        install -m 644 "$(readlink -f "$library")" "$libraries/$name"
        case "$library" in "$prefix"/*) continue ;; esac
        if command -v dpkg-query >/dev/null; then
            package=$(dpkg-query -S "$(readlink -f "$library")" | sed -n '1s/:.*//p')
            cp -L "/usr/share/doc/$package/copyright" "$output/licenses/$package.txt"
            dpkg-query -W -f='${source:Package}=${source:Version}\n' "$package" >> "$work/source-packages.txt"
        fi
    done
    for program in "$@"; do patchelf --force-rpath --set-rpath "\$ORIGIN/$(realpath --relative-to="$(dirname "$program")" "$libraries")" "$program"; done
    for library in "$libraries"/*; do [ -e "$library" ] && patchelf --force-rpath --set-rpath '$ORIGIN' "$library"; done
    strip "$@" "$libraries"/* 2>/dev/null || true
}
bundle "$output/lib" "$output"/bin/{"$system",qemu-img,swtpm}

cp "qemu-$qemu/COPYING" "$output/licenses/qemu.txt"
cp "$libtpms_src/LICENSE" "$output/licenses/libtpms.txt"
cp "$swtpm_src/LICENSE" "$output/licenses/swtpm.txt"
if [ "$target" = aarch64 ]; then
    for licence in Apache-2.0 BSD-3-Clause; do
        curl -fsSL "https://raw.githubusercontent.com/cloud-hypervisor/cloud-hypervisor/$hypervisor/LICENSES/$licence.txt" \
            -o "$output/licenses/cloud-hypervisor-$licence.txt"
    done
fi

if [ "$target" = aarch64 ]; then
    # macOS computers, on Apple silicon Macs running Linux: reims' QEMU, with its vmapple machine and its GPU, which
    # draws through the machine's Vulkan driver, Asahi's; reims-ctl, which restores macOS and starts it the first time;
    # and Ambrosia, the firmware it starts on. Built as reims' scripts/install-ctl.sh builds them, without a window.
    # TODO: reims-vgpu and reims-ctl statically link Rust crates whose licences are not yet gathered here (cargo-about).
    reims_src=$work/reims-vgpu
    [ -d "$reims_src/.git" ] || { log git init -q "$reims_src" && log git -C "$reims_src" remote add origin https://github.com/steelbrain/reims-vgpu.git; }
    log git -C "$reims_src" fetch -q --depth 1 origin "$reims_commit"
    log git -C "$reims_src" checkout -q --force "$reims_commit"
    log git -C "$reims_src" submodule update -q --init --depth 1 vendor/qemu
    # On Arm, C's char is unsigned, which this commit's window code does not compile for.
    log git -C "$reims_src" apply "$here/reims-vgpu.patch"
    (cd "$reims_src" && log rustup toolchain install --profile minimal "$(sed -n 's/^channel = "\(.*\)"/\1/p' rust-toolchain.toml)")
    (cd "$reims_src" && log cargo xtask dist)
    reims_build=$work/reims-qemu-build reims_stage=$work/reims-qemu-stage
    rm -rf "$reims_build" "$reims_stage" && mkdir -p "$reims_build"
    (cd "$reims_build" && PKG_CONFIG_PATH=$reims_src/target/dist-vulkan/lib/pkgconfig log "$reims_src/vendor/qemu/configure" \
        --prefix=/macos --target-list=aarch64-softmmu --enable-kvm --disable-sdl --disable-gtk --enable-slirp --enable-gnutls \
        --enable-zstd --disable-vnc-jpeg --disable-curses --enable-reims-vgpu --disable-docs --disable-tests --disable-werror \
        --disable-containers --container-command=no --disable-install-blobs && log ninja && DESTDIR=$reims_stage log ninja install)
    macos=$output/macos
    mkdir -p "$macos/bin" "$macos/share/ambrosia"
    install -m 755 "$reims_stage/macos/bin/qemu-system-aarch64" "$reims_src"/target/dist-vulkan/bin/reims-vgpu-* "$macos/bin/"
    # None of QEMU's own firmware and option ROMs: the vmapple machine starts on Ambrosia's, and its network cards
    # are given none.
    (cd "$reims_src/crates/reims-ctl" && log cargo build --release)
    install -m 755 "$reims_src/crates/reims-ctl/target/release/reims-ctl" "$macos/bin/"
    bundle "$macos/lib" "$macos/bin/qemu-system-aarch64"
    "$macos/bin/qemu-system-aarch64" -device help | grep -q '"reims-graphics-pci"' || { echo "reims' QEMU has no reims-graphics-pci" >&2; exit 1; }
    [ -f "ambrosia-$ambrosia.zip" ] || curl -fsSLO "https://github.com/steelbrain/ambrosia/releases/download/v$ambrosia/ambrosia-$ambrosia.zip"
    echo "$ambrosia_sha256  ambrosia-$ambrosia.zip" | sha256sum -c --quiet
    unzip -p "ambrosia-$ambrosia.zip" "ambrosia-$ambrosia/ambrosia.bin" > "$macos/share/ambrosia/ambrosia-$ambrosia.bin"
    cp "$reims_src/LICENSE" "$output/licenses/reims-vgpu.txt"
    cp "$reims_src/LICENSES/GPL-2.0-or-later.txt" "$output/licenses/reims-vgpu-GPL-2.0-or-later.txt"
    cp "$reims_src/LICENSES/LGPL-3.0-or-later.txt" "$output/licenses/reims-vgpu-LGPL-3.0-or-later.txt"
    # Its source, which the GPL asks to be given with it: reims-vgpu at the commit, with its QEMU and our patch.
    (cd "$reims_src" && git archive --prefix="reims-vgpu-$reims_commit/" -o "$work/reims-vgpu-$reims_commit.tar" HEAD &&
        git -C vendor/qemu archive --prefix="reims-vgpu-$reims_commit/vendor/qemu/" -o "$work/reims-qemu.tar" HEAD &&
        tar -Af "$work/reims-vgpu-$reims_commit.tar" "$work/reims-qemu.tar" && rm "$work/reims-qemu.tar" &&
        cp "$here/reims-vgpu.patch" "$work/reims-vgpu-$reims_commit.patch" && xz -f "$work/reims-vgpu-$reims_commit.tar")
fi

# As QEMU's GPL and the LGPL of libraries such as glib ask: the QEMU release, reims-vgpu's with our patch, and each
# bundled library's source package, taken now, while Ubuntu still lists the version bundled. What it builds from a
# pinned tag, and Cloud Hypervisor's own release, are named above.
rm -rf "$work/sources" && mkdir -p "$work/sources"
cp "qemu-$qemu.tar.xz" "$work/sources/"
[ "$target" != aarch64 ] || cp "$work/reims-vgpu-$reims_commit.tar.xz" "$work/reims-vgpu-$reims_commit.patch" "$work/sources/"
if command -v apt-get >/dev/null; then
    sort -u "$work/source-packages.txt" | (cd "$work/sources" && xargs -r apt-get source --download-only -qq)
fi

"$output/bin/$system" --version | head -1
"$output/bin/qemu-img" --version | head -1
"$output/bin/swtpm" --version
[ "$target" != aarch64 ] || "$output/bin/cloud-hypervisor" --version
[ "$target" != aarch64 ] || "$output/macos/bin/qemu-system-aarch64" --version | head -1
[ "$target" != aarch64 ] || "$output/macos/bin/reims-ctl" --version
