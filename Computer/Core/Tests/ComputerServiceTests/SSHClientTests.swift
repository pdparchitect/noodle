import ComputerBridge
import ComputerCore
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import XCTest
@testable import ComputerService

/// The SSH client both hosts use, against a server in this process on the loopback address: it signs in, and a
/// client's shell carries what is typed and keeps what it shows for reading back. The Mac's own SSH tests also
/// cover its terminal window, its Files browser and SFTP.
@MainActor final class SSHClientTests: XCTestCase {
    private var server: EchoSSHServer!

    override func tearDown() async throws {
        try? await server?.channel.close()
    }

    private func start(password: String? = nil) async throws -> SSHDestination {
        server = try await EchoSSHServer.start(password: password)
        return SSHDestination(host: "127.0.0.1", port: server.port, user: "me")
    }

    func testItSignsInWithTheRightPasswordOnly() async throws {
        let destination = try await start(password: "open sesame")
        let connection = try await SSHConnection.connect(to: destination, secret: .password("open sesame"))
        XCTAssertEqual(connection.hostKey.split(separator: " ").prefix(2), server.hostKeyLine.split(separator: " ").prefix(2))
        connection.close()
        do {
            _ = try await SSHConnection.connect(to: destination, secret: .password("wrong")).close()
            XCTFail("Signed in with the wrong password")
        } catch { XCTAssertEqual(error.localizedDescription, "The server did not accept the password for me.") }
    }

    func testAClientsShellCarriesInputAndKeepsItsOutput() async throws {
        let connection = try await SSHConnection.connect(to: try await start(), secret: nil)
        defer { connection.close() }
        let shell = try await SSHClientShell.open(on: connection)
        try await shell.write(Data("hello from the bot\n".utf8))
        try await waitUntil { String(decoding: (try await shell.read(from: 0)).data ?? Data(), as: UTF8.self).contains("hello from the bot") }
        let recent = try await shell.recent(5)
        XCTAssertEqual(recent.data?.count, 5, "Only the last bytes asked for")
        let runs = await shell.runsCommand()
        XCTAssertNil(runs, "A server cannot say whether a command runs")
        try await shell.write(Data("exit\n".utf8))
        try await waitUntil { shell.exited }
    }

    private func waitUntil(_ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out")
    }
}

/// Enough of an SSH server for the client: sign-in, and a shell that echoes what it is sent and ends on `exit`.
final class EchoSSHServer: @unchecked Sendable {
    let channel: Channel
    let hostKeyLine: String
    var port: Int { channel.localAddress!.port! }

    private init(channel: Channel, hostKeyLine: String) { self.channel = channel; self.hostKeyLine = hostKeyLine }

    static func start(password: String?) async throws -> EchoSSHServer {
        let hostKey = NIOSSHPrivateKey(ed25519Key: .init())
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHServerConfiguration(hostKeys: [hostKey], userAuthDelegate: Auth(password: password))
                    try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(role: .server(configuration), allocator: channel.allocator) { child, _ in
                        child.eventLoop.makeCompletedFuture {
                            try child.pipeline.syncOperations.addHandler(Echo())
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

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            switch event {
            case let terminal as SSHChannelRequestEvent.PseudoTerminalRequest:
                if terminal.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            case let shell as SSHChannelRequestEvent.ShellRequest:
                if shell.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
            default: context.fireUserInboundEventTriggered(event)
            }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            guard case .byteBuffer(var buffer) = unwrapInboundIn(data).data, let bytes = buffer.readBytes(length: buffer.readableBytes) else { return }
            context.writeAndFlush(NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes)))), promise: nil)
            if String(decoding: bytes, as: UTF8.self).contains("exit\n") { context.close(promise: nil) }
        }
    }
}
