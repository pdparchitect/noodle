// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// The command's only secret inputs: a bounded pipe/file or a terminal with echo disabled.
/// Neither malformed input nor an operating-system error is echoed with credential contents.
enum ServerToolInput {
    static let limit = 16_384
    #if !os(Windows)
    // Only the CLI's synchronous terminal prompt installs these. The handler just forwards or records a signal;
    // restoring the terminal and re-raising it happens after the interrupted read, outside the handler.
    nonisolated(unsafe) private static var interrupted: Int32 = 0
    nonisolated(unsafe) private static var promptThread: pthread_t?
    private static func interrupt(_ number: Int32) {
        // Foundation may have other threads. Ensure the signal interrupts the thread blocked on terminal input.
        if let thread = promptThread, pthread_equal(pthread_self(), thread) == 0 { pthread_kill(thread, number) }
        else { interrupted = number }
    }
    private static func catchInterrupts() -> [(Int32, sigaction)] {
        interrupted = 0
        promptThread = pthread_self()
        var handler = sigaction()
        #if canImport(Glibc)
        handler.__sigaction_handler.sa_handler = { ServerToolInput.interrupt($0) }
        #else
        handler.__sigaction_u.__sa_handler = { ServerToolInput.interrupt($0) }
        #endif
        sigemptyset(&handler.sa_mask)
        handler.sa_flags = 0 // A signal must interrupt read rather than restart it with echo still hidden.
        return [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP].compactMap { number in
            var previous = sigaction()
            return sigaction(number, &handler, &previous) == 0 ? (number, previous) : nil
        }
    }
    private static func restoreInterrupts(_ saved: [(Int32, sigaction)]) {
        for (number, var previous) in saved { sigaction(number, &previous, nil) }
        promptThread = nil
        let caught = interrupted
        interrupted = 0
        if caught != 0 { raise(caught) }
    }
    #endif
    static func read(_ path: String = "-") throws -> Data {
        let handle: FileHandle
        if path == "-" { handle = .standardInput }
        else {
            do { handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path)) }
            catch { throw AdminWords.Usage("Could not read the credentials file.") }
        }
        defer { if path != "-" { try? handle.close() } }
        var data = Data()
        do {
            while let piece = try handle.read(upToCount: limit + 1 - data.count), !piece.isEmpty {
                data.append(piece)
                guard data.count <= limit else { throw AdminWords.Usage("Credential input exceeds 16 KiB.") }
            }
        } catch let error as AdminWords.Usage { throw error }
        catch { throw AdminWords.Usage("Could not read credential input.") }
        return data
    }

    static func line(_ data: Data) throws -> String {
        guard data.count <= limit, let value = String(data: data, encoding: .utf8) else {
            throw AdminWords.Usage("Credential input must be UTF-8 text of at most 16 KiB.")
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func json(_ data: Data) throws -> HubToolCredential {
        guard data.count <= limit,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            throw AdminWords.Usage("Credential input needs a JSON object containing token, clientID and clientSecret, or first and second.")
        }
        switch Set(object.keys) {
        case ["token"]: return .token(object["token"]!)
        case ["clientID", "clientSecret"]: return .client(id: object["clientID"]!, secret: object["clientSecret"]!)
        case ["first", "second"]: return .pair(first: object["first"]!, second: object["second"]!)
        default: throw AdminWords.Usage("Supply exactly one credential type: token, clientID and clientSecret, or first and second.")
        }
    }

    static func prompt(_ label: String) throws -> String {
        #if os(Windows)
        let handle = GetStdHandle(STD_INPUT_HANDLE)
        var mode: DWORD = 0
        guard GetConsoleMode(handle, &mode), SetConsoleMode(handle, mode & ~DWORD(ENABLE_ECHO_INPUT)) else {
            throw AdminWords.Usage("Use --token-stdin, --secret-stdin or --input for credential input without a terminal.")
        }
        defer { SetConsoleMode(handle, mode); FileHandle.standardError.write(Data("\n".utf8)) }
        #else
        var mode = termios()
        guard isatty(STDIN_FILENO) == 1, tcgetattr(STDIN_FILENO, &mode) == 0 else {
            throw AdminWords.Usage("Use --token-stdin, --secret-stdin or --input for credential input without a terminal.")
        }
        let signals = catchInterrupts()
        defer { restoreInterrupts(signals) }
        var hidden = mode
        hidden.c_lflag &= ~tcflag_t(ECHO)
        guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) == 0 else { throw AdminWords.Usage("Could not hide terminal input.") }
        defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &mode); FileHandle.standardError.write(Data("\n".utf8)) }
        #endif
        FileHandle.standardError.write(Data("\(label): ".utf8))
        #if !os(Windows)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while interrupted == 0 {
            let count = buffer.withUnsafeMutableBytes { bytes in
                #if canImport(Glibc)
                Glibc.read(STDIN_FILENO, bytes.baseAddress, bytes.count)
                #else
                Darwin.read(STDIN_FILENO, bytes.baseAddress, bytes.count)
                #endif
            }
            guard count >= 0 else { throw AdminWords.Usage("Credential input was interrupted or could not be read.", code: 1) }
            if count == 0 { break }
            data.append(buffer, count: count)
            guard data.count <= limit else { throw AdminWords.Usage("Credential input exceeds 16 KiB.") }
            if data.last == 10 { break }
        }
        guard interrupted == 0 else { throw AdminWords.Usage("Credential input was interrupted.", code: 1) }
        return try line(data)
        #else
        guard let value = readLine(), value.utf8.count <= limit else { throw AdminWords.Usage("Could not read credential input, or it exceeds 16 KiB.") }
        return value
        #endif
    }
}
