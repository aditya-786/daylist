import Foundation

public enum TaskSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case gmail, slack, jira, calendar, github
    public var id: String { rawValue }
    public var supportsMessageChecks: Bool { self == .gmail || self == .slack }
    public var title: String {
        switch self {
        case .gmail: return "Gmail"
        case .slack: return "Slack"
        case .jira: return "Jira"
        case .calendar: return "Google Calendar"
        case .github: return "GitHub"
        }
    }
    public var symbol: String {
        switch self {
        case .gmail: return "envelope"
        case .slack: return "number"
        case .jira: return "square.stack.3d.up"
        case .calendar: return "calendar"
        case .github: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

public enum TaskPriority: String, Codable, Sendable { case high, normal, low }
public enum TaskState: String, Codable, Sendable { case open, done, dismissed }

public struct TodoItem: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var source: TaskSource
    public var sourceURL: String
    public var evidence: String
    public var due: String?
    public var priority: TaskPriority
    public var state: TaskState
    public var snoozedUntil: Date?
    public var firstSeen: Date
    public var lastSeen: Date
    public var workspaceOverride: TaskWorkspace?
    public var suggestedWorkspace: TaskWorkspace?
    public var accountEmail: String?
    public var productionReview: ProductionReview?

    public init(id: String, title: String, detail: String = "", source: TaskSource,
                sourceURL: String, evidence: String = "", due: String? = nil,
                priority: TaskPriority = .normal, state: TaskState = .open,
                snoozedUntil: Date? = nil, firstSeen: Date = Date(), lastSeen: Date = Date()) {
        self.id = id; self.title = title; self.detail = detail; self.source = source
        self.sourceURL = sourceURL; self.evidence = evidence; self.due = due
        self.priority = priority; self.state = state; self.snoozedUntil = snoozedUntil
        self.firstSeen = firstSeen; self.lastSeen = lastSeen
        recognizeProductionReview()
    }

    public func isVisible(at now: Date) -> Bool {
        state == .open && belongsInTodoList && (snoozedUntil == nil || snoozedUntil! <= now)
    }

    public var safeURL: URL? { SourceLinks.validated(sourceURL, source: source) }
    public var taskKey: String { source.rawValue + "/" + id }
}

public enum SourceLinks {
    public static func validated(_ string: String, source: TaskSource) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", url.user == nil,
              url.password == nil, url.port == nil, let host = url.host?.lowercased() else { return nil }
        switch source {
        case .gmail: guard host == "mail.google.com" else { return nil }
        case .slack: guard host == "app.slack.com" || host.hasSuffix(".slack.com") else { return nil }
        case .jira: guard host.hasSuffix(".atlassian.net") else { return nil }
        case .calendar: guard host == "calendar.google.com" else { return nil }
        case .github: guard host == "github.com" else { return nil }
        }
        return url
    }
}

public struct ExtractedTask: Codable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var source: TaskSource
    public var sourceURL: String
    public var evidence: String
    public var due: String?
    public var priority: TaskPriority
    public var accountEmail: String?
    public var deploymentRunURL: String?
    public var suggestedWorkspace: TaskWorkspace?
    public init(id: String, title: String, detail: String = "", source: TaskSource,
                sourceURL: String, evidence: String = "", due: String? = nil, priority: TaskPriority = .normal) {
        self.id = id; self.title = title; self.detail = detail; self.source = source
        self.sourceURL = sourceURL; self.evidence = evidence; self.due = due; self.priority = priority
    }
}

public struct SourceReport: Codable, Identifiable, Sendable {
    public var source: TaskSource
    public var status: String
    public var detail: String
    public var canResume: Bool?
    public var continuation: ScanContinuation?
    public var hasNewMessages: Bool?
    public var id: String { source.rawValue }
    public init(source: TaskSource, status: String, detail: String, canResume: Bool? = nil, continuation: ScanContinuation? = nil) {
        self.source = source; self.status = status; self.detail = detail; self.canResume = canResume
        self.continuation = continuation
    }
}

// Only provider positions and record identifiers are saved. A body is fetched
// again when resuming a long record, and its digest guards the saved offset.
public struct SourceCheckpoint: Codable, Sendable {
    public var version: Int
    public var days: Int
    public var streams: [String: SearchPosition]
}

public struct SearchPosition: Codable, Sendable {
    public var start: Int
    public var end: Int
    public var served: Int
    public var cursor: String?
    public var cursorTrail: [String]?
    public var exhausted: Bool
    public var pending: [PendingRead]
    public var reviewed: [String]
    public var slackReviewVersion: Int?
    public var recentWindow: Bool?
    public var seenHits: [String]?
    public var overlapHits: [String]?
}

public struct PendingRead: Codable, Sendable {
    public var key: String
    public var url: String?
    public var retry: Bool?
    public var replyCursor: String?
    public var replyCursorTrail: [String]?
    public var offset: Int?
    public var digest: String?
}

public struct SourceConnection: Codable, Identifiable, Sendable {
    public var source: TaskSource
    public var connected: Bool
    public var installURL: String?
    public var accounts: [ConnectionAccount]?
    public var id: String { source.rawValue }
    public init(source: TaskSource, connected: Bool, installURL: String? = nil) {
        self.source = source; self.connected = connected; self.installURL = installURL
    }
    public var safeInstallURL: URL? {
        guard let value = installURL, let url = URL(string: value), url.scheme == "https",
              url.host == "chatgpt.com", url.user == nil, url.password == nil,
              url.path.hasPrefix("/apps/") else { return nil }
        return url
    }
}

