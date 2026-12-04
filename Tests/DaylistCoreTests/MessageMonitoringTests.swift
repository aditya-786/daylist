import XCTest
@testable import DaylistCore

final class MessageMonitoringTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func finish(_ source: TaskSource, active: Bool, at now: Date, in state: inout SavedState) {
        var report = SourceReport(source: source, status: "ok", detail: "Reviewed new messages")
        report.hasNewMessages = active
        state.applyRefreshBatch(ScanResult(tasks: [], sources: [report], summary: "Reviewed"),
                                finishedSources: [source], at: now)
    }

    func testQuietAndBusySourcesHaveIndependentCadencesAndLeaveDailyRefreshDue() throws {
        var state = SavedState()
        state.settings.sources = [.gmail, .slack, .jira, .github]
        state.setMessageMonitoring(true, at: start)
        var now = start.addingTimeInterval(300)
        XCTAssertFalse(state.scheduleMessageChecks(at: now.addingTimeInterval(-1)))
        XCTAssertTrue(state.scheduleMessageChecks(at: now))
        XCTAssertFalse(state.scheduleMessageChecks(at: now))
        XCTAssertEqual(state.activeRefresh?.ready(at: now), [.gmail, .slack])
        finish(.gmail, active: false, at: now, in: &state)
        finish(.slack, active: true, at: now, in: &state)
        XCTAssertNil(state.activeRefresh)
        XCTAssertNil(state.lastAttempt)
        XCTAssertNil(state.lastDailySuccess)
        XCTAssertNil(state.lastRefreshStopped)
        XCTAssertTrue(state.dailyRefreshDue(at: now))
        XCTAssertEqual(state.messageChecks?["gmail"]?.interval, 600)
        XCTAssertEqual(state.messageChecks?["slack"]?.interval, 300)
        now = now.addingTimeInterval(300)
        XCTAssertTrue(state.scheduleMessageChecks(at: now))
        XCTAssertEqual(state.activeRefresh?.ready(at: now), [.slack])
        finish(.slack, active: true, at: now, in: &state)
        for interval in [1200, 1800, 1800] {
            now = try XCTUnwrap(state.messageChecks?["gmail"]?.nextCheck)
            XCTAssertTrue(state.scheduleMessageChecks(at: now))
            finish(.slack, active: true, at: now, in: &state)
            finish(.gmail, active: false, at: now, in: &state)
            XCTAssertEqual(state.messageChecks?["gmail"]?.interval, TimeInterval(interval))
        }
        now = try XCTUnwrap(state.messageChecks?["gmail"]?.nextCheck)
        XCTAssertTrue(state.scheduleMessageChecks(at: now))
        finish(.gmail, active: true, at: now, in: &state)
        XCTAssertEqual(state.messageChecks?["gmail"]?.interval, 300)
    }

    func testOfflineRestartPreservesTheUnconfirmedIntervalAndCancelPausesChecks() throws {
        var state = SavedState()
        state.settings.sources = [.slack]
        state.setMessageMonitoring(true, at: start)
        let attempt = start.addingTimeInterval(300)
        XCTAssertTrue(state.scheduleMessageChecks(at: attempt))
        let failure = SourceReport(source: .slack, status: "error", detail: "Offline", continuation: .retry)
        state.applyRefreshBatch(.init(tasks: [], sources: [failure], summary: "Waiting"), finishedSources: [.slack], at: attempt)
        state = try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(state))
        XCTAssertFalse(state.scheduleMessageChecks(at: attempt.addingTimeInterval(100)))
        let wake = attempt.addingTimeInterval(12 * 3600)
        XCTAssertTrue(state.scheduleMessageChecks(at: wake))
        let window = try XCTUnwrap(state.activeRefresh?.pending.first?.messageWindow)
        XCTAssertEqual(window.since, Int(start.timeIntervalSince1970))
        XCTAssertEqual(window.through, Int(wake.timeIntervalSince1970))
        state.cancelRefresh(at: wake)
        XCTAssertFalse(state.scheduleMessageChecks(at: wake.addingTimeInterval(3600)))
        XCTAssertNil(state.lastRefreshStopped)
        state.startRefresh(at: wake.addingTimeInterval(3600))
        XCTAssertNil(state.messageChecksPaused)
        XCTAssertEqual(state.activeRefresh?.onlyMessageChecks, false)
    }

    func testNewMessageChecksDoNotPostponeTheFullRefreshInterval() {
        var state = SavedState()
        state.settings.sources = [.gmail, .jira]
        state.settings.refreshInterval = RefreshInterval(amount: 10, unit: .minutes)
        state.lastAttempt = start
        state.setMessageMonitoring(true, at: start)
        XCTAssertTrue(state.scheduleMessageChecks(at: start.addingTimeInterval(300)))
        XCTAssertEqual(state.activeRefresh?.onlyMessageChecks, true)
        XCTAssertFalse(state.scheduleFullRefresh(at: start.addingTimeInterval(599)))
        XCTAssertTrue(state.scheduleFullRefresh(at: start.addingTimeInterval(600)))
        XCTAssertEqual(state.activeRefresh?.onlyMessageChecks, false)
        XCTAssertEqual(state.activeRefresh?.pending.map(\.source), [.gmail, .jira])
    }

    func testDisablingLiveChecksKeepsOldQueuesAndReconnectionDoesNotPoll() {
        var state = SavedState()
        state.settings.sources = [.slack, .gmail]
        state.startRefresh(at: start)
        finish(.slack, active: false, at: start, in: &state)
        let now = start.addingTimeInterval(300)
        XCTAssertTrue(state.scheduleMessageChecks(at: now))
        XCTAssertEqual(state.activeRefresh?.pending.first { $0.source == .gmail }?.messageWindow?.recentOnly, false)
        XCTAssertEqual(state.activeRefresh?.pending.first { $0.source == .slack }?.messageWindow?.recentOnly, true)
        let blocked = SourceReport(source: .slack, status: "unavailable", detail: "Reconnect Slack")
        state.applyRefreshBatch(.init(tasks: [], sources: [blocked], summary: "Checked"), finishedSources: [.slack], at: now)
        XCTAssertEqual(state.messageChecks?["slack"]?.suspended, true)
        _ = state.scheduleMessageChecks(at: now.addingTimeInterval(3600))
        XCTAssertFalse(state.activeRefresh!.pending.contains { $0.source == .slack })
        state.setMessageMonitoring(false, at: now)
        _ = state.finishDisabledMessageChecks(at: now)
        XCTAssertEqual(state.activeRefresh?.pending.map(\.source), [.gmail])
        XCTAssertFalse(state.scheduleMessageChecks(at: now.addingTimeInterval(7200)))
    }

    func testDeselectingSourceDuringRateLimitWaitPreventsFurtherReads() {
        var state = SavedState()
        state.settings.sources = [.gmail, .slack]
        state.setMessageMonitoring(true, at: start)
        let now = start.addingTimeInterval(300)
        _ = state.scheduleMessageChecks(at: now)
        let limited = SourceReport(source: .gmail, status: "error", detail: "Rate limited", continuation: .retry)
        state.applyRefreshBatch(.init(tasks: [], sources: [limited], summary: "Waiting"), finishedSources: [.gmail], at: now)
        finish(.slack, active: false, at: now, in: &state)
        state.setSource(.gmail, enabled: false, at: now)
        XCTAssertNil(state.activeRefresh)
        XCTAssertNil(state.messageChecks?["gmail"])
        let later = now.addingTimeInterval(3600)
        XCTAssertTrue(state.scheduleMessageChecks(at: later))
        XCTAssertEqual(state.activeRefresh?.ready(at: later), [.slack])
    }
}
