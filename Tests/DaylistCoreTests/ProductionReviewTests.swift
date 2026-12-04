import DaylistCore
import XCTest

final class ProductionReviewTests: XCTestCase {
    private let run = "https://github.com/studio/app/actions/runs/1234"
    private func item(_ title: String, evidence: String = "", detail: String = "") -> TodoItem {
        TodoItem(id: "notice", title: title, detail: detail, source: .gmail,
                 sourceURL: "https://mail.google.com/mail/u/?authuser=me%40gmail.com#all/abc", evidence: evidence)
    }
    private func decision(_ item: TodoItem, run: String, ownership: String) throws -> DeploymentDecision {
        let fields = ["key": item.taskKey, "runURL": run, "ownership": ownership]
        return try JSONDecoder().decode(DeploymentDecision.self, from: JSONEncoder().encode(fields))
    }

    func testFiltersApprovalRequestsAndPreservesOtherTasks() {
        XCTAssertFalse(item("Review the service deployment", evidence: "UP-Prod: up-prod is waiting for your review").belongsInTodoList)
        XCTAssertFalse(item("Approve the rollout to production").belongsInTodoList)
        XCTAssertFalse(item("Production deployment needs your approval").belongsInTodoList)
        XCTAssertFalse(item("Production deployment review requested").belongsInTodoList)
        XCTAssertFalse(item("Sign off on the production release").belongsInTodoList)
        XCTAssertFalse(item("Review the pending production deployment").isVisible(at: Date()))
        XCTAssertTrue(item("Review the stage deployment", evidence: "Stage: stage is waiting for your review").belongsInTodoList)
        XCTAssertTrue(item("Review the pre-production deployment").belongsInTodoList)
        XCTAssertTrue(item("Review the staging deployment", detail: "Production goes out tomorrow.").belongsInTodoList)
        XCTAssertTrue(item("Review the mobile app deployment", evidence: "App CI/CD: app_store is waiting for your review").belongsInTodoList)
        XCTAssertTrue(item("Review the deployment guide for production").belongsInTodoList)
        XCTAssertTrue(item("Review the change before the production deployment").belongsInTodoList)
        XCTAssertTrue(item("Review SRE-1: Payment Platform production release", evidence: "Release Payment Platform to production").belongsInTodoList)
    }

    func testLegacyRequestIsHiddenOnLoadAndExactRunDecisionsSurviveReplays() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = StateFile(url: folder.appendingPathComponent("state.json"))
        var state = SavedState()
        var legacy = item("Review the production deployment", evidence: "Prod: prod is waiting for your review")
        legacy.productionReview = nil
        state.tasks = [legacy]
        try file.save(state)
        state = try file.load()
        XCTAssertFalse(state.tasks[0].isVisible(at: Date()))
        let request = try XCTUnwrap(state.tasks[0].deploymentCandidate)
        state.applyDeploymentDecisions([try decision(legacy, run: run, ownership: "mine")], requested: [request], at: Date())
        XCTAssertTrue(state.tasks[0].isVisible(at: Date()))
        var replay = ExtractedTask(id: legacy.id, title: legacy.title, source: .gmail, sourceURL: legacy.sourceURL, evidence: legacy.evidence)
        replay.deploymentRunURL = run
        state.apply(.init(tasks: [replay], sources: [], summary: ""), at: Date(), finished: false)
        XCTAssertEqual(state.tasks[0].productionReview?.ownership, .mine)
        replay.deploymentRunURL = run + "5"
        state.apply(.init(tasks: [replay], sources: [], summary: ""), at: Date(), finished: false)
        XCTAssertFalse(state.tasks[0].isVisible(at: Date()))
        state.applyDeploymentDecisions([try decision(legacy, run: run, ownership: "mine")], requested: [request], at: Date())
        XCTAssertFalse(state.tasks[0].isVisible(at: Date()))
        let new = try XCTUnwrap(state.tasks[0].deploymentCandidate)
        state.applyDeploymentDecisions([try decision(legacy, run: run + "5", ownership: "other")], requested: [new], at: Date())
        try file.save(state)
        let restored = try file.load().tasks[0]
        XCTAssertEqual(restored.productionReview?.ownership, .other)
        XCTAssertNil(restored.deploymentCandidate)
        XCTAssertFalse(restored.isVisible(at: Date()))
    }
}
