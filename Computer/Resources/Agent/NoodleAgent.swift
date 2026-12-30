// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

// Noodle's agent in a macOS or Linux computer: the Windows agent's protocol (Resources/Windows/guest/NoodleAgent.cs),
// frame for frame, so the host's WindowsAgent serves all three. Each system's setup.sh (Resources/macOS/guest,
// Resources/Linux/guest) puts it in place when the base is made, and it starts at every sign-in, in the user's session,
// so what bots run can open windows: launchd starts it on macOS, the account's systemd on Linux.
//
// On Linux it reaches ncomputerd through the virtio-serial port org.noodle.agent, as Windows' agent does, whose other
// end is the computer's run/agent.sock.
// On macOS it reaches ncomputerd over TCP to 10.0.3.100:7000: a network card of its own that QEMU forwards to the
// computer's run/agent.sock (guestfwd) and that reaches nothing else. macOS has drivers for virtio's console and
// sockets, but neither starts on QEMU's devices (Phase 0, 2026-12-26), so the network is the way.
// TODO: Move to virtio-vsock or a virtio console once macOS's AppleVirtIOConsole or AppleVirtIOSocket attach to QEMU's
// devices; they hang before they register.
// TODO: All guest connections share QEMU's one stream to the host, so the agent keeps exactly one; a second agent
// running at once would garble both.
//
// Frame: u32 length (of everything after it), u8 type, u32 channel, payload; little-endian. Types as in the Windows
// agent: 1 exec {cmd, pty, cols, rows, cwd}, 2 stdin, 3 resize, 4 close stdin, 5 kill, 10 list, 11 read, 12/14/15/23
// write begin/data/end/cancel, 16 delete, 17 mkdir, 18 stat, 19 rename, 22 copy, 20 shut down, 24 restart, 21 ping;
// back: 100 hello, 101 stdout, 103 stderr, 102 exit, 110 result, 111 error, 112 data, 113 end of data.
//
// Built with: swiftc -O -o noodle-agent NoodleAgent.swift
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

let version = "1"
#if os(Linux)
let port = "/dev/virtio-ports/org.noodle.agent"
/// The account's login shell, which commands run in, as a terminal's do.
let shell = "/bin/bash"
#else
let hostAddress = "10.0.3.100"
let hostPort: UInt16 = 7000
let shell = "/bin/zsh"
#endif

/// Sends `pid` a signal, from where nothing named kill hides the system's.
func deliver(_ signal: Int32, to pid: pid_t) { _ = kill(pid, signal) }

final class Agent: @unchecked Sendable {
    private var socket: Int32 = -1
    private let writeLock = NSLock()
    private let stateLock = NSLock()
    private var sessions: [UInt32: Session] = [:]
    private var uploads: [UInt32: Upload] = [:]
    private var lastReason: String?
    private let files = DispatchQueue(label: "files", attributes: .concurrent)
    #if os(macOS)
    private let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/NoodleAgent.log")
    #endif

    final class Upload { let path: String; let temporary: String; let handle: FileHandle
        init(path: String, temporary: String, handle: FileHandle) { self.path = path; self.temporary = temporary; self.handle = handle } }

