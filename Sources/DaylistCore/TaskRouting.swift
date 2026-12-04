import Foundation

public enum RoutingReason: Equatable, Sendable {
    case manual, assignedSource, referencedAccount, personalAction, workAction, reviewedContent, account, source, unknownAccount
    case rule(UUID)
}

public struct TaskRoute: Equatable, Sendable {
    public let list: TaskWorkspace?
    public let reason: RoutingReason
}

public extension SavedState {
    var router: TaskRouter { TaskRouter(self) }
}

public struct TaskRouter {
    private let lists: Set<TaskWorkspace>
    private let assignments: [String: TaskWorkspace]
    private let accounts: [String: [ConnectionAccount]]
    private let linkedEmails: Set<String>
    private let rules: [(rule: TaskTextRule, term: String)]

    init(_ saved: SavedState) {
        let available = Set(saved.lists.map(\.id))
        lists = available
        assignments = (saved.settings.workspaceAssignments ?? [:]).filter { available.contains($0.value) }
        accounts = saved.knownAccounts ?? [:]
        linkedEmails = Set((accounts["gmail", default: []] + accounts["calendar", default: []]).map { $0.email.lowercased() })
        rules = saved.rules.compactMap { rule in
            let term = Self.matchText(rule.text)
            guard rule.enabled, !term.isEmpty, rule.destination.map(available.contains) ?? true else { return nil }
            return (rule, term)
        }
    }

    private func assignment(for origin: TaskOrigin) -> TaskWorkspace? {
        assignments[origin.id] ?? assignments[origin.source.rawValue]
    }

    private func mailboxList(_ origin: TaskOrigin) -> TaskWorkspace {
        // A linked mailbox can be identified by Calendar before Gmail returns its account label.
        let otherGoogleSource: TaskSource = origin.source == .calendar ? .gmail : .calendar
        for source in [origin.source, otherGoogleSource] {
            if let hint = accounts[source.rawValue]?.first(where: { $0.email.lowercased() == origin.identifier })?.suggestedWorkspace,
               hint == .personal || hint == .work { return hint }
        }
        return origin.suggestedWorkspace
    }

    public func defaultList(for origin: TaskOrigin) -> TaskWorkspace {
        if let manual = assignment(for: origin) { return manual }
        guard origin.source == .gmail || origin.source == .calendar else { return .work }
        if origin.identifier != nil { return mailboxList(origin) }
        let possible = Set((accounts[origin.source.rawValue] ?? []).map { account in
            let candidate = TaskOrigin(source: origin.source, email: account.email)
            return assignment(for: candidate) ?? mailboxList(candidate)
        })
        if possible.count == 1, let only = possible.first { return only }
        return .unsorted
    }

    func matchingRule(for task: TodoItem) -> TaskTextRule? {
        guard !rules.isEmpty else { return nil }
        let fields = [task.title, task.detail, task.evidence].map(Self.matchText)
        return rules.first { entry in
            (entry.rule.source == nil || entry.rule.source == task.source) && fields.contains { $0.contains(entry.term) }
        }?.rule
    }

    public func route(_ task: TodoItem) -> TaskRoute {
        if let manual = task.workspaceOverride, lists.contains(manual) {
            return .init(list: manual, reason: .manual)
        }
        if let rule = matchingRule(for: task) { return .init(list: rule.destination, reason: .rule(rule.id)) }
        let origin = TaskOrigin(task)
        if let manual = assignment(for: origin) { return .init(list: manual, reason: .assignedSource) }
        let action = task.title + "\n" + task.detail
        if Self.matches(Self.teamAction, action) { return .init(list: .work, reason: .workAction) }
        if !linkedEmails.isEmpty && (action.contains("@") || task.evidence.contains("@")) {
            let text = action + "\n" + task.evidence
            let mentions = Self.accountTarget.matches(in: text, range: NSRange(text.startIndex..., in: text))
            let targets = Set(mentions.compactMap { match -> String? in
                let email = (text as NSString).substring(with: match.range(at: 1)).lowercased()
                return linkedEmails.contains(email) ? email : nil
            })
            if targets.count == 1, let target = targets.first {
                let source: TaskSource = task.source == .calendar ? .calendar : .gmail
                let mailbox = TaskOrigin(source: source, email: target)
                return .init(list: defaultList(for: mailbox), reason: .referencedAccount)
            }
        }
        if Self.matches(Self.personalAction, action) { return .init(list: .personal, reason: .personalAction) }
        if let suggestion = task.suggestedWorkspace, suggestion == .personal || suggestion == .work {
            return .init(list: suggestion, reason: .reviewedContent)
        }
        let fallback = defaultList(for: origin)
        if fallback == .unsorted { return .init(list: fallback, reason: .unknownAccount) }
        return .init(list: fallback, reason: task.source == .gmail || task.source == .calendar ? .account : .source)
    }

    private static func matchText(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // A contact in a signature or a CC line is not the account an alert asks the user to secure.
    private static let accountTarget = try! NSRegularExpression(pattern:
        #"\b(?:security (?:activity|alert|check)(?: for)?|(?:secure|recover|protect|verify) (?:the |your )?(?:account|email)(?: (?:for|at))?|(?:google |gmail |email |recovery )?account (?:for|under)|(?:sign[ -]?in|logged in) (?:to|for))[\s:<("'“]+([\w.%+\-]+@[\w.\-]+\.[a-z]{2,})\b"#, options: .caseInsensitive)

    private static let teamAction = try! NSRegularExpression(pattern:
        #"\b(?:(?:customer|cardholder|client)(?:['’]s|[ ]reported)[ ]+(?:card|payment|bill|refund|account|order|booking)|(?:for|affecting) (?:a |the |our )?(?:customer|cardholder)s?\b|(?:support|incident|engineering) ticket|business trip|corporate (?:card|travel)|team (?:offsite|dinner)|company reimbursement|employee expense claim)\b"#, options: .caseInsensitive)

    private static let personalAction = try! NSRegularExpression(pattern: [
        #"\b(?:pay|settle|repay) (?:your |my |the )?[^\n.!?]{0,85}\b(?:card bill|electricity bill|prepaid recharge bill|rent payment|insurance premium)\b"#,
        #"\b(?:your|my) (?:credit card (?:bill|statement)|health insurance|rent payment|savings account|personal (?:portfolio|subscription))\b"#,
        #"\b(?:dinner (?:reservation|booking)|restaurant reservation|dentist appointment|pediatrician appointment|passport[- ]size photos|schengen (?:visa|appointment)|visa appointment|boarding pass|apartment viewing)\b"#,
        #"\b(?:check[ -]?in for [^\n.!?]{0,48}\bflight|(?:renew|cancel|update|review) [^\n.!?]{0,38}\b(?:netflix|youtube premium|apple tv) (?:subscription|payment)|(?:cast|submit) your (?:shareholder|proxy) vote)\b"#
    ].joined(separator: "|"), options: .caseInsensitive)
}
