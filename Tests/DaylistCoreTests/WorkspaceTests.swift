import XCTest
import DaylistCore

final class WorkspaceTests: XCTestCase {
    private func task(_ source: TaskSource, _ url: String) -> TodoItem {
        TodoItem(id: "one", title: "Review request", source: source, sourceURL: url)
    }

    func testExistingMailboxesAndWorkspaceURLs() throws {
        let legacyJSON = """
        {"version":1,"tasks":[{"id":"old","title":"Reply","detail":"","source":"gmail",
        "sourceURL":"https://mail.google.com/mail/u/Alex%40gmail.com/#all/1","evidence":"",
        "state":"done","priority":"normal","firstSeen":0,"lastSeen":0}],
        "settings":{"sources":["gmail","slack"],"scanHour":9,"scanMinute":0,"lookbackDays":7,
        "automatic":true,"codexPath":"codex"},"sources":[],"summary":"Saved"}
        """
        let saved = try JSONDecoder().decode(SavedState.self, from: Data(legacyJSON.utf8))
        let old = try XCTUnwrap(saved.tasks.first)
        XCTAssertEqual(saved.selectedWorkspace, .personal)
        XCTAssertEqual(saved.workspace(for: old), .personal)
        XCTAssertEqual(old.state, .done)
        XCTAssertEqual(TaskOrigin(old).identifier, "alex@gmail.com")
        let work = task(.gmail, "https://mail.google.com/mail/u/?authuser=Alex%40Studio.example#all/1")
        XCTAssertEqual(TaskOrigin(work).identifier, "alex@studio.example")
        XCTAssertEqual(saved.workspace(for: work), .work)
        XCTAssertNil(TaskOrigin(task(.gmail, "https://mail.google.com/mail/u/0/#all/1")).identifier)
        XCTAssertEqual(TaskOrigin(task(.slack, "https://studio.slack.com/archives/C1/p2")).identifier, "studio.slack.com")
        XCTAssertEqual(TaskOrigin(task(.slack, "https://app.slack.com/client/T123/C1")).identifier, "T123")
        XCTAssertEqual(TaskOrigin(task(.jira, "https://studio.atlassian.net/browse/DEV-1")).identifier, "studio.atlassian.net")
        XCTAssertEqual(TaskOrigin(task(.github, "https://github.com/Alex/notes/issues/1")).identifier, "alex")
        XCTAssertNil(TaskOrigin(task(.gmail, "https://wrong.example/?authuser=me@gmail.com")).identifier)
    }

    func testUserAssignmentsAndAccountHintsSurviveRepeatedBatches() throws {
        var saved = SavedState()
        let calendar = "https://calendar.google.com/calendar/event?eid=opaque"
        let email = "sam@family.example"
        let account = TaskOrigin(source: .calendar, email: email)
        saved.knownAccounts = ["calendar": [.init(email: email, suggestedWorkspace: .personal)]]
        var incoming = ExtractedTask(id: "meet", title: "Book a table", source: .calendar, sourceURL: calendar)
        incoming.accountEmail = email
        saved.apply(.init(tasks: [incoming], sources: [], summary: ""), at: Date(), finished: false)
        XCTAssertEqual(saved.origins(for: .calendar), [account])
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .personal)
        saved.assign(TaskOrigin(source: .calendar), to: .work)
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .work)
        saved.assign(account, to: .personal)
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .personal)
        saved.tasks[0].workspaceOverride = .work
        saved.tasks[0].state = .done
        incoming.accountEmail = nil
        saved.apply(.init(tasks: [incoming], sources: [], summary: ""), at: Date(), finished: true)
        let restored = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored.tasks.count, 1)
        XCTAssertEqual(restored.tasks[0].state, .done)
        XCTAssertEqual(TaskOrigin(restored.tasks[0]), account)
        XCTAssertEqual(restored.workspace(for: restored.tasks[0]), .work)
        saved.tasks[0].workspaceOverride = nil
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .personal)
        saved.assign(account, to: nil)
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .work)
    }
}
