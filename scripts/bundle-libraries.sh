# Sourced by the builds of what Noodle Server's downloads carry (Server/Computer/Runtime, Server/Applet/WebKit).
#
# bundle_libraries LIBRARIES LICENSES SOURCES PROGRAM...
# Copies the libraries PROGRAMS link into LIBRARIES, but for the C library and the compiler's runtime, which every
# Linux machine has, and what BUNDLE_SYSTEM names. Each program and library then looks in LIBRARIES first, through an
# RPATH, which, unlike a RUNPATH, the libraries' own needs follow too. On Debian or Ubuntu each library's licence goes
# into LICENSES, and its source package into the file SOURCES, for the build to fetch while Ubuntu still lists it.
#   BUNDLE_SEARCH  where else ldd looks, as LD_LIBRARY_PATH, such as the build's own prefix.
#   BUNDLE_OWN     a folder whose libraries the build made, whose licences it gathers itself.
#   BUNDLE_SYSTEM  an extended regular expression of library names left to the system, such as its graphics drivers.
bundle_libraries() {
    local libraries=$1 licenses=$2 sources=$3 library name package; shift 3
    mkdir -p "$libraries" "$licenses"
    for library in $(LD_LIBRARY_PATH=${BUNDLE_SEARCH:-} ldd "$@" | awk '$2 == "=>" && $3 ~ /^\// { print $3 }' | sort -u); do
        name=$(basename "$library")
        case "$name" in
            libc.so.* | libm.so.* | libdl.so.* | libpthread.so.* | librt.so.* | libresolv.so.* | libutil.so.* | ld-linux* | \
                libstdc++.so.* | libgcc_s.so.*) continue ;;
        esac
        if [ -n "${BUNDLE_SYSTEM:-}" ] && [[ "$name" =~ $BUNDLE_SYSTEM ]]; then continue; fi
        [ "$(readlink -f "$library")" -ef "$libraries/$name" ] || install -m 644 "$(readlink -f "$library")" "$libraries/$name"
        if [ -n "${BUNDLE_OWN:-}" ]; then case "$library" in "$BUNDLE_OWN"/*) continue ;; esac; fi
        if command -v dpkg-query >/dev/null; then
            package=$(dpkg-query -S "$(readlink -f "$library")" | sed -n '1s/:.*//p')
            cp -L "/usr/share/doc/$package/copyright" "$licenses/$package.txt"
            dpkg-query -W -f='${source:Package}=${source:Version}\n' "$package" >> "$sources"
        fi
    done
    for program in "$@"; do patchelf --force-rpath --set-rpath "\$ORIGIN/$(realpath --relative-to="$(dirname "$program")" "$libraries")" "$program"; done
    for library in "$libraries"/*; do [ -f "$library" ] && patchelf --force-rpath --set-rpath '$ORIGIN' "$library"; done
    strip "$@" "$libraries"/* 2>/dev/null || true
}
