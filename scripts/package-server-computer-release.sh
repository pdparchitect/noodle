#!/bin/bash
# Builds Noodle Server Computer, ncomputerd and its clients, for this machine's processor at Noodle Server's version,
# and packs it as dist/server-VERSION/Noodle-Server-Computer-linux-ARCH.tar.gz and its checksum, beside Noodle Server's.
# Packs on Debian or Ubuntu, as CI does, which says where each bundled library's licence is. On arm64,
# NOODLE_MACOS_AGENT names Noodle's agent for macOS, which only a Mac builds (swiftc -O -o noodle-agent
# Computer/Resources/Agent/NoodleAgent.swift), for macOS computers on Apple silicon Macs running Linux. The same agent
# is built here for Linux computers.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
version="$(tr -d '[:space:]' < "$root/Server/VERSION")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid Server/VERSION: $version" >&2; exit 1; }
case "$(uname -m)" in
    aarch64 | arm64) arch=arm64 ;;
    x86_64) arch=x86_64 ;;
    *) echo "Noodle Server Computer is built for arm64 and x86_64 only." >&2; exit 1 ;;
esac
# CI's container is pinned, so its packages are as old as it is. The libraries carried here are taken from them: they get
# Ubuntu's fixes since, and their exact sources, packed below, are those Ubuntu still lists.
if [[ "${CI:-}" == true && "$(id -u)" == 0 ]]; then
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y --no-install-recommends
fi
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
out="$root/dist/server-$version"
mkdir -p "$out"

# ncomputerd and its clients, Noodle Computer's agent for Windows, the kernel its Linux computers boot, and the libraries
# they link that a Linux machine may lack, in lib/ beside them with their licences. The programs look in lib/ first
# through an RPATH, which, unlike a RUNPATH, the libraries' own needs follow too. curl and libxml2, with what they
# need, come from the system as for noodled: the system's curl knows where its certificates are. So do the C library
# and the compiler's runtime. Cisco's OpenH264 is not packed: ncomputerd downloads it from Cisco.
programs=(ncomputerd ncomputerctl ncomputer)
computer_build=(swift build -c release --package-path "$root/Server/Computer" --scratch-path "$root/.build/server-computer-release"
                --force-resolved-versions --static-swift-stdlib -Xlinker -rpath -Xlinker '$ORIGIN/lib' -Xlinker --disable-new-dtags)
for program in "${programs[@]}"; do python3 "$root/scripts/with-release-stamp.py" "${computer_build[@]}" --product "$program"; done
computer_bin="$("${computer_build[@]}" --show-bin-path)"
computer="$stage/ncomputerd"
mkdir -p "$computer/lib" "$computer/licenses" "$computer/windows-guest"
for program in "${programs[@]}"; do
    install -m 755 "$computer_bin/$program" "$computer/$program"
    strip "$computer/$program"
done
# What they read beside themselves, as SwiftPM leaves each module's resources: the Linux computers' images and Windows'
# time zones among them.
cp -R "$computer_bin"/*.bundle "$computer/"
paths() { ldd "$@" | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u; }
systems="$(paths "${programs[@]/#/$computer/}" | grep -E '/lib(curl|xml2)\.so')"
[[ -n "$systems" ]] || { echo "ncomputerd no longer links curl and libxml2: check what it needs from the system." >&2; exit 1; }
system="$( { echo "$systems"; paths $systems; } | xargs -n1 basename | sort -u)"
for library in $(paths "${programs[@]/#/$computer/}"); do
    name="$(basename "$library")"
    grep -qxF "$name" <<< "$system" && continue
    case "$name" in
        libc.so.* | libm.so.* | libdl.so.* | libpthread.so.* | librt.so.* | libresolv.so.* | libutil.so.* | ld-linux* | \
            libstdc++.so.* | libgcc_s.so.*) continue ;;
    esac
    install -m 644 "$(readlink -f "$library")" "$computer/lib/$name"
    package="$(dpkg-query -S "$(readlink -f "$library")" | sed -n '1s/:.*//p' || true)"
    [[ -n "$package" ]] || { echo "No package owns $name, so its licence is unknown." >&2; exit 1; }
    cp -L "/usr/share/doc/$package/copyright" "$computer/licenses/$package.txt"
