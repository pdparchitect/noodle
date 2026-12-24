import HubWire

/// Which of the bots' tasks the conversation list shows above the conversations, if any.
public enum TaskListFilter: String, CaseIterable, Identifiable, Sendable {
    case hidden, waitingOnMe, allOpen

    public static let key = "sidebarTasks"
    public static let standard = Self.waitingOnMe
    /// How many tasks the conversation list shows before Show All.
    public static let collapsedCount = 5
    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .hidden: "Hidden"
        case .waitingOnMe: "Waiting on Me"
        case .allOpen: "All Open"
        }
    }

    /// As a menu item that switches to it.
    public var menuName: String {
        switch self {
        case .hidden: "Hide Tasks"
        case .waitingOnMe: "Show Tasks Waiting on Me"
        case .allOpen: "Show All Open Tasks"
        }
    }

    /// The rows whose tasks it shows, of any app's tasks: those waiting on the person first, then by priority, then the
    /// most recently changed.
    public func list<Row>(_ rows: [Row], task: (Row) -> LinkTask) -> [Row] {
        func waitsOnYou(_ row: Row) -> Bool { task(row).state == .waiting && task(row).waitingOn == .you }
        guard self != .hidden else { return [] }
        let shown = self == .waitingOnMe ? rows.filter(waitsOnYou) : rows
        return shown.sorted { lhs, rhs in
            let left = waitsOnYou(lhs), right = waitsOnYou(rhs)
            return left != right ? left : LinkTask.precedes(task(lhs), task(rhs))
        }
    }
}
