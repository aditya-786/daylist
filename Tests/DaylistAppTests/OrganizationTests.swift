import DaylistCore
import XCTest
@testable import Daylist

@MainActor
final class OrganizationTests: XCTestCase {
    func testWindowAndMenuSwitchImmediatelyWhenRulesAndTasksChange() async throws {
        let store = AppStore(arguments: ["--preview"])
        let list = TodoList(name: "Bookings")
        let rule = TaskTextRule(text: "dinner booking", destination: list.id)
        let hide = TaskTextRule(text: "estimate", destination: nil)
        store.editOrganization { saved in
            saved.putList(list)
            saved.putRule(rule)
            saved.putRule(hide)
        }
        store.selectWorkspace(.personal)
        XCTAssertTrue(store.activeTasks.isEmpty)
        store.selectWorkspace(list.id)
        let task = try XCTUnwrap(store.menuPriorities.tasks.first)
        XCTAssertEqual(task.id, "demo-4")
        store.selectWorkspace(.work)
        XCTAssertFalse(store.activeTasks.contains { $0.id == task.id || $0.id == "demo-2" })
        XCTAssertEqual(store.organization.hidden.map(\.id), ["demo-2"])
        store.move(task, to: .work)
        XCTAssertTrue(store.menuPriorities.tasks.contains { $0.id == task.id })
        store.move(task, to: nil)
        store.selectWorkspace(list.id)
        store.snooze(task)
        XCTAssertTrue(store.menuPriorities.tasks.isEmpty)
        XCTAssertEqual(store.tasks(on: .snoozed).map(\.id), [task.id])
        store.editOrganization { $0.removeList(list.id); $0.settings.textRules = [] }
        XCTAssertEqual(store.workspace, .personal)
        XCTAssertEqual(store.tasks(on: .snoozed).map(\.id), [task.id])
        XCTAssertTrue(store.organization.hidden.isEmpty)
        store.selectWorkspace(.work)
        XCTAssertTrue(store.activeTasks.contains { $0.id == "demo-2" })
    }
}