    func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        while true {
            do {
                socket = try connect()
                log("connected")
                hello()
                try readLoop()
            } catch {
                log("\(error)")
                lastReason = "\(error)"
            }
            if socket >= 0 { close(socket); socket = -1 }
            sleep(2)
        }
    }

    func log(_ text: String) {
        #if os(Linux)
        // The account's journal keeps what its services say.
        FileHandle.standardError.write(Data((text + "\n").utf8))
        #else
        let line = ISO8601DateFormatter().string(from: Date()) + " " + text + "\n"
        if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 1 << 20 {
            try? FileManager.default.removeItem(at: logURL)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
        #endif
    }

    #if os(Linux)
    /// The port is there once its driver starts; reads end when ncomputerd lets go of its end, and the agent opens it
    /// again. Only one program may have it open.
    private func connect() throws -> Int32 {
        let fd = open(port, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { throw AgentError("open \(port): \(String(cString: strerror(errno)!))") }
        return fd
    }
    #else
    private func connect() throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentError("socket: \(errno)") }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = hostPort.bigEndian
        inet_pton(AF_INET, hostAddress, &address.sin_addr)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0 else { let code = errno; close(fd); throw AgentError("connect \(hostAddress):\(hostPort): \(String(cString: strerror(code)!))") }
        var on: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &on, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }
    #endif

    func hello() {
        #if os(macOS)
        let computer = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #else
        let computer = ProcessInfo.processInfo.hostName
        #endif
        var said: [String: Any] = ["agent": version, "computer": computer,
                                   "user": NSUserName(), "home": NSHomeDirectory()]
        if let lastReason { said["reason"] = lastReason }
        send(100, 0, (try? JSONSerialization.data(withJSONObject: said)) ?? Data())
    }

    func send(_ type: UInt8, _ channel: UInt32, _ payload: Data = Data()) {
        var frame = Data(capacity: 9 + payload.count)
        withUnsafeBytes(of: UInt32(5 + payload.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(type)
        withUnsafeBytes(of: channel.littleEndian) { frame.append(contentsOf: $0) }
        frame.append(payload)
        writeLock.lock(); defer { writeLock.unlock() }
        frame.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(socket, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { if errno == EINTR { continue }; return }
                offset += written
            }
        }
    }

    func error(_ channel: UInt32, _ error: Error) { send(111, channel, Data("\(error)".utf8)) }
    func result(_ channel: UInt32, _ value: Any) {
        send(110, channel, (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) ?? Data("null".utf8))
    }

    private func readExact(_ count: Int) throws -> Data {
        var data = Data(count: count), offset = 0
        try data.withUnsafeMutableBytes { buffer in
            while offset < count {
                let got = read(socket, buffer.baseAddress! + offset, count - offset)
                if got < 0 && errno == EINTR { continue }
                guard got > 0 else { throw AgentError("ncomputerd closed the connection") }
                offset += got
            }
        }
        return data
    }

    private func readLoop() throws {
        while true {
            let length = Int(try readExact(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
            guard length >= 5, length <= 64 << 20 else { throw AgentError("bad frame length \(length)") }
            let frame = try readExact(length)
            let type = frame[frame.startIndex]
            let channel = frame.subdata(in: 1..<5).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
            let payload = frame.subdata(in: 5..<length)
            // Listings and reads must not hold up terminal input; an upload's frames stay in order.
            if type == 10 || type == 11 || (16...19).contains(type) || type == 22 {
                files.async { do { try self.handle(type, channel, payload) } catch { self.error(channel, error) } }
            } else {
                do { try handle(type, channel, payload) } catch { self.error(channel, error) }
            }
        }
    }

    private func object(_ payload: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { throw AgentError("not an object") }
        return value
    }

    private func session(_ channel: UInt32) -> Session? { stateLock.withLock { sessions[channel] } }

    private func handle(_ type: UInt8, _ channel: UInt32, _ payload: Data) throws {
        let text = String(decoding: payload, as: UTF8.self)
        switch type {
        case 1:
            let request = try object(payload)
            let session = Session(agent: self, channel: channel, command: request["cmd"] as? String ?? "",
                                  pty: request["pty"] as? Bool ?? false,
                                  cols: request["cols"] as? Int ?? 120, rows: request["rows"] as? Int ?? 30,
                                  cwd: request["cwd"] as? String)
            stateLock.withLock { sessions[channel] = session }
            do {
                try session.start { [weak self] in _ = self?.stateLock.withLock { self?.sessions.removeValue(forKey: channel) } }
            } catch {
                _ = stateLock.withLock { sessions.removeValue(forKey: channel) }
                throw error
            }
        case 2: session(channel)?.input(payload)
        case 3:
            guard payload.count >= 4 else { return }
            let cols = payload.subdata(in: 0..<2).withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }.littleEndian
            let rows = payload.subdata(in: 2..<4).withUnsafeBytes { $0.loadUnaligned(as: Int16.self) }.littleEndian
            session(channel)?.resize(cols: Int(cols), rows: Int(rows))
        case 4: session(channel)?.closeInput()
        case 5: session(channel)?.kill()
        case 10: result(channel, try list(text))
        case 18: result(channel, try describe(text))
        case 11:
            let request = try object(payload)
            let path = request["path"] as? String ?? ""
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            if let wanted = request["version"] as? String, wanted != (try fileVersion(path)) {
                throw AgentError("The file changed. Refresh and try again.")
            }
            while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty { send(112, channel, data) }
            send(113, channel)
        case 12:
            let url = URL(fileURLWithPath: text)
            let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).noodle-\(channel)").path
            guard FileManager.default.createFile(atPath: temporary, contents: nil, attributes: [.posixPermissions: 0o644]),
                  let handle = FileHandle(forWritingAtPath: temporary) else { throw AgentError("Cannot write \(text).") }
            stateLock.withLock { uploads[channel] = Upload(path: text, temporary: temporary, handle: handle) }
        case 14:
            guard let upload = stateLock.withLock({ uploads[channel] }) else { throw AgentError("No upload on this channel.") }
            try upload.handle.write(contentsOf: payload)
        case 15:
            guard let upload = stateLock.withLock({ uploads.removeValue(forKey: channel) }) else { throw AgentError("No upload on this channel.") }
            let size = try upload.handle.offset()
            try upload.handle.close()
            if FileManager.default.fileExists(atPath: upload.path) { try FileManager.default.removeItem(atPath: upload.path) }
            try FileManager.default.moveItem(atPath: upload.temporary, toPath: upload.path)
            result(channel, ["size": size])
        case 23:
            if let upload = stateLock.withLock({ uploads.removeValue(forKey: channel) }) {
                try? upload.handle.close(); try? FileManager.default.removeItem(atPath: upload.temporary)
            }
        case 16: try FileManager.default.removeItem(atPath: text); result(channel, true)
        case 17: try FileManager.default.createDirectory(atPath: text, withIntermediateDirectories: true); result(channel, true)
        case 19:
            let request = try object(payload)
            let from = request["path"] as? String ?? "", to = request["destination"] as? String ?? ""
            if FileManager.default.fileExists(atPath: to) { throw AgentError("An item with that name already exists.") }
            try FileManager.default.moveItem(atPath: from, toPath: to)
            result(channel, true)
        case 22:
            let request = try object(payload)
            let from = request["path"] as? String ?? "", to = request["destination"] as? String ?? ""
            if request["version"] as? String != (try fileVersion(from)) { throw AgentError("The file changed. Refresh and try again.") }
            try FileManager.default.copyItem(atPath: from, toPath: to)
            result(channel, true)
        // Forced, as the Windows agent's are: an app asking about unsaved work would hold the computer up with
        // nobody to answer. setup.sh lets the account run shutdown, and only shutdown, without a password.
        case 20: try shutdown("-h"); result(channel, true)
        case 24: try shutdown("-r"); result(channel, true)
        case 21: hello()
        default: throw AgentError("unknown frame type \(type)")
        }
    }

    private func shutdown(_ how: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        process.arguments = ["-n", "/sbin/shutdown", how, "now"]
        try process.run()
    }

    private func fileVersion(_ path: String) throws -> String {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw AgentError("No such file or folder.") }
        let modified = Self.modified(info)
        return "\(modified.tv_sec)\(String(format: "%09ld", modified.tv_nsec))-\(info.st_size)"
    }

    private func describe(_ path: String) throws -> [String: Any] {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw AgentError("No such file or folder.") }
        let mode = info.st_mode & S_IFMT
        let name = path == "/" ? "/" : URL(fileURLWithPath: path).lastPathComponent
        #if os(macOS)
        let hidden = name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0
        #else
        let hidden = name.hasPrefix(".")
        #endif
        return ["name": name, "kind": mode == S_IFLNK ? "symlink" : mode == S_IFDIR ? "directory" : "file",
                "size": mode == S_IFREG ? Int64(info.st_size) : 0, "modified": Int64(Self.modified(info).tv_sec),
                "version": try fileVersion(path), "hidden": hidden]
    }

    private static func modified(_ info: stat) -> timespec {
        #if os(macOS)
        info.st_mtimespec
        #else
        info.st_mtim
        #endif
    }

    /// A folder's items, at most 5,000; an empty path is the disk's top, as the Windows agent lists its drives there.
    private func list(_ path: String) throws -> [[String: Any]] {
        let folder = path.isEmpty ? "/" : path
        var items: [[String: Any]] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
            if let item = try? describe((folder as NSString).appendingPathComponent(name)) { items.append(item) }
            if items.count >= 5000 { break }
        }
        return items
    }
}

