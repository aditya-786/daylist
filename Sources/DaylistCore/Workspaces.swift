import Foundation

public struct TaskWorkspace: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
    public static let personal = Self(rawValue: "personal")
    public static let work = Self(rawValue: "work")
    public static let unsorted = Self(rawValue: "unsorted")
}

public struct ConnectionAccount: Codable, Equatable, Sendable {
    public var email: String
    public var suggestedWorkspace: TaskWorkspace?

    public init(email: String, suggestedWorkspace: TaskWorkspace? = nil) {
        self.email = email
        self.suggestedWorkspace = suggestedWorkspace
    }
}

/// A mailbox, Slack workspace, Jira site or GitHub owner. The source alone is
/// the fallback when the provider hasn't identified an account.
public struct TaskOrigin: Hashable, Identifiable, Sendable {
    public let source: TaskSource
    public let identifier: String?
    public var id: String { identifier.map { source.rawValue + "/" + $0 } ?? source.rawValue }

    public init(source: TaskSource) {
        self.source = source
        identifier = nil
    }

    public init(source: TaskSource, email: String) {
        self.source = source
        identifier = Self.email(email)
    }

    public init(_ task: TodoItem) {
        source = task.source
        guard let url = task.safeURL, let host = url.host?.lowercased(),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            identifier = nil
            return
        }
        let path = parts.percentEncodedPath.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        switch source {
        case .gmail, .calendar:
            let queryAccount = parts.queryItems?.first { $0.name == "authuser" }?.value
            let pathAccount = path.firstIndex(of: "u").flatMap { index in
                path.indices.contains(index + 1) ? path[index + 1] : nil
            }
            identifier = Self.email(task.accountEmail) ?? Self.email(queryAccount) ?? Self.email(pathAccount)
        case .slack:
            if host == "app.slack.com" {
                identifier = path.count >= 2 && path[0] == "client" && path[1].hasPrefix("T") ? path[1].uppercased() : nil
            } else {
                identifier = host
            }
        case .jira:
            identifier = host
        case .github:
            identifier = path.count >= 3 && ["issues", "pull", "discussions"].contains(path[2]) ? path[0].lowercased() : nil
        }
    }

    private static func email(_ value: String?) -> String? {
        guard let email = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              email.count <= 254, email.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              !email.hasPrefix("@"), !email.hasSuffix("@"),
              email.rangeOfCharacter(from: .whitespacesAndNewlines.union(.init(charactersIn: "/?#"))) == nil
        else { return nil }
        return email
    }

    var suggestedWorkspace: TaskWorkspace {
        guard source == .gmail || source == .calendar, let identifier,
              let domain = identifier.split(separator: "@").last else { return .work }
        return Self.personalDomains.contains(String(domain)) ? .personal : .work
    }

    private static let personalDomains: Set<String> = [
        "gmail.com", "googlemail.com", "icloud.com", "me.com", "mac.com", "outlook.com", "hotmail.com",
        "live.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com", "pm.me", "fastmail.com"
    ]
}

public extension SavedState {
    var selectedWorkspace: TaskWorkspace {
        guard let selected = settings.selectedWorkspace, selected == .unsorted || lists.contains(where: { $0.id == selected }) else { return .personal }
        return selected
    }

    func workspace(for origin: TaskOrigin) -> TaskWorkspace {
        router.defaultList(for: origin)
    }

    func workspace(for task: TodoItem) -> TaskWorkspace? {
        router.route(task).list
    }

    func origins(for source: TaskSource) -> [TaskOrigin] {
        let stored = tasks.lazy.filter { $0.source == source }.map(TaskOrigin.init)
        let accounts = (knownAccounts?[source.rawValue] ?? []).map { TaskOrigin(source: source, email: $0.email) }
        return Set(stored).union(accounts).filter { $0.identifier != nil }.sorted { $0.id < $1.id }
    }

    mutating func assign(_ origin: TaskOrigin, to workspace: TaskWorkspace?) {
        var assignments = settings.workspaceAssignments ?? [:]
        assignments[origin.id] = workspace
        settings.workspaceAssignments = assignments
    }
}
