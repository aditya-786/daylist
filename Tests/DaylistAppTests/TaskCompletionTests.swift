import DaylistCore
import XCTest
@testable import Daylist

@MainActor
final class TaskCompletionTests: XCTestCase {
    func testCompletedTaskKeepsItsMenuSlotOnlyDuringTheAnimation() async throws {
        let store = AppStore(arguments: ["--preview"])
        store.saved.tasks = (0..<6).map { index in
            TodoItem(id: "\(index)", title: "Task \(index)", source: .slack,
                     sourceURL: "https://studio.slack.com/archives/C1/p123",
                     firstSeen: Date(timeIntervalSince1970: -Double(index)))
        }
        store.selectWorkspace(.work)
        let original = store.menuPriorities.tasks.map(\.id)
        let task = try XCTUnwrap(store.menuPriorities.tasks.first)
        let completions = TaskCompletions()

        completions.complete(task, on: .today, in: store, reduceMotion: false)

        XCTAssertEqual(store.tasks(on: .completed).map(\.id), [task.id])
        XCTAssertEqual(store.menuPriorities.tasks.map(\.id), ["1", "2", "3", "4", "5"])
        let effects = completions.effects(on: .today, in: store)
        let rows = store.tasks(on: .today, beforeCompletion: effects.mapValues(\.task)).prefix(AppStore.menuTaskLimit)
        XCTAssertEqual(rows.map(\.id), original)
        XCTAssertTrue(completions.effects(on: .completed, in: store).isEmpty)

        store.selectWorkspace(.personal)
        XCTAssertTrue(completions.effects(on: .today, in: store).isEmpty)
        store.selectWorkspace(.work)
        try await Task.sleep(for: .seconds(TaskCompletion.duration + 0.15))
        XCTAssertTrue(completions.effects(on: .today, in: store).isEmpty)
    }

    func testReduceMotionCompletesTheTaskImmediately() throws {
        let store = AppStore(arguments: ["--preview"])
        store.selectWorkspace(.work)
        let task = try XCTUnwrap(store.activeTasks.first)
        let completions = TaskCompletions()

        completions.complete(task, on: .today, in: store, reduceMotion: true)

        XCTAssertFalse(store.activeTasks.contains { $0.taskKey == task.taskKey })
        XCTAssertTrue(store.tasks(on: .completed).contains { $0.taskKey == task.taskKey })
        XCTAssertTrue(completions.effects(on: .today, in: store).isEmpty)
    }

    func testUndoRestoresTheSavedSnoozeAndKeepsLaterEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let file = StateFile(url: folder.appendingPathComponent("state.json"))
        let snoozedUntil = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970) + 3600)
        let task = TodoItem(id: "snoozed", title: "Review the estimate", source: .slack,
                            sourceURL: "https://studio.slack.com/archives/C1/p123")
        var initial = SavedState()
        initial.tasks = [task]
        initial.tasks[0].snoozedUntil = snoozedUntil
        try file.save(initial)
        let store = AppStore(arguments: ["--state", file.url.path, "--no-auto-scan"]) { _, _, _, _, _ in
            Data(#"{"connections":[]}"#.utf8)
        }

        XCTAssertTrue(store.setState(task, .done))
        let offer = try XCTUnwrap(store.completionUndo)
        XCTAssertEqual(try file.load().tasks[0].state, .done)
        XCTAssertNil(try file.load().tasks[0].snoozedUntil)
        store.move(task, to: .personal)

        XCTAssertTrue(store.undoCompletion(offer.id))
        let restored = try XCTUnwrap(file.load().tasks.first)
        XCTAssertEqual(restored.state, .open)
        XCTAssertEqual(restored.snoozedUntil, snoozedUntil)
        XCTAssertEqual(restored.workspaceOverride, .personal)
        XCTAssertNil(store.completionUndo)
    }

    func testUndoTargetsOnlyTheLatestCompletionAndRestoresADismissedTask() throws {
        let store = AppStore(arguments: ["--preview"])
        store.selectWorkspace(.work)
        let tasks = store.activeTasks
        let first = try XCTUnwrap(tasks.first)
        let second = try XCTUnwrap(tasks.dropFirst().first)
        store.setState(second, .dismissed)
        store.setState(first, .done)
        let previous = try XCTUnwrap(store.completionUndo)
        store.setState(second, .done)
        let latest = try XCTUnwrap(store.completionUndo)

        XCTAssertFalse(store.undoCompletion(previous.id))
        XCTAssertEqual(store.completionUndo?.id, latest.id)
        XCTAssertTrue(store.undoCompletion(latest.id))
        XCTAssertEqual(store.tasks(on: .completed).map(\.taskKey), [first.taskKey])
        XCTAssertEqual(store.tasks(on: .dismissed).map(\.taskKey), [second.taskKey])
    }

    func testUndoOfferDisappearsAutomaticallyAfterItsDeadline() async throws {
        let store = AppStore(arguments: ["--preview"])
        store.selectWorkspace(.work)
        let task = try XCTUnwrap(store.activeTasks.first)
        store.setState(task, .done)
        let offer = try XCTUnwrap(store.completionUndo)
        let deadline = offer.expiresAt.advanced(by: .seconds(1))
        while store.completionUndo != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertNil(store.completionUndo)
        XCTAssertFalse(store.undoCompletion(offer.id))
        XCTAssertTrue(store.tasks(on: .completed).contains { $0.taskKey == task.taskKey })
    }
}
