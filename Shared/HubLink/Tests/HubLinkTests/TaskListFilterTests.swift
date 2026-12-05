import HubLink
import XCTest

final class TaskListFilterTests: XCTestCase {
    func testSidebarDefaultsToTasksWaitingOnMe() {
        XCTAssertEqual(TaskListFilter.standard, .waitingOnMe)
    }
}
