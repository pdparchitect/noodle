#!/usr/bin/env bash
# Copyright 2027 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2
# List the modules linked for this target from the verified, offline build.
set -euo pipefail
cd "$(dirname "$0")"
printf 'webrtc-helper third-party notices\n\nGo runtime and standard library\n'
cat Go-LICENSE
go list -mod=readonly -buildvcs=false -deps -f '{{with .Module}}{{if not .Main}}{{.Path}} {{.Version}} {{.Dir}}{{end}}{{end}}' . |
    LC_ALL=C sort -u |
    while read -r module version dir; do
        [[ -n "$module" ]] || continue
        printf '\n%s %s\n' "$module" "$version"
        cat "$dir/LICENSE"
        if [[ -f "$dir/PATENTS" ]]; then
            cat "$dir/PATENTS"
        fi
    done
