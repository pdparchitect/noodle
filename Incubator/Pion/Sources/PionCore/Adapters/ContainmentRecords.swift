// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

import Foundation
import Synchronization

/// Pion's record of what a Containment tool made, which alone that tool may later remove: kept for each connection and
/// what it reaches, and saved to a file across launches.
final class ContainmentRecords<Record: Codable & Sendable>: Sendable {
    private struct Book: Sendable {
        var file: URL? = nil
        var records: [String: [Record]] = [:]
    }
    private let book = Mutex(Book())

    /// Keeps the records in `file`, reading what it already holds; nil keeps them in memory.
    func keep(at file: URL?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? decoder.decode([String: [Record]].self, from: $0) } ?? [:]
        book.withLock { $0 = Book(file: file, records: saved) }
    }

    /// What the connection's records are kept under: the connection, and `scope`, such as its account or team, so a
    /// connection moved to another one finds none of the old one's records.
    static func key(_ service: ServiceClient, _ scope: String) throws -> String {
        guard let connection = service.account else {
            throw ServiceError.input("Nothing was changed: Pion cannot tell which connection this is, so it can keep no record of what it makes, and makes nothing.")
        }
        return "\(connection.uuidString.lowercased())@\(scope)"
    }

    func first(_ key: String, where match: (Record) -> Bool) -> Record? {
        book.withLock { $0.records[key]?.first(where: match) }
    }

    func all(_ key: String) -> [Record] { book.withLock { $0.records[key] ?? [] } }

    /// Changes the records kept under `key`, saving them before they are kept, so a record that could not be saved is
    /// not kept either.
    func change(_ key: String, _ change: (inout [Record]) -> Void) throws {
        try book.withLock { book in
            var records = book.records[key] ?? []
            change(&records)
            var changed = book.records
            changed[key] = records.isEmpty ? nil : records
            if let file = book.file {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(changed).write(to: file, options: .atomic)
            }
            book.records = changed
        }
    }
}
