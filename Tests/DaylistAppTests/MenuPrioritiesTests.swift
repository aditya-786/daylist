import DaylistCore
import XCTest
@testable import Daylist

@MainActor
final class MenuPrioritiesTests: XCTestCase {
    func testTopFiveUseMyDayRankingAndRefillWhenTasksLeaveTheList() async throws {
        let store = AppStore(arguments: ["--preview"])
        func task(_ id: String, _ priority: TaskPriority, due: String? = nil, seen: TimeInterval = 0,
                  state: TaskState = .open, snoozed: Date? = nil) -> TodoItem {
            TodoItem(id: id, title: id, source: .slack, sourceURL: "https://studio.slack.com/archives/C1/p123",
                     due: due, priority: priority, state: state, snoozedUntil: snoozed,
                     firstSeen: Date(timeIntervalSince1970: seen))
        }
        store.saved.tasks = [
            task("low", .low), task("later", .high, due: "2026-12-02"),
            task("second", .high, due: "2026-12-01"), task("first", .high, due: "2026-12-01", seen: 1),
            task("undated", .high), task("normal", .normal, due: "2026-11-30"), task("next", .normal),
            task("done", .high, state: .done), task("dismissed", .high, state: .dismissed),
            task("snoozed", .high, snoozed: .distantFuture),
            task("Review the production deployment", .high),
            TodoItem(id: "personal", title: "Dinner booking", source: .gmail,
                     sourceURL: "https://mail.google.com/mail/u/me%40gmail.com/#all/abc", priority: .high)
        ]
        store.selectWorkspace(.work)
        XCTAssertEqual(store.menuPriorities.total, 7)
        XCTAssertEqual(store.menuPriorities.tasks.map(\.id), ["first", "second", "later", "undated", "normal"])
        store.setState(try XCTUnwrap(store.menuPriorities.tasks.first), .done)
        XCTAssertEqual(store.menuPriorities.tasks.map(\.id), ["second", "later", "undated", "normal", "next"])
        store.snooze(try XCTUnwrap(store.menuPriorities.tasks.first))
        XCTAssertEqual(store.menuPriorities.tasks.map(\.id), ["later", "undated", "normal", "next", "low"])
        store.selectWorkspace(.personal)
        XCTAssertEqual(store.menuPriorities.total, 1)
        XCTAssertEqual(store.menuPriorities.tasks.map(\.id), ["personal"])
        store.setState(try XCTUnwrap(store.menuPriorities.tasks.first), .dismissed)
        XCTAssertTrue(store.menuPriorities.tasks.isEmpty)
        XCTAssertEqual(store.menuPriorities.total, 0)
    }
}
