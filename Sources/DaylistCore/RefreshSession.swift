import Foundation

public enum ScanContinuation: String, Codable, Sendable {
    case more, retry, stalled, blocked
}

public struct RefreshSession: Codable, Sendable {
    public struct Pending: Codable, Sendable {
        public let source: TaskSource
        public var retryAt: Date?
        public var messageWindow: MessageWindow?
        public var through: Date?
        var failure: ScanContinuation?
        var attempts = 0
    }

    public private(set) var through: Date
    public let lookbackDays: Int
    public private(set) var pending: [Pending]
    public private(set) var onlyMessageChecks: Bool?
    var hadSuccess = false

    public init(through: Date, settings: AppSettings, onlyMessageChecks: Bool = false) {
        self.through = through
        lookbackDays = settings.lookbackDays
        self.onlyMessageChecks = onlyMessageChecks
        pending = onlyMessageChecks ? [] : settings.sources.map { Pending(source: $0) }
    }

    public func ready(at now: Date) -> [TaskSource] {
        pending.filter { ($0.retryAt ?? .distantPast) <= now }.map(\.source)
    }

    mutating func enqueueFullRefresh(_ sources: [TaskSource], at now: Date) {
        let selected = Set(sources)
        if pending.allSatisfy({ selected.contains($0.source) }) { through = now }
        onlyMessageChecks = false
        for source in sources {
            if let index = pending.firstIndex(where: { $0.source == source }) {
                // Keep any provider backoff when a later scheduled run becomes due.
                pending[index].messageWindow = nil
                pending[index].through = now
            } else {
                pending.append(Pending(source: source, through: now))
            }
        }
    }

    mutating func extend(_ source: TaskSource, from start: Date, to end: Date) {
        let index = pending.firstIndex { $0.source == source }
        let recentOnly = index.map { pending[$0].messageWindow?.recentOnly == true } ?? true
        let window = MessageWindow(since: Int(start.timeIntervalSince1970), through: Int(end.timeIntervalSince1970),
                                   recentOnly: recentOnly)
        if let index { pending[index].messageWindow = window }
        else { pending.append(Pending(source: source, messageWindow: window)) }
    }

    mutating func discardRecentOnly() { pending.removeAll { $0.messageWindow?.recentOnly == true } }

    mutating func keepSelected(_ sources: [TaskSource]) { pending.removeAll { !sources.contains($0.source) } }

    mutating func finishPass(for report: inout SourceReport, at now: Date) {
        guard let i = pending.firstIndex(where: { $0.source == report.source }) else { return }
        if pending[i].messageWindow?.recentOnly != true && (report.status == "ok" || report.status == "partial") {
            hadSuccess = true
        }
        switch report.continuation {
        case .more:
            pending[i].attempts = 0
            pending[i].failure = nil
            pending[i].retryAt = nil
        case .retry, .stalled:
            let attempts = pending[i].failure == report.continuation ? min(pending[i].attempts + 1, 6) : 1
            let recentOnly = pending[i].messageWindow?.recentOnly == true
            let delay = min(recentOnly ? 1800 : 900, (recentOnly ? 300 : 30) * (1 << (attempts - 1)))
            pending[i].failure = report.continuation
            pending[i].attempts = attempts
            pending[i].retryAt = now.addingTimeInterval(TimeInterval(delay))
        case .blocked, nil:
            if report.continuation == .blocked { report.status = "error" }
            pending.remove(at: i)
        }
    }
}

extension SavedState {
    public mutating func setSource(_ source: TaskSource, enabled: Bool, at now: Date) {
        guard settings.sources.contains(source) != enabled else { return }
        if enabled {
            settings.sources.append(source)
            if source.supportsMessageChecks && settings.monitorsMessages {
                if messageChecks == nil { messageChecks = [:] }
                messageChecks?[source.rawValue] = MessageCheck(from: now)
            }
        } else {
            settings.sources.removeAll { $0 == source }
            messageChecks?[source.rawValue] = nil
            pruneUnselectedSources(at: now)
        }
        lastSourceRefreshes?[source.rawValue] = nil
        lastDailySuccess = nil
        lastRefreshStopped = nil
    }

    mutating func pruneUnselectedSources(at now: Date) {
        guard var session = activeRefresh, session.pending.contains(where: { !settings.sources.contains($0.source) }) else { return }
        session.keepSelected(settings.sources)
        storeSession(session, at: now)
    }

    public mutating func startRefresh(at now: Date) {
        guard activeRefresh == nil || activeRefresh?.onlyMessageChecks == true, !settings.sources.isEmpty else { return }
        recordSourceRefreshes(settings.sources, at: now)
        lastAttempt = now
        activeRefresh = RefreshSession(through: now, settings: settings)
        resetMessageChecks(at: now)
    }

    public func dailyRefreshDue(at now: Date, calendar: Calendar = .current) -> Bool {
        let lastRun = [lastDailySuccess, lastRefreshStopped].compactMap { $0 }.max()
        return settings.automatic && DailySchedule.shouldRun(now: now, lastDailySuccess: lastRun,
            lastAttempt: lastAttempt, hour: settings.scanHour, minute: settings.scanMinute, calendar: calendar)
    }

