#!/usr/bin/env bash
# Copyright 2027 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2
#
# Run build.sh --download with Ubuntu Go and a private GOMODCACHE, then
# build.sh OUT [arm64|amd64] offline with that same cache. The second step
# tests on the host and emits webrtc-helper and webrtc-helper.NOTICE.
set -euo pipefail
export LC_ALL=C GOTOOLCHAIN=local GOENV=off GOWORK=off GOFLAGS= CGO_ENABLED=0 GOTELEMETRY=off
unset GOARCH GOOS
if [[ $# == 1 && $1 == --download ]]; then
    cd "$(dirname "$0")"
    # Never repair absent or changed pins while preparing a release.
    temp=$(mktemp -d)
    trap 'rm -rf -- "$temp"' EXIT
    cp go.mod go.sum "$temp/"
    (cd "$temp" && go mod download && go mod verify)
    cmp go.mod "$temp/go.mod"
    cmp go.sum "$temp/go.sum"
    exit
fi
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "usage: $0 --download | OUT [arm64|amd64]" >&2
    exit 2
fi
out=$(realpath -m -- "$1")
cd "$(dirname "$0")"
export GOPROXY=off GOVCS='*:off'
arch=${2:-$(go env GOHOSTARCH)}
case "$arch" in
    arm64|amd64) ;;
    *) echo "Unsupported webrtc-helper architecture" >&2; exit 2 ;;
esac
go mod verify
go test -mod=readonly -buildvcs=false -trimpath -count=1 -timeout=45s ./...
mkdir -p "$out"
GOOS=linux GOARCH="$arch" go build -mod=readonly -buildvcs=false -trimpath -ldflags='-s -w' -o "$out/webrtc-helper" .
GOOS=linux GOARCH="$arch" ./notices.sh > "$out/webrtc-helper.NOTICE"
