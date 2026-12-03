#!/bin/zsh
set -euo pipefail
kernel="$SRCROOT/../../Computer/Resources/Runtime/vmlinux-arm64"
if [ ! -f "$kernel" ] || [ "$(stat -f %z "$kernel")" -lt 1000000 ]; then
    echo "error: Missing Noodle Computer's runtime kernel. See Computer/README.md (git lfs pull)." >&2; exit 1
fi
[ "$(shasum -a 256 "$kernel" | awk '{print $1}')" = 08c33f0a0580e92a7ed08e4d40d593a7dd4ca738ee5906b06f329d973d37e616 ] || {
    echo "error: Noodle Computer's runtime kernel does not match its pinned checksum." >&2; exit 1
}
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/local/go/bin"
command -v go >/dev/null || { echo "error: Building the embedded Computer engine requires Go for the Linux guest file helper." >&2; exit 1; }
export GOCACHE="$DERIVED_FILE_DIR/GoCache"
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags='-s -w' \
    -o "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Runtime/noodle-files" "$SRCROOT/../../Computer/GuestFiles/main.go"
