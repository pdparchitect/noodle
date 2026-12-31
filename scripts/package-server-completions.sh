#!/bin/bash
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2
# Pack only the scripts produced by the binary being shipped.
set -euo pipefail
binary=$1
name=$(basename "$binary")
share="$(dirname "$binary")/share"
mkdir -p "$share/bash-completion/completions" "$share/zsh/site-functions" "$share/fish/vendor_completions.d"
"$binary" completion bash > "$share/bash-completion/completions/$name"
"$binary" completion zsh > "$share/zsh/site-functions/_$name"
"$binary" completion fish > "$share/fish/vendor_completions.d/$name.fish"
