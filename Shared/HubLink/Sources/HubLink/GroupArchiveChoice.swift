// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

import Foundation
import HubWire

/// A saved date stays fixed when another detail changes. Only a new choice
/// sends a schedule, so the keeper starts a day or week at the time of Save.
public struct GroupArchiveChoice: Sendable {
    public enum Kind: Sendable { case never, day, week, date }
    public var kind: Kind
    public var date: Date
    private let original: Date?

    public init(_ deadline: Date? = nil, restoring choice: LinkGroupArchiveSchedule? = nil) {
        original = deadline
        kind = deadline == nil ? .never : .date
        date = deadline ?? .now.addingTimeInterval(86_400)
        switch choice {
        case .never: kind = .never
        case .oneDay: kind = .day
        case .oneWeek: kind = .week
        case .at(let chosen): kind = .date; date = chosen
        case nil: break
        }
    }

    public var schedule: LinkGroupArchiveSchedule? {
        switch kind {
        case .never: original == nil ? nil : .never
        case .day: .oneDay
        case .week: .oneWeek
        case .date: date == original ? nil : .at(date)
        }
    }

    public var valid: Bool { kind != .date || date == original || date > .now }

    public static func detail(_ date: Date) -> String {
        "Archives \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}

#if canImport(SwiftUI)
import SwiftUI

public struct GroupArchivePicker: View {
    @Binding private var choice: GroupArchiveChoice

    public init(choice: Binding<GroupArchiveChoice>) {
        _choice = choice
    }

    public var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 6) { controls }
        #else
        controls
        #endif
    }

    @ViewBuilder private var controls: some View {
        Picker("Archive Automatically", selection: $choice.kind) {
            Text("Never").tag(GroupArchiveChoice.Kind.never)
            Text("After 1 Day").tag(GroupArchiveChoice.Kind.day)
            Text("After 1 Week").tag(GroupArchiveChoice.Kind.week)
            Text("On Date").tag(GroupArchiveChoice.Kind.date)
        }
        if choice.kind == .date {
            DatePicker("Archive on", selection: $choice.date, displayedComponents: [.date, .hourAndMinute])
            #if os(macOS)
            if !choice.valid {
                Text("Choose a future date.").font(.caption).foregroundStyle(.red)
            }
            #endif
        }
    }
}
#endif
