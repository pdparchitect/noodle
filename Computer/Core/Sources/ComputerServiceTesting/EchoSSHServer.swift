// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// Enough of an SSH server for tests of a client, on the loopback address: sign-in, a shell that echoes what it is sent
/// and ends on `exit`, and SFTP over a folder when given one. Never shipped.
public final class EchoSSHServer: @unchecked Sendable {
    public let channel: Channel
    public let hostKeyLine: String
    public var port: Int { channel.localAddress!.port! }

    private init(channel: Channel, hostKeyLine: String) { self.channel = channel; self.hostKeyLine = hostKeyLine }

    /// `files`, when given, is the folder its SFTP serves; `onRead` runs before it answers each read.
    public static func start(password: String? = nil, files: URL? = nil, onRead: (@Sendable () -> Void)? = nil) async throws -> EchoSSHServer {
        let hostKey = NIOSSHPrivateKey(ed25519Key: .init())
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: Auth(password: password))
                    try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .server(configuration), allocator: channel.allocator) { child, _ in
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(Echo(files: files, onRead: onRead))
                        }.flatMap { child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true) }
                    })
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        return EchoSSHServer(channel: channel, hostKeyLine: String(openSSHPublicKey: hostKey.publicKey))
    }

    private final class Auth: NIOSSHServerUserAuthenticationDelegate, @unchecked Sendable {
        let password: String?
        init(password: String?) { self.password = password }
        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { password == nil ? .all : .password }
        func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            switch (password, request.request) {
            case (nil, _): responsePromise.succeed(.success)
            case (let expected?, .password(let offered)) where offered.password == expected: responsePromise.succeed(.success)
            default: responsePromise.succeed(.failure)
            }
        }
    }

    private final class Echo: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = SSHChannelData
        let files: URL?
        var sftp: TestSFTPServer?
        let onRead: (@Sendable () -> Void)?
        init(files: URL?, onRead: (@Sendable () -> Void)?) { self.files = files; self.onRead = onRead }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            switch event {
            case let terminal as SSHChannelRequestEvent.PseudoTerminalRequest:
                if terminal.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            case let shell as SSHChannelRequestEvent.ShellRequest:
                if shell.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            case let subsystem as SSHChannelRequestEvent.SubsystemRequest where subsystem.subsystem == "sftp" && files != nil:
                sftp = TestSFTPServer(root: files!, onRead: onRead)
                if subsystem.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            default: context.fireUserInboundEventTriggered(event)
            }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard case .byteBuffer(var buffer) = unwrapInboundIn(data).data, let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
            if let sftp {
                for reply in sftp.receive(Data(bytes)) {
                    context.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: reply)))), promise: nil)
                }
                return
            }
            context.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes)))), promise: nil)
            if String(decoding: bytes, as: UTF8.self).contains("exit\n") { context.close(promise: nil) }
        }
    }
}
