// The relay needs the Surface video module, which only Apple platforms have so far.
#if canImport(Surface)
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
#endif
