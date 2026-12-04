import XCTest
@testable import DaylistCore

final class DaylistCoreTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return cal
    }
    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    func testNineAMAndWakeCatchupOnlyRunOnce() {
        let before = date("2026-11-17T08:59:00+05:30")
        let nine = date("2026-11-17T09:00:00+05:30")
        let yesterday = date("2026-11-16T09:05:00+05:30")
        XCTAssertFalse(DailySchedule.shouldRun(now: before, lastDailySuccess: yesterday, lastAttempt: nil, calendar: calendar))
        XCTAssertTrue(DailySchedule.shouldRun(now: nine, lastDailySuccess: yesterday, lastAttempt: nil, calendar: calendar))
        let wake = date("2026-11-17T12:00:00+05:30")
        XCTAssertTrue(DailySchedule.shouldRun(now: wake, lastDailySuccess: yesterday, lastAttempt: nil, calendar: calendar))
        XCTAssertFalse(DailySchedule.shouldRun(now: wake.addingTimeInterval(3600), lastDailySuccess: wake, lastAttempt: wake, calendar: calendar))
    }

    func testFirstLaunchBeforeNineAndRetryCooldown() {
        let morning = date("2026-11-17T08:00:00+05:30")
        XCTAssertTrue(DailySchedule.shouldRun(now: morning, lastDailySuccess: nil, lastAttempt: nil, calendar: calendar))
        XCTAssertFalse(DailySchedule.shouldRun(now: morning, lastDailySuccess: nil, lastAttempt: morning.addingTimeInterval(-30), calendar: calendar))
        XCTAssertTrue(DailySchedule.shouldRun(now: morning, lastDailySuccess: nil, lastAttempt: morning.addingTimeInterval(-901), calendar: calendar))
        // Clock moved backwards: a future attempt must not suppress scanning forever.
        XCTAssertTrue(DailySchedule.shouldRun(now: morning, lastDailySuccess: nil, lastAttempt: morning.addingTimeInterval(100), calendar: calendar))
    }

    func testDSTUsesLocalNineAM() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let wake = date("2026-03-08T10:00:00-04:00")
        let boundary = DailySchedule.dueBoundary(at: wake, hour: 9, minute: 0, calendar: cal)
        XCTAssertEqual(cal.component(.hour, from: boundary), 9)
        XCTAssertEqual(boundary, date("2026-03-08T09:00:00-04:00"))
    }

    func testTenMinuteRefreshCatchesUpOnceAndRespectsCancellation() {
        let start = date("2026-11-17T09:00:00+05:30")
        var state = SavedState()
        state.settings.sources = [.jira]
        state.settings.refreshInterval = RefreshInterval(amount: 10, unit: .minutes)
        state.startRefresh(at: start)
        let result = ScanResult(tasks: [], sources: [.init(source: .jira, status: "ok", detail: "Read")], summary: "Done")
        state.applyRefreshBatch(result, finishedSources: [.jira], at: start.addingTimeInterval(60))
        XCTAssertFalse(state.scheduledRefreshDue(at: start.addingTimeInterval(599)))
        XCTAssertTrue(state.scheduledRefreshDue(at: start.addingTimeInterval(600)))

        let wake = start.addingTimeInterval(5 * 3600)
        XCTAssertTrue(state.scheduledRefreshDue(at: wake))
        state.startRefresh(at: wake)
        XCTAssertFalse(state.scheduledRefreshDue(at: wake))
        XCTAssertFalse(state.scheduleFullRefresh(at: wake.addingTimeInterval(600)))

        let cancelled = wake.addingTimeInterval(720)
        state.cancelRefresh(at: cancelled)
        XCTAssertFalse(state.scheduledRefreshDue(at: cancelled.addingTimeInterval(599)))
        XCTAssertTrue(state.scheduledRefreshDue(at: cancelled.addingTimeInterval(600)))
    }

    func testCustomHoursPersistAndAnExistingDailyScheduleDecodes() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let start = date("2026-11-17T09:00:00+05:30")
        var previous = SavedState()
        previous.settings.refreshInterval = nil
        var state = try decoder.decode(SavedState.self, from: encoder.encode(previous))
        XCTAssertNil(state.settings.refreshInterval)
        XCTAssertTrue(state.scheduledRefreshDue(at: start, calendar: calendar))

        state.settings.refreshInterval = RefreshInterval(amount: 2, unit: .hours)
        state.lastAttempt = start
        state = try decoder.decode(SavedState.self, from: encoder.encode(state))
        XCTAssertEqual(state.settings.refreshInterval?.label, "2 hours")
        XCTAssertFalse(state.scheduledRefreshDue(at: start.addingTimeInterval(7199)))
        XCTAssertTrue(state.scheduledRefreshDue(at: start.addingTimeInterval(7200)))
        state.settings.automatic = false
        XCTAssertFalse(state.scheduledRefreshDue(at: start.addingTimeInterval(10800)))
    }

    func testNewStateRefreshesEveryNinetyMinutes() {
        let start = date("2026-11-17T09:00:00+05:30")
        var state = SavedState()
        state.settings.sources = [.jira]
        XCTAssertEqual(state.settings.refreshInterval, RefreshInterval(amount: 90, unit: .minutes))
        state.startRefresh(at: start)
        let result = ScanResult(tasks: [], sources: [.init(source: .jira, status: "ok", detail: "Read")], summary: "Done")
        state.applyRefreshBatch(result, finishedSources: [.jira], at: start.addingTimeInterval(60))
        XCTAssertFalse(state.scheduledRefreshDue(at: start.addingTimeInterval(5399)))
        XCTAssertTrue(state.scheduledRefreshDue(at: start.addingTimeInterval(5400)))
    }

    func testEachConnectionJoinsTheQueueAtItsOwnInterval() {
        let start = date("2026-11-17T09:00:00+05:30")
        var state = SavedState()
        state.settings.sources = [.gmail, .slack, .jira]
        state.settings.refreshInterval = RefreshInterval(amount: 2, unit: .hours)
        state.settings.connectionRefreshIntervals = [
            "gmail": RefreshInterval(amount: 10, unit: .minutes),
            "slack": RefreshInterval(amount: 30, unit: .minutes)
        ]
        state.startRefresh(at: start)
        let sources: [TaskSource] = [.gmail, .slack, .jira]
        XCTAssertEqual(state.activeRefresh?.ready(at: start), sources)
        let reports = sources.map { SourceReport(source: $0, status: "ok", detail: "Read") }
        state.applyRefreshBatch(.init(tasks: [], sources: reports, summary: "Done"),
                                finishedSources: Set(sources), at: start)

        XCTAssertFalse(state.scheduleFullRefresh(at: start.addingTimeInterval(599)))
        let gmailTime = start.addingTimeInterval(600)
        XCTAssertTrue(state.scheduleFullRefresh(at: gmailTime))
        XCTAssertEqual(state.activeRefresh?.ready(at: gmailTime), [.gmail])
        XCTAssertFalse(state.scheduleFullRefresh(at: start.addingTimeInterval(1200)))

        let slackTime = start.addingTimeInterval(1800)
        XCTAssertTrue(state.scheduleFullRefresh(at: slackTime))
        XCTAssertEqual(state.activeRefresh?.ready(at: slackTime), [.gmail, .slack])
        XCTAssertEqual(state.activeRefresh?.pending.map(\.through), [gmailTime, slackTime])

        let jiraTime = start.addingTimeInterval(7200)
        XCTAssertTrue(state.scheduleFullRefresh(at: jiraTime))
        XCTAssertEqual(state.activeRefresh?.ready(at: jiraTime), sources)
    }

    func testMigratingAnIntervalOverrideDoesNotMoveTheInheritedDailySchedule() throws {
        let yesterday = date("2026-11-16T09:00:00+05:30")
        let before = date("2026-11-17T08:55:00+05:30")
        let nine = date("2026-11-17T09:00:00+05:30")
        var state = SavedState()
        state.settings.sources = [.gmail, .jira]
        state.settings.refreshInterval = nil
        state.settings.connectionRefreshIntervals = ["gmail": RefreshInterval(amount: 10, unit: .minutes)]
        state.lastAttempt = yesterday
        state.lastDailySuccess = yesterday

        XCTAssertTrue(state.scheduleFullRefresh(at: before, calendar: calendar))
        XCTAssertEqual(state.activeRefresh?.ready(at: before), [.gmail])
        let gmail = SourceReport(source: .gmail, status: "ok", detail: "Read")
        state.applyRefreshBatch(.init(tasks: [], sources: [gmail], summary: "Done"), finishedSources: [.gmail], at: before)
        state = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))

        XCTAssertTrue(state.scheduleFullRefresh(at: nine, calendar: calendar))
        XCTAssertEqual(state.activeRefresh?.ready(at: nine), [.jira])
        XCTAssertEqual(state.lastSourceRefreshes?["gmail"], before)
        XCTAssertEqual(state.lastSourceRefreshes?["jira"], nine)
    }

    func testMergeKeepsCompletionSnoozeAndMissingTasks() {
        let now = Date()
        let done = TodoItem(id: "1", title: "Review", source: .gmail, sourceURL: "https://mail.google.com/mail/u/0/#inbox/123", state: .done)
        let snoozed = TodoItem(id: "2", title: "Reply", source: .slack, sourceURL: "https://team.slack.com/archives/C1/p123", snoozedUntil: now.addingTimeInterval(3600))
        let missing = TodoItem(id: "3", title: "Older task", source: .jira, sourceURL: "https://team.atlassian.net/browse/PROJ-1")
        let incoming = [ExtractedTask(id: "1", title: "Review updated proposal", source: .gmail, sourceURL: done.sourceURL),
                        ExtractedTask(id: "2", title: "Reply in thread", source: .slack, sourceURL: snoozed.sourceURL)]
        let merged = TaskMerger.merge(incoming, into: [done, snoozed, missing], at: now)
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].state, .done)
        XCTAssertEqual(merged[1].snoozedUntil, snoozed.snoozedUntil)
        XCTAssertFalse(merged[1].isVisible(at: now))
        XCTAssertTrue(merged[1].isVisible(at: now.addingTimeInterval(3601)))
        XCTAssertEqual(merged[2], missing)
    }

    func testRejectsUnsafeSourceLinks() {
        for link in ["file:///etc/passwd", "javascript:alert(1)", "https://evilslack.com/x", "https://team.slack.com.evil.test/x", "https://user:pass@team.slack.com/x"] {
            XCTAssertNil(SourceLinks.validated(link, source: .slack), link)
        }
        XCTAssertNotNil(SourceLinks.validated("https://team.slack.com/archives/C1/p123", source: .slack))
        XCTAssertNil(SourceLinks.validated("https://github.com/example/repo", source: .gmail))
    }

    func testAtomicPersistenceAndCorruptFilePreservation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = StateFile(url: folder.appendingPathComponent("state.json"))
        var state = SavedState()
        state.tasks = [TodoItem(id: "1", title: "Reply", source: .gmail, sourceURL: "https://mail.google.com", state: .done)]
        try file.save(state)
        XCTAssertEqual(try file.load().tasks.first?.state, .done)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        try Data("invalid".utf8).write(to: file.url)
        XCTAssertThrowsError(try file.load())
        XCTAssertEqual(try String(contentsOf: file.url, encoding: .utf8), "invalid")
    }

    func testPartialScanPreservesSourceStatus() {
        let result = ScanResult(tasks: [], sources: [.init(source: .gmail, status: "ok", detail: "Read"), .init(source: .slack, status: "error", detail: "Offline")], summary: "Partial")
        XCTAssertTrue(result.hasSuccessfulSource)
        XCTAssertFalse(result.isComplete)
        XCTAssertFalse(ScanResult(tasks: [], sources: [], summary: "Empty").isComplete)
    }

    func testRetriesDoNotBlockOtherSourcesOrTheNextScheduledDay() throws {
        let start = date("2026-11-17T09:00:00+05:30")
        var state = SavedState()
        state.settings.sources = [.gmail, .slack, .jira]
        state.settings.refreshInterval = nil
        state.startRefresh(at: start)
        let offline = SourceReport(source: .gmail, status: "error", detail: "Offline", continuation: .retry)
        let slack = SourceReport(source: .slack, status: "partial", detail: "Queued", continuation: .more)
        state.applyRefreshBatch(.init(tasks: [], sources: [offline, slack, .init(source: .jira, status: "ok", detail: "Read")], summary: "Saved"),
                                finishedSources: [.gmail, .slack, .jira], at: start)
        XCTAssertEqual(state.activeRefresh?.ready(at: start), [.slack])
        let recovered = start.addingTimeInterval(30)
        XCTAssertEqual(state.activeRefresh?.ready(at: recovered), [.gmail, .slack])
        state.applyRefreshBatch(.init(tasks: [], sources: [.init(source: .slack, status: "ok", detail: "Read")], summary: "Saved"),
                                finishedSources: [.slack], at: recovered)
        var now = recovered
        for delay in [60, 120, 240, 480, 900, 900] {
            state.applyRefreshBatch(.init(tasks: [], sources: [offline], summary: "Waiting"), finishedSources: [.gmail], at: now)
            now = now.addingTimeInterval(TimeInterval(delay))
            XCTAssertEqual(state.activeRefresh?.pending.first?.retryAt, now)
        }
        XCTAssertFalse(state.scheduleFullRefresh(at: now, calendar: calendar))
        let tomorrow = date("2026-11-18T09:00:00+05:30")
        XCTAssertTrue(state.scheduleFullRefresh(at: tomorrow, calendar: calendar))
        XCTAssertEqual(state.activeRefresh?.ready(at: tomorrow), [.gmail, .slack, .jira])
        XCTAssertEqual(state.activeRefresh?.through, tomorrow)
        XCTAssertFalse(state.scheduleFullRefresh(at: tomorrow.addingTimeInterval(60), calendar: calendar))
    }

    func testSlackReviewUpgradeMarkerSurvivesTheNativeCheckpointRoundTrip() throws {
        let old = Data(#"{"start":100,"end":200,"served":7,"exhausted":false,"pending":[],"reviewed":[]}"#.utf8)
        var position = try JSONDecoder().decode(SearchPosition.self, from: old)
        XCTAssertNil(position.slackReviewVersion)
        position.slackReviewVersion = 1
        let restored = try JSONDecoder().decode(SearchPosition.self, from: JSONEncoder().encode(position))
        XCTAssertEqual(restored.slackReviewVersion, 1)
    }

    func testInterleavedSourceBatchesPreserveUserChangesAndBothQueues() throws {
        let now = Date()
        let position = SearchPosition(start: 1, end: 9, served: 1, exhausted: false, pending: [], reviewed: [])
        let checkpoint = SourceCheckpoint(version: 1, days: 7, streams: ["account": position])
        let slack = ExtractedTask(id: "reply", title: "Reply", source: .slack,
                                  sourceURL: "https://example.slack.com/archives/C123/p123456")
        let gmail = ExtractedTask(id: "review", title: "Review", source: .gmail, sourceURL: "https://mail.google.com/#all/1")
        let report = SourceReport(source: .slack, status: "partial", detail: "More to review", canResume: true)
        let slackBatch = ScanResult(tasks: [slack], sources: [report], summary: "Reviewed", checkpoints: ["slack": checkpoint])
        let gmailBatch = ScanResult(tasks: [gmail], sources: [.init(source: .gmail, status: "ok", detail: "Reviewed")],
                                    summary: "Reviewed", checkpoints: ["gmail": checkpoint])
        var state = SavedState()
        state.apply(slackBatch, at: now, finished: false)
        state.tasks[0].state = .done
        state.apply(gmailBatch, at: now, finished: false)
        state.tasks[1].snoozedUntil = now.addingTimeInterval(3600)
        XCTAssertNil(state.lastDailySuccess)
        state.apply(.init(tasks: [gmail, slack], sources: gmailBatch.sources + [report], summary: "Scan finished."),
                    at: now, finished: true)
        XCTAssertEqual(state.tasks.count, 2)
        XCTAssertEqual(state.tasks[0].state, .done)
        XCTAssertEqual(state.tasks[1].snoozedUntil, now.addingTimeInterval(3600))
        XCTAssertEqual(Set(try XCTUnwrap(state.checkpoints).keys), ["gmail", "slack"])
        XCTAssertEqual(state.lastDailySuccess, now)
    }

    func testCheckpointAndTaskSurviveRestartAndRespectLaterUserEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = StateFile(url: folder.appendingPathComponent("state.json"))
        let now = date("2026-11-18T09:00:00+05:30")
        var state = SavedState()
        state.sources = [.init(source: .jira, status: "ok", detail: "Checked assigned issues")]
        try file.save(state)
        // Existing installations have neither checkpoints nor resumable source reports.
        let old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
        XCTAssertNil(old["checkpoints"])
        state = try file.load()
        let pending = PendingRead(key: "msg", offset: 10000, digest: "test-hash")
        let position = SearchPosition(start: 100, end: 200, served: 1, cursor: "opaque", exhausted: false,
                                      pending: [pending], reviewed: ["prior"])
        let checkpoint = SourceCheckpoint(version: 1, days: 7, streams: ["one-account/mail": position])
        let item = ExtractedTask(id: "proposal", title: "Review the proposal", source: .gmail,
                                 sourceURL: "https://mail.google.com/#all/1")
        let batch = ScanResult(tasks: [item], sources: [.init(source: .gmail, status: "partial", detail: "1 queued.", canResume: true)],
                               summary: "Saved scan progress.", checkpoints: ["gmail": checkpoint])
        state.apply(batch, at: now, finished: false)
        try file.save(state)
        var restored = try file.load()
        XCTAssertEqual(restored.tasks.map(\.id), ["proposal"])
        let stream = try XCTUnwrap(restored.checkpoints?["gmail"]?.streams["one-account/mail"])
        XCTAssertEqual(stream.cursor, "opaque")
        XCTAssertEqual(stream.pending.first?.offset, 10000)
        XCTAssertEqual(stream.reviewed, ["prior"])
        XCTAssertNil(restored.lastDailySuccess)
        XCTAssertNotNil(restored.coverageNotice)
        restored.tasks[0].state = .done
        restored.apply(batch, at: now, finished: true)
        XCTAssertEqual(restored.tasks.map(\.state), [.done])
        XCTAssertEqual(Set(restored.sources.map(\.source)), [.jira, .gmail])
        XCTAssertEqual(restored.lastDailySuccess, now)
        restored.apply(.init(tasks: [], sources: [.init(source: .gmail, status: "ok", detail: "Caught up")],
                             summary: "Complete"), at: now, finished: true)
        XCTAssertNotNil(restored.checkpoints?["gmail"])
        XCTAssertNil(restored.coverageNotice)
    }
}
