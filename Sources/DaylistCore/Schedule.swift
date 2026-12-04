import Foundation

public struct RefreshInterval: Codable, Equatable, Sendable {
    public enum Unit: String, Codable, Sendable { case minutes, hours }

    public let amount: Int
    public let unit: Unit

    public init(amount: Int, unit: Unit) {
        self.amount = max(1, amount)
        self.unit = unit
    }

    public var label: String {
        let name = unit == .minutes ? "minute" : "hour"
        return "\(amount) \(amount == 1 ? name : name + "s")"
    }

    func isDue(after lastRefresh: Date?, at now: Date) -> Bool {
        guard let lastRefresh, lastRefresh <= now else { return true }
        let secondsPerUnit: TimeInterval = unit == .minutes ? 60 : 3600
        return now.timeIntervalSince(lastRefresh) >= TimeInterval(max(1, amount)) * secondsPerUnit
    }
}

public enum DailySchedule {
    /// A run belongs to the most recent local 9 a.m. boundary, including yesterday before 9.
    /// Failed/partial scans never advance this boundary. The cooldown avoids wake/network retry storms.
    public static func dueBoundary(at now: Date, hour: Int, minute: Int,
                                   calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now)
        let scheduled = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: today)!
        if now >= scheduled { return scheduled }
        return calendar.date(byAdding: .day, value: -1, to: scheduled)!
    }

    public static func shouldRun(now: Date, lastDailySuccess: Date?, lastAttempt: Date?,
                                 hour: Int = 9, minute: Int = 0, calendar: Calendar = .current) -> Bool {
        if let attempt = lastAttempt, now.timeIntervalSince(attempt) >= 0,
           now.timeIntervalSince(attempt) < 15 * 60 { return false }
        let boundary = dueBoundary(at: now, hour: hour, minute: minute, calendar: calendar)
        return lastDailySuccess == nil || lastDailySuccess! < boundary || lastDailySuccess! > now
    }

    public static func tomorrowMorning(now: Date, hour: Int = 9, minute: Int = 0,
                                       calendar: Calendar = .current) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: tomorrow)!
    }
}

public enum TaskMerger {
    public static func merge(_ incoming: [ExtractedTask], into existing: [TodoItem], at now: Date) -> [TodoItem] {
        guard !incoming.isEmpty else { return existing }
        var result = existing
        var indices: [String: Int] = [:]
        indices.reserveCapacity(existing.count + incoming.count)
        for (index, task) in existing.enumerated() where indices[task.taskKey] == nil {
            indices[task.taskKey] = index
        }
        for task in incoming {
            guard !task.id.isEmpty, !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  SourceLinks.validated(task.sourceURL, source: task.source) != nil else { continue }
            let key = task.source.rawValue + "/" + task.id
            if let index = indices[key] {
                // User decisions always win, including when the model finds an old task again.
                if result[index].productionReview != nil, ProductionReview.canonicalRun(task.deploymentRunURL) == nil,
                   result[index].sourceURL != task.sourceURL || result[index].detail != task.detail || result[index].title != task.title {
                    // A grouped thread can contain several deployments. New wording alone cannot inherit proof.
                    result[index].productionReview = ProductionReview()
                }
                if task.suggestedWorkspace != nil || result[index].title != task.title || result[index].detail != task.detail || result[index].evidence != task.evidence {
                    result[index].suggestedWorkspace = task.suggestedWorkspace
                }
                result[index].title = task.title
                result[index].detail = task.detail
                result[index].evidence = task.evidence
                result[index].sourceURL = task.sourceURL
                if let email = task.accountEmail { result[index].accountEmail = email }
                result[index].due = task.due
                result[index].priority = task.priority
                result[index].lastSeen = now
                result[index].recognizeProductionReview(runURL: task.deploymentRunURL)
            } else {
                var item = TodoItem(id: task.id, title: task.title, detail: task.detail,
                                       source: task.source, sourceURL: task.sourceURL, evidence: task.evidence,
                                       due: task.due, priority: task.priority, firstSeen: now, lastSeen: now)
                item.accountEmail = task.accountEmail
                item.suggestedWorkspace = task.suggestedWorkspace
                item.recognizeProductionReview(runURL: task.deploymentRunURL)
                indices[key] = result.endIndex
                result.append(item)
            }
        }
        // Missing from a limited scan does not mean completed: keep unresolved tasks.
        return result
    }
}
