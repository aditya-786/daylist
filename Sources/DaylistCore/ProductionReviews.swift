import Foundation

public enum MergeOwnership: String, Codable, Sendable { case mine, other, unverified }

public struct ProductionReview: Codable, Equatable, Sendable {
    public var runURL: String?
    public var ownership: MergeOwnership?
    public var retryAfter: Date?

    public init(runURL: String? = nil) { self.runURL = runURL }

    private static let production = try! NSRegularExpression(pattern: #"(?i)\b(?:prod|production)\b"#)
    private static let nonProduction = try! NSRegularExpression(pattern: #"(?i)\b(?:pre|non)[-_ ]?(?:prod|production)\b"#)
    private static let testEnvironment = try! NSRegularExpression(pattern: #"(?i)\b(?:staging|stage|sandbox|development|test|qa|preview)\s+(?:deployment|rollout)\b|\b(?:deployment|rollout)\s+(?:to|in|for)\s+(?:staging|stage|sandbox|development|test|qa|preview)\b"#)
    private static let waiting = try! NSRegularExpression(pattern: #"(?im)(?:^|:)\s*([\w. /-]+?)\s+is waiting for your (?:review|approval)\b"#)
    private static let approval = try! NSRegularExpression(pattern: #"""
        (?ix)
        \b(?:review|approv(?:e|al)|sign[-\s]?off|authoriz(?:e|ation))\b
        (?:(?!\b(?:before|after|plan|guide|ticket|report|logs?|checklist|procedure|
                    rollback|failure|process|documentation|pull\srequest)\b)[^:;.!?\n]){0,100}?
        \b(?:deploy(?:ment|ing)?s?|rollouts?)\b
        (?!\s+(?:plan|guide|report|logs?|checklist|procedure|failure|process|documentation)\b)
        |
        \b(?:deployment|rollout)\b[^:;.!?\n]{0,42}?
        \b(?:awaiting|pending|needs?|requires?|waiting\sfor)\s+(?:your\s+)?(?:review|approval)\b
        |
        \b(?:deployments?|rollouts?)\s+(?:approvals?|reviews?)\b
        |
        \b(?:approv(?:e|al\sfor)|review|authorize|sign[-\s]off(?:\s+on)?)\s+(?:the\s+)?prod(?:uction)?\s+release\b
        """#)
    private static let runLink = try! NSRegularExpression(pattern: #"^https://github\.com/([a-zA-Z0-9_-]+)/(?!\.{1,2}/)([a-zA-Z0-9_.-]+)/actions/runs/([1-9][0-9]*)/?$"#)

    public static func canonicalRun(_ value: String?) -> String? {
        guard let value, let match = runLink.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        let s = value as NSString
        return "https://github.com/" + s.substring(with: match.range(at: 1)).lowercased() + "/"
            + s.substring(with: match.range(at: 2)).lowercased() + "/actions/runs/" + s.substring(with: match.range(at: 3))
    }

    static func isRequest(title: String, detail: String, evidence: String) -> Bool {
        func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        func isProd(_ text: String) -> Bool {
            let cleaned = nonProduction.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            return matches(production, cleaned.replacingOccurrences(of: "_", with: "-"))
        }
        // The environment in a GitHub approval notice is more specific than a generated title.
        if let match = waiting.firstMatch(in: evidence, range: NSRange(evidence.startIndex..., in: evidence)) {
            let environment = (evidence as NSString).substring(with: match.range(at: 1))
            if isProd(environment) { return true }
            if evidence.contains(":") { return false }
        }
        // Scope this rule to requests to review a deployment, including short "Approve rollout" titles.
        for text in [title, evidence] where matches(approval, text) {
            if isProd(text) { return true }
            if matches(nonProduction, text) || matches(testEnvironment, text) { return false }
            if [title, evidence, detail].contains(where: isProd) { return true }
        }
        return false
    }
}

public struct DeploymentCandidate: Codable, Equatable, Sendable {
    public let key: String
    public let source: TaskSource
    public let sourceURL: String
    public let runURL: String?
    public let title: String
    public let detail: String
}

public struct DeploymentDecision: Decodable, Sendable {
    public let key: String
    public let runURL: String?
    public let ownership: MergeOwnership
}

public extension TodoItem {
    var belongsInTodoList: Bool { productionReview == nil || productionReview?.ownership == .mine }

    mutating func recognizeProductionReview(runURL: String? = nil) {
        guard productionReview != nil || ProductionReview.isRequest(title: title, detail: detail, evidence: evidence) else { return }
        let link = ProductionReview.canonicalRun(runURL) ?? ProductionReview.canonicalRun(sourceURL)
        if productionReview == nil || (link != nil && link != productionReview?.runURL) {
            productionReview = ProductionReview(runURL: link)
        }
    }

    var deploymentCandidate: DeploymentCandidate? {
        guard state == .open, let review = productionReview, review.ownership != .mine, review.ownership != .other else { return nil }
        return DeploymentCandidate(key: taskKey, source: source, sourceURL: sourceURL, runURL: review.runURL, title: title, detail: detail)
    }
}

public extension SavedState {
    mutating func applyDeploymentDecisions(_ decisions: [DeploymentDecision], requested: [DeploymentCandidate], at date: Date) {
        let input = Dictionary(uniqueKeysWithValues: requested.map { ($0.key, $0) })
        let results = Dictionary(decisions.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for i in tasks.indices {
            guard let candidate = tasks[i].deploymentCandidate, input[candidate.key] == candidate else { continue }
            let answer = results[candidate.key]
            let run = ProductionReview.canonicalRun(answer?.runURL)
            let bound = run != nil && (candidate.runURL == nil || candidate.runURL == run)
            let ownership = bound ? (answer?.ownership ?? .unverified) : .unverified
            if bound { tasks[i].productionReview?.runURL = run }
            tasks[i].productionReview?.ownership = ownership
            tasks[i].productionReview?.retryAfter = ownership == .unverified ? date.addingTimeInterval(6 * 3600) : nil
        }
    }
}
