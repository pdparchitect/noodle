#!/bin/sh
# Copyright 2026 Petko D. Petkov (pdp)
# SPDX-License-Identifier: FSL-1.1-ALv2
set -eu
flags=$(pkg-config --cflags wpe-webkit-2.0)
cc -O2 -fPIC -shared $flags "$1" -o "$2"