done
install -m 644 "$root/Computer/Resources/Windows/guest/"* "$computer/windows-guest/"
# Noodle's agent for Linux computers, with Ubuntu's setup of it, built with the Swift this machine has, which matches
# the Ubuntu release Linux computers install, and Swift's own libraries inside it.
mkdir -p "$computer/ubuntu-guest"
swiftc -O -static-stdlib -o "$computer/ubuntu-guest/noodle-agent" "$root/Computer/Resources/Agent/NoodleAgent.swift"
install -m 644 "$root/Computer/Resources/Linux/guest/setup.sh" "$root/Computer/Resources/Linux/guest/noodle-agent.service" "$computer/ubuntu-guest/"
# Noodle Computer's file helper, which people's Files runs in a Desktop or Shell computer, built as the Mac's is.
mkdir -p "$computer/linux-guest"
CGO_ENABLED=0 GOOS=linux GOARCH="$([[ "$arch" == arm64 ]] && echo arm64 || echo amd64)" \
    go build -trimpath -ldflags='-s -w' -o "$computer/linux-guest/noodle-files" "$root/Computer/GuestFiles/main.go"
cp "$(go env GOROOT)/LICENSE" "$computer/licenses/go.txt"
if [[ "$arch" == arm64 ]]; then
    agent="${NOODLE_MACOS_AGENT:?Set NOODLE_MACOS_AGENT to the agent for macOS, built on a Mac.}"
    # A 64-bit Mach-O program for arm64: its magic, then CPU_TYPE_ARM64, little-endian.
    [[ "$(head -c 8 "$agent" | od -An -tx1 | tr -d ' \n')" == cffaedfe0c000001 ]] || { echo "$agent is not an arm64 macOS program." >&2; exit 1; }
    mkdir -p "$computer/macos-guest"
    install -m 755 "$agent" "$computer/macos-guest/noodle-agent"
    install -m 644 "$root/Computer/Resources/macOS/guest/setup.sh" "$root/Computer/Resources/macOS/guest/org.noodle.agent.plist" "$computer/macos-guest/"
fi
install -m 644 "$root/Server/Computer/ncomputerd.service" "$root/Server/Computer/ncomputerd.yaml" \
    "$root/Server/Computer/NOTICE.md" "$root/Server/README.md" "$computer/"
# What computers run on: QEMU, swtpm, the firmware, and on Arm Cloud Hypervisor and what macOS runs on. Linux computers boot Noodle Computer's
# own kernel, pinned in ncomputerd; there is one for arm64 only. NOODLE_SERVER_COMPUTER_RUNTIME names the runtime CI
# built once and published (scripts/prebuilt.py fetch): runtime/, and the sources/ its build gathered. Without it, it
# is built here.
if [[ -n "${NOODLE_SERVER_COMPUTER_RUNTIME:-}" ]]; then
    runtime_sources="$NOODLE_SERVER_COMPUTER_RUNTIME/sources"
    cp -R "$NOODLE_SERVER_COMPUTER_RUNTIME/runtime" "$computer/runtime"
else
    runtime_sources="$root/.build/server-computer-runtime/sources"
    "$root/Server/Computer/Runtime/build-runtime.sh" "$computer/runtime" "$root/.build/server-computer-runtime"
fi
if [[ "$arch" == arm64 ]]; then
    kernel="$root/Computer/Resources/Runtime/vmlinux-arm64"
    pinned="$(grep -o 'pinnedKernel = "[0-9a-f]*"' "$root/Server/Computer/Sources/NComputerKit/CloudHypervisorContainers.swift" | grep -o '[0-9a-f]\{64\}')"
    echo "$pinned  $kernel" | sha256sum -c
    install -m 644 "$kernel" "$computer/"
fi
for program in "${programs[@]}"; do "$computer/$program" --help > /dev/null; done
bash "$root/scripts/package-server-completions.sh" "$computer/ncomputerctl"

computer_archive="Noodle-Server-Computer-linux-$arch.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$computer_archive" ncomputerd
(cd "$out" && sha256sum "$computer_archive" > "$computer_archive.sha256")
echo "Packed $out/$computer_archive"

# The source of everything it carries that others wrote, beside it, as the LGPL of libraries such as glib asks: what
# the runtime's build gathered (Server/Computer/Runtime), and each Ubuntu source package of the libraries ncomputerd links.
sources="$stage/ncomputerd-sources"
mkdir -p "$sources"
cp "$runtime_sources"/* "$sources/"
for library in "$computer"/lib/*; do
    [[ -e "$library" ]] || continue
    package="$(dpkg-query -S "*/$(basename "$library")" 2>/dev/null | sed -n '1s/:.*//p' || true)"
    [[ -n "$package" ]] || continue
    dpkg-query -W -f='${source:Package}=${source:Version}\n' "$package"
done | sort -u | (cd "$sources" && xargs -r apt-get source --download-only -qq)
sources_archive="Noodle-Server-Computer-linux-$arch-sources.tar.gz"
tar -C "$stage" --owner=0 --group=0 --numeric-owner -czf "$out/$sources_archive" ncomputerd-sources
(cd "$out" && sha256sum "$sources_archive" > "$sources_archive.sha256")
echo "Packed $out/$sources_archive"
