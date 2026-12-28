// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// What uses HubLink sees the Hub's messages too, live views' wire everywhere, and on Apple platforms their video.
@_exported import HubWire
@_exported import SurfaceWire
#if canImport(Surface)
@_exported import Surface
#endif
