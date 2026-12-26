#!/bin/bash
# Builds the firmware ncomputerd runs Windows with: edk2's ArmVirtQemu at a pinned release, with TPM 2 and Secure Boot
# as Windows 11 needs, and our patch letting its framebuffer (ramfb) start at 1280x800 or the computer's preferred size.
# Usage: build-firmware.sh OUTPUT_FOLDER [WORK_FOLDER]. Needs git, gcc, make, python3, uuid headers and iasl (acpica).
# Writes QEMU_EFI.fd and QEMU_VARS.fd, padded to the 64 MB QEMU's virt machine takes, and SHA256SUMS.
# Not edk2-stable202611: it stopped mapping the TPM before the TPM's early driver reads it, which faults at start on a
# machine with a TPM, as every Windows computer has (#431). edk2 fixed it after that release (18200168f3); move past
# 202608 once a release has the fix.
set -euo pipefail
release=edk2-stable202608
commit=2970e5699ba6267f3384ffab20f96647578aebc8
here=$(cd "$(dirname "$0")" && pwd)
output=$(mkdir -p "$1" && cd "$1" && pwd)
work=${2:-$(mktemp -d)}
command -v iasl >/dev/null || { echo "build-firmware.sh: needs iasl, from acpica (acpica-tools)" >&2; exit 1; }

if [ ! -d "$work/edk2" ]; then
    git clone -q --depth 1 --branch "$release" https://github.com/tianocore/edk2.git "$work/edk2"
    git -C "$work/edk2" submodule update -q --init --depth 1
fi
[ "$(git -C "$work/edk2" rev-parse HEAD)" = "$commit" ] || { echo "build-firmware.sh: $release is not $commit" >&2; exit 1; }
cd "$work/edk2"
git checkout -q -- OvmfPkg/QemuRamfbDxe
git apply "$here/edk2-ramfb-resolution.patch"

export WORKSPACE=$PWD PACKAGES_PATH=$PWD
make -C BaseTools -j"$(nproc)" >"$work/basetools.log" 2>&1 || { tail -20 "$work/basetools.log" >&2; exit 1; }
# edksetup.sh reads the arguments of whatever sources it: it gets none.
set --
set +u; source ./edksetup.sh >/dev/null; set -u
# A native build needs no cross compiler; elsewhere, GCC_AARCH64_PREFIX names one, as aarch64-linux-gnu-.
build -a AARCH64 -t GCC -p ArmVirtPkg/ArmVirtQemu.dsc -b RELEASE -D TPM2_ENABLE=TRUE -D SECURE_BOOT_ENABLE=TRUE \
    -n "$(nproc)" >"$work/build.log" 2>&1 || { tail -30 "$work/build.log" >&2; exit 1; }

built=Build/ArmVirtQemu-AArch64/RELEASE_GCC/FV
for name in QEMU_EFI QEMU_VARS; do
    cp "$built/$name.fd" "$output/$name.fd"
    truncate -s 64M "$output/$name.fd"
done
(cd "$output" && sha256sum QEMU_EFI.fd QEMU_VARS.fd > SHA256SUMS)
echo "$release with edk2-ramfb-resolution.patch: $output"
cat "$output/SHA256SUMS"
