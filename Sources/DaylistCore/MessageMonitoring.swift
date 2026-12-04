import Foundation

/// The provider positions live in SourceCheckpoint. These dates only schedule the next read.
public struct MessageCheck: Codable, Sendable {
    public internal(set) var through: Date
    private(set) var confirmedThrough: Date
    public internal(set) var nextCheck: Date
    public internal(set) var interval: TimeInterval = 300
    public internal(set) var issue: String?
    public internal(set) var suspended = false
    private var awaitingActivity = false

    init(from start: Date) {
        through = start
        confirmedThrough = start
        nextCheck = start.addingTimeInterval(interval)
    }

    mutating func open(at now: Date) {
        through = now
        nextCheck = now.addingTimeInterval(interval)
        awaitingActivity = true
    }

    mutating func record(_ report: SourceReport, for window: MessageWindow?, at now: Date) {
        if report.status == "unavailable" || report.continuation == .blocked ||
            (report.status == "error" && report.continuation == nil) {
            suspended = true
            issue = report.detail
            return
        }
        issue = (report.continuation == .stalled || report.continuation == .retry) ? report.detail : nil
        guard let window, window.through == Int(through.timeIntervalSince1970), awaitingActivity,
              let active = report.hasNewMessages else { return }
        confirmedThrough = through
        interval = active ? 300 : min(1800, interval * 2)
        nextCheck = now.addingTimeInterval(interval)
        awaitingActivity = false
    }
}

public struct MessageWindow: Codable, Sendable {
    public let since: Int
    public let through: Int
    public let recentOnly: Bool
}

extension SavedState {
    mutating func resetMessageChecks(at now: Date, for sources: [TaskSource]? = nil) {
        messageChecksPaused = nil
        guard settings.monitorsMessages else { messageChecks = nil; return }
        var checks = sources == nil ? [:] : messageChecks ?? [:]
        for source in (sources ?? settings.sources) where source.supportsMessageChecks {
            checks[source.rawValue] = MessageCheck(from: now)
        }
        messageChecks = checks
    }

    public mutating func setMessageMonitoring(_ enabled: Bool, at now: Date) {
        settings.messageMonitoring = enabled
        resetMessageChecks(at: now)
        if !enabled && activeRefresh?.onlyMessageChecks == true { activeRefresh = nil }
    }

    /// Called between bounded passes as well as while idle. A slow historical scan
    /// and a dozen wake/activation notifications still have just one owner per queue.
    @discardableResult
    public mutating func scheduleMessageChecks(at now: Date) -> Bool {
        guard settings.monitorsMessages, messageChecksPaused != true else { return false }
        var checks = messageChecks ?? [:]
        var changed = false
        let initialStart = min(now, activeRefresh?.through ?? lastAttempt ?? now)
        for source in settings.sources where source.supportsMessageChecks {
            let key = source.rawValue
            var check: MessageCheck
            if let existing = checks[key] {
                check = existing
            } else {
                // On upgrade, cover arrivals since the last refresh, including time asleep.
                check = MessageCheck(from: initialStart)
                checks[key] = check
                changed = true
            }
            let retry = activeRefresh?.pending.first { $0.source == source }?.retryAt
            guard !check.suspended, check.nextCheck <= now, (retry ?? .distantPast) <= now else { continue }
            if activeRefresh == nil {
                activeRefresh = RefreshSession(through: now, settings: settings, onlyMessageChecks: true)
            }
            activeRefresh?.extend(source, from: check.confirmedThrough, to: now)
            check.open(at: now)
            checks[key] = check
            changed = true
        }
        if changed { messageChecks = checks }
        return changed
    }
}