/// One exec: on a pseudo-terminal when pty is set, otherwise with plain pipes, stdout and stderr apart. Commands run
/// in the user's login shell, as a terminal's do.
final class Session: @unchecked Sendable {
    private unowned let agent: Agent
    private let channel: UInt32
    private let command: String
    private let pty: Bool
    private var cols: Int, rows: Int
    private let cwd: String
    private var master: Int32 = -1
    private var pid: pid_t = 0
    private var input: FileHandle?
    private var process: Process?

    init(agent: Agent, channel: UInt32, command: String, pty: Bool, cols: Int, rows: Int, cwd: String?) {
        self.agent = agent; self.channel = channel; self.command = command; self.pty = pty
        // A terminal needs a size; one not laid out yet can say none.
        self.cols = max(cols, 20); self.rows = max(rows, 5)
        var directory: ObjCBool = false
        self.cwd = cwd.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &directory) && directory.boolValue ? $0 : nil } ?? NSHomeDirectory()
    }

    func start(done: @escaping () -> Void) throws {
        if pty { try startTerminal(done: done) } else { try startPipes(done: done) }
    }

    private func startPipes(done: @escaping () -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr
        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        let group = DispatchGroup()
        pump(stdout.fileHandleForReading, type: 101, group: group)
        pump(stderr.fileHandleForReading, type: 103, group: group)
        DispatchQueue.global().async { [self] in
            process.waitUntilExit()
            group.wait()
            send(exit: process.terminationStatus)
            done()
        }
    }

    private func startTerminal(done: @escaping () -> Void) throws {
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        // Everything the child needs is made before the fork: between fork and exec it only calls chdir, execve and _exit.
        let words = [shell, "-l", "-c", command]
        let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        let variables: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        let directory = strdup(cwd)!
        defer { (arguments + variables).forEach { free($0) }; free(directory) }
        var master: Int32 = -1
        let pid = forkpty(&master, nil, nil, &size)
        guard pid >= 0 else { throw AgentError("forkpty: \(String(cString: strerror(errno)!))") }
        if pid == 0 {
            chdir(directory)
            execve(shell, arguments, variables)
            _exit(127)
        }
        self.master = master; self.pid = pid
        input = FileHandle(fileDescriptor: master, closeOnDealloc: false)
        agent.log("terminal \(channel) started \(command) as \(pid)")
        let group = DispatchGroup()
        pump(FileHandle(fileDescriptor: master, closeOnDealloc: false), type: 101, group: group)
        DispatchQueue.global().async { [self] in
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            // What the shell wrote last is read before the terminal closes.
            _ = group.wait(timeout: .now() + 5)
            close(self.master)
            let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            send(exit: code)
            agent.log("terminal \(channel) exited \(code)")
            done()
        }
    }

    private func pump(_ handle: FileHandle, type: UInt8, group: DispatchGroup) {
        group.enter()
        DispatchQueue.global().async { [self] in
            defer { group.leave() }
            let fd = handle.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let got = read(fd, &buffer, buffer.count)
                if got < 0 && errno == EINTR { continue }
                // A terminal whose shell ended says EIO rather than end of file.
                guard got > 0 else { return }
                agent.send(type, channel, Data(buffer[0..<got]))
            }
        }
    }

    private func send(exit code: Int32) {
        withUnsafeBytes(of: code.littleEndian) { agent.send(102, channel, Data($0)) }
    }

    func input(_ data: Data) { try? input?.write(contentsOf: data) }
    func closeInput() {
        if pty { input(Data([4])) } else { try? input?.close() }
    }
    func resize(cols: Int, rows: Int) {
        guard master >= 0 else { return }
        var size = winsize(ws_row: UInt16(max(rows, 5)), ws_col: UInt16(max(cols, 20)), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, UInt(TIOCSWINSZ), &size)
    }
    func kill() {
        if let process { process.terminate() } else if pid > 0 { deliver(SIGKILL, to: -pid); deliver(SIGKILL, to: pid) }
    }
}

struct AgentError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

Agent().run()