public struct ConnectionResult: Codable, Sendable {
    public var connections: [SourceConnection]
    public var signedIn: Bool?
}

public struct ScanResult: Codable, Sendable {
    public var tasks: [ExtractedTask]
    public var sources: [SourceReport]
    public var summary: String
    public var checkpoints: [String: SourceCheckpoint]?
    public var finishedSources: [TaskSource]?
    public init(tasks: [ExtractedTask], sources: [SourceReport], summary: String, checkpoints: [String: SourceCheckpoint]? = nil) {
        self.tasks = tasks; self.sources = sources; self.summary = summary; self.checkpoints = checkpoints
    }
    public var hasSuccessfulSource: Bool { sources.contains { $0.status == "ok" || $0.status == "partial" } }
    public var isComplete: Bool { !sources.isEmpty && sources.allSatisfy { $0.status == "ok" } }
}

public enum AIProviderKind: String, CaseIterable, Sendable {
    case codex, claude, gemini, custom

    public var title: String {
        switch self {
        case .codex: return "ChatGPT / Codex"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .custom: return "Custom endpoint"
        }
    }

    public var fixedBaseURL: String? {
        switch self {
        case .claude: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .codex, .custom: return nil
        }
    }
}

public struct CustomAIProvider: Codable, Equatable, Sendable {
    public let baseURL: String
    public let model: String
    public var enabled = true
    public var credentialID: UUID?
    public var workspaceID: String?

    public init?(baseURL: String, model: String, workspaceID: String? = nil) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let baseURL = Self.normalizedBaseURL(baseURL) else { return nil }
        self.baseURL = baseURL
        self.model = model
        self.workspaceID = workspaceID
    }

    public static func normalizedBaseURL(_ baseURL: String) -> String? {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.contains(where: \.isWhitespace), !address.contains("\\"),
              var url = URLComponents(string: address), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback) else { return nil }
        url.scheme = scheme
        url.host = host
        guard var normalized = url.url?.absoluteString else { return nil }
        while normalized.hasSuffix("/") { normalized.removeLast() }
        if normalized.hasSuffix("/chat/completions") {
            normalized.removeLast("/chat/completions".count)
        }
        return normalized
    }
}

public struct AppSettings: Codable, Sendable {
    public static let defaultRefreshInterval = RefreshInterval(amount: 90, unit: .minutes)

    public var sources: [TaskSource] = [.gmail, .slack]
    public var scanHour: Int = 9
    public var scanMinute: Int = 0
    public var refreshInterval: RefreshInterval? = AppSettings.defaultRefreshInterval
    public var connectionRefreshIntervals: [String: RefreshInterval]?
    public var lookbackDays: Int = 7
    public var automatic: Bool = true
    public var messageMonitoring: Bool? = true
    public var monitorsMessages: Bool { messageMonitoring ?? automatic }
    public var codexPath = ""
    public var customAIProvider: CustomAIProvider?
    public var selectedAIProvider: String?
    public var savedAIProviders: [String: CustomAIProvider]?
    public var activeAIProvider: AIProviderKind {
        selectedAIProvider.flatMap(AIProviderKind.init(rawValue:))
            ?? (customAIProvider?.enabled == true ? .custom : .codex)
    }

    public func aiConfiguration(for kind: AIProviderKind) -> CustomAIProvider? {
        switch kind {
        case .codex: return nil
        case .custom: return customAIProvider
        case .claude, .gemini: return savedAIProviders?[kind.rawValue]
        }
    }

    public var finishedSetup: Bool?
    public var selectedWorkspace: TaskWorkspace?
    public var darkMode: Bool?
    public var workspaceAssignments: [String: TaskWorkspace]?
    public var customLists: [TodoList]?
    public var textRules: [TaskTextRule]?
    public init() {}
}

public struct SavedState: Codable, Sendable {
    public var version: Int = 1
    public var tasks: [TodoItem] = []
    public var settings = AppSettings()
    public var knownAccounts: [String: [ConnectionAccount]]?
    public var lastAttempt: Date?
    public var lastSuccess: Date?
    public var lastDailySuccess: Date?
    public var lastRefreshStopped: Date?
    public var lastSourceRefreshes: [String: Date]?
    public var activeRefresh: RefreshSession?
    public var messageChecks: [String: MessageCheck]?
    public var messageChecksPaused: Bool?
    public var sources: [SourceReport] = []
    public var checkpoints: [String: SourceCheckpoint]?
    public var summary: String = "Your day, gathered in one place."
    public init() {}

    public mutating func apply(_ result: ScanResult, at now: Date, finished: Bool) {
        tasks = TaskMerger.merge(result.tasks, into: tasks, at: now)
        var reports = sources
        for report in result.sources {
            reports.removeAll { $0.source == report.source }
            reports.append(report)
        }
        sources = reports
        if let updates = result.checkpoints {
            checkpoints = (checkpoints ?? [:]).merging(updates) { _, new in new }
        }
        summary = result.summary
        if !result.tasks.isEmpty || (finished && result.hasSuccessfulSource) { lastSuccess = now }
        if finished && result.hasSuccessfulSource { lastDailySuccess = now }
    }

    public var coverageNotice: String? {
        let gaps = sources.filter { settings.sources.contains($0.source) && $0.status != "ok" }
        guard !gaps.isEmpty else { return nil }
        let names = gaps.map { $0.source.title }.joined(separator: " and ")
        if gaps.contains(where: { $0.status == "error" || $0.status == "unavailable" }) {
            return "\(names) couldn't finish. See Connections for details."
        }
        return "\(names) still had items to check when the scan stopped. Refresh will pick up where it left off."
    }
}
