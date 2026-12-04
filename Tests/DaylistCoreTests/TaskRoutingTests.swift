import DaylistCore
import XCTest

final class TaskRoutingTests: XCTestCase {
    private func inbox(_ title: String, detail: String = "", evidence: String = "") -> TodoItem {
        TodoItem(id: title, title: title, detail: detail, source: .gmail,
                 sourceURL: "https://mail.google.com/mail/u/?authuser=alex%40studio.example#all/abc", evidence: evidence)
    }

    func testPurposeAndAccountTargetOnLegacyItems() {
        var saved = SavedState()
        saved.knownAccounts = ["gmail": [.init(email: "alex@gmail.com", suggestedWorkspace: .personal),
                                         .init(email: "alex@studio.example", suggestedWorkspace: .work)]]
        let router = saved.router
        let security = inbox("Verify the sign-in", detail: "Review security activity for Alex@gmail.com and secure the account.")
        XCTAssertEqual(router.route(security).list, .personal)
        XCTAssertEqual(router.route(security).reason, .referencedAccount)
        XCTAssertEqual(router.route(inbox("Review the estimate", evidence: "Cc: alex@gmail.com")).list, .work)
        XCTAssertEqual(router.route(inbox("Pay the November credit card bill")).list, .personal)
        XCTAssertEqual(router.route(inbox("Confirm the dinner booking")).list, .personal)
        XCTAssertEqual(router.route(inbox("Confirm the dinner booking", detail: "Reserve a table for the team dinner.")).list, .work)
        let customer = inbox("Review a customer’s card bill", detail: "They were asked to pay the November credit card bill.")
        XCTAssertEqual(router.route(customer).list, .work)
        saved.assign(TaskOrigin(security), to: .work)
        XCTAssertEqual(saved.workspace(for: security), .work)
        var mailboxMissing = inbox("Follow up tomorrow")
        mailboxMissing.sourceURL = "https://mail.google.com/mail/u/0/#inbox/abc"
        XCTAssertEqual(saved.workspace(for: mailboxMissing), .unsorted)
        mailboxMissing.suggestedWorkspace = .personal
        XCTAssertEqual(saved.workspace(for: mailboxMissing), .personal)
        mailboxMissing.suggestedWorkspace = nil
        saved.knownAccounts = ["gmail": [.init(email: "alex@gmail.com", suggestedWorkspace: .personal)]]
        XCTAssertEqual(saved.workspace(for: mailboxMissing), .personal)
        var shared = SavedState()
        shared.knownAccounts = ["calendar": [.init(email: "alex@household.example", suggestedWorkspace: .personal)]]
        let sharedAlert = inbox("Verify the sign-in", detail: "Review security activity for alex@household.example.")
        XCTAssertEqual(shared.router.route(sharedAlert).list, .personal)
    }

    func testOrderedLiteralRulesPreviewOverridesAndRescans() throws {
        var state = SavedState()
        let custom = TodoList(name: "Travel", symbol: "airplane")
        XCTAssertTrue(state.putList(custom))
        let routed = TaskTextRule(text: "ITINÉRARY +", source: .gmail, destination: custom.id)
        var hidden = TaskTextRule(text: "flight", destination: nil)
        var ticket = inbox("Flight", evidence: "Updated itinerary\n+ confirmation")
        var manual = inbox("Flight to review", detail: "Itinerary + ticket")
        manual.workspaceOverride = .work
        let pending = inbox("Review the production deployment", detail: "flight itinerary +")
        var closed = inbox("Flight already booked")
        closed.state = .done
        state.tasks = [ticket, manual, pending, closed]
        XCTAssertTrue(state.putRule(routed))
        XCTAssertTrue(state.putRule(hidden))
        XCTAssertEqual(state.workspace(for: ticket), custom.id)
        XCTAssertEqual(state.workspace(for: manual), .work)
        XCTAssertTrue(state.preview(rule: hidden).isEmpty)
        state.moveRule(hidden.id, by: -1)
        XCTAssertEqual(state.preview(rule: hidden).map(\.id), [ticket.id])
        XCTAssertNil(state.workspace(for: ticket))
        hidden.enabled = false
        XCTAssertTrue(state.putRule(hidden))
        XCTAssertEqual(state.workspace(for: ticket), custom.id)
        ticket.source = .slack
        XCTAssertEqual(state.workspace(for: ticket), .work)
        XCTAssertFalse(state.putRule(.init(text: "  ")))
        XCTAssertEqual(try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state)).rules, state.rules)
        var incoming = ExtractedTask(id: "new", title: "Another action", source: .gmail, sourceURL: "https://mail.google.com/#all/new")
        incoming.detail = "Itinerary + details"
        state.apply(.init(tasks: [incoming], sources: [], summary: ""), at: Date(), finished: false)
        XCTAssertEqual(state.workspace(for: try XCTUnwrap(state.tasks.last)), custom.id)
    }

    func testListLifecyclePreservesTasksAndTheirState() throws {
        var state = SavedState()
        var travel = TodoList(name: " Travel ", symbol: "airplane")
        XCTAssertTrue(state.putList(travel))
        XCTAssertFalse(state.putList(TodoList(name: "TRAVEL")))
        XCTAssertFalse(state.putList(TodoList(name: "work")))
        XCTAssertFalse(state.putList(TodoList(name: "Unsorted")))
        var task = inbox("Review the itinerary")
        task.state = .done
        task.workspaceOverride = travel.id
        state.tasks = [task]
        state.settings.selectedWorkspace = travel.id
        state.assign(TaskOrigin(task), to: travel.id)
        state.putRule(.init(text: "itinerary", destination: travel.id))
        state.putRule(.init(text: "newsletter", destination: nil))
        travel.name = "Trips"
        XCTAssertTrue(state.putList(travel))
        state = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state.list(state.selectedWorkspace).name, "Trips")
        XCTAssertEqual(state.workspace(for: state.tasks[0]), travel.id)
        state.removeList(travel.id)
        XCTAssertEqual(state.selectedWorkspace, .personal)
        XCTAssertNil(state.tasks[0].workspaceOverride)
        XCTAssertTrue(state.settings.workspaceAssignments?.isEmpty == true)
        XCTAssertEqual(state.tasks[0].state, .done)
        XCTAssertEqual(state.workspace(for: state.tasks[0]), .work)
        XCTAssertEqual(state.rules.map(\.text), ["newsletter"])
    }
}