    public func scheduledRefreshDue(at now: Date, calendar: Calendar = .current) -> Bool {
        !dueSources(at: now, calendar: calendar).isEmpty
    }

    private func dueSources(at now: Date, calendar: Calendar) -> [TaskSource] {
        guard settings.automatic else { return [] }
        let previousRun = legacyRefreshTime(at: now)
        return settings.sources.filter { source in
            let lastRun = lastSourceRefreshes == nil ? previousRun : lastSourceRefreshes?[source.rawValue]
            if let interval = settings.connectionRefreshIntervals?[source.rawValue] ?? settings.refreshInterval {
                return interval.isDue(after: lastRun, at: now)
            }
            if lastSourceRefreshes == nil { return dailyRefreshDue(at: now, calendar: calendar) }
            return DailySchedule.shouldRun(now: now, lastDailySuccess: lastRun, lastAttempt: lastRun,
                                           hour: settings.scanHour, minute: settings.scanMinute, calendar: calendar)
        }
    }

    private func legacyRefreshTime(at now: Date) -> Date? {
        [lastAttempt, lastDailySuccess, lastRefreshStopped].compactMap { $0 }.filter { $0 <= now }.max()
    }

    private mutating func recordSourceRefreshes(_ sources: [TaskSource], at now: Date) {
        guard !sources.isEmpty else { return }
        if lastSourceRefreshes == nil {
            let previous = legacyRefreshTime(at: now)
            lastSourceRefreshes = previous.map { time in
                Dictionary(uniqueKeysWithValues: settings.sources.map { ($0.rawValue, time) })
            } ?? [:]
        }
        for source in sources { lastSourceRefreshes?[source.rawValue] = now }
    }

    /// Queue due connections between passes without duplicating a full scan that is already reading.
    public mutating func scheduleFullRefresh(at now: Date, calendar: Calendar = .current) -> Bool {
        let pending = activeRefresh?.pending ?? []
        let waitingOnRetries = !pending.isEmpty && pending.allSatisfy { $0.retryAt != nil }
        let sources = dueSources(at: now, calendar: calendar).filter { source in
            guard let existing = pending.first(where: { $0.source == source }) else { return true }
            return existing.messageWindow?.recentOnly == true || waitingOnRetries
        }
        guard !sources.isEmpty else { return false }
        var session = activeRefresh ?? RefreshSession(through: now, settings: settings, onlyMessageChecks: true)
        session.enqueueFullRefresh(sources, at: now)
        activeRefresh = session
        recordSourceRefreshes(sources, at: now)
        lastAttempt = now
        resetMessageChecks(at: now, for: sources)
        return true
    }

    /// One atomic save contains both the tasks and the positions they acknowledge.
    /// A source can finish its pass before another worker has published its first batch.
    public mutating func applyRefreshBatch(_ batch: ScanResult, finishedSources: Set<TaskSource>, at now: Date) {
        guard var session = activeRefresh else { return }
        var update = batch
        let recentOnly = Set(session.pending.filter { $0.messageWindow?.recentOnly == true }.map(\.source))
        for i in update.sources.indices where finishedSources.contains(update.sources[i].source) {
            let report = update.sources[i]
            let window = session.pending.first { $0.source == report.source }?.messageWindow
            messageChecks?[report.source.rawValue]?.record(report, for: window, at: now)
            session.finishPass(for: &update.sources[i], at: now)
        }
        // A completed check for new mail cannot certify that an older backlog was reviewed.
        update.sources.removeAll { recentOnly.contains($0.source) }
        apply(update, at: now, finished: false)
        storeSession(session, at: now)
    }

    public mutating func finishDisabledMessageChecks(at now: Date) -> Bool {
        guard !settings.monitorsMessages, var session = activeRefresh,
              session.pending.contains(where: { $0.messageWindow?.recentOnly == true }) else { return false }
        session.discardRecentOnly()
        storeSession(session, at: now)
        return true
    }

    private mutating func storeSession(_ session: RefreshSession, at now: Date) {
        if session.pending.isEmpty {
            activeRefresh = nil
            if session.onlyMessageChecks == true {
                summary = "Checked for new messages."
                return
            }
            if session.hadSuccess {
                lastSuccess = now
                lastDailySuccess = session.through
            }
            // A terminal connection or coverage issue is surfaced until the next scheduled or manual run.
            lastRefreshStopped = session.through
            summary = "Scan finished."
        } else {
            activeRefresh = session
        }
    }

    public mutating func cancelRefresh(at now: Date) {
        if activeRefresh?.onlyMessageChecks != true {
            let remaining = activeRefresh?.pending.filter { $0.messageWindow?.recentOnly != true }.map(\.source) ?? []
            recordSourceRefreshes(remaining, at: now)
            lastRefreshStopped = now
        }
        activeRefresh = nil
        messageChecksPaused = true
    }
}
