// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import HubCore
import HubLink
import SurfaceWire

/// A live view a companion streams to the Hub, relayed as it comes: Noodle Computer, Browser or Applet on a
/// Mac, ncomputerd on Linux.
public struct SurfaceLiveView: HubLiveView {
    let socket: SurfaceSocket

    public init(socket: SurfaceSocket) { self.socket = socket }

    public func relay(to stream: any LinkServerStream) { LinkSurface.relay(socket, to: stream) }
}
