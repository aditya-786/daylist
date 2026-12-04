import Foundation

public struct TodoList: Identifiable, Equatable, Codable, Sendable {
    public let id: TaskWorkspace
    public var name: String
    public var symbol: String

    public init(id: TaskWorkspace = .init(rawValue: UUID().uuidString), name: String, symbol: String = "folder") {
        self.id = id
        self.name = name
        self.symbol = symbol
    }

    public static let personal = Self(id: .personal, name: "Personal", symbol: "house")
    public static let work = Self(id: .work, name: "Work", symbol: "briefcase")
    public static let unsorted = Self(id: .unsorted, name: "Unsorted", symbol: "tray")
}

public struct TaskTextRule: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var text: String
    public var source: TaskSource?
    /// A nil destination hides matching tasks from the lists.
    public var destination: TaskWorkspace?
    public var enabled: Bool

    public init(id: UUID = UUID(), text: String = "", source: TaskSource? = nil, destination: TaskWorkspace? = .personal, enabled: Bool = true) {
        self.id = id
        self.text = text
        self.source = source
        self.destination = destination
        self.enabled = enabled
    }
}

public extension SavedState {
    var lists: [TodoList] { [.personal, .work] + (settings.customLists ?? []) }
    var rules: [TaskTextRule] { settings.textRules ?? [] }

    func list(_ id: TaskWorkspace) -> TodoList {
        lists.first { $0.id == id } ?? .unsorted
    }

    func listNameAvailable(_ name: String, for id: TaskWorkspace) -> Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && !(lists + [.unsorted]).contains {
            $0.id != id && $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) ==
                value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
    }

    @discardableResult mutating func putList(_ list: TodoList) -> Bool {
        guard ![.personal, .work, .unsorted].contains(list.id), listNameAvailable(list.name, for: list.id) else { return false }
        var entry = list
        entry.name = list.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var custom = settings.customLists ?? []
        if let index = custom.firstIndex(where: { $0.id == list.id }) { custom[index] = entry }
        else { custom.append(entry) }
        settings.customLists = custom
        return true
    }

    mutating func removeList(_ id: TaskWorkspace) {
        guard settings.customLists?.contains(where: { $0.id == id }) == true else { return }
        settings.customLists?.removeAll { $0.id == id }
        settings.textRules?.removeAll { $0.destination == id }
        settings.workspaceAssignments = settings.workspaceAssignments?.filter { $0.value != id }
        for i in tasks.indices where tasks[i].workspaceOverride == id { tasks[i].workspaceOverride = nil }
        if settings.selectedWorkspace == id { settings.selectedWorkspace = .personal }
    }

    @discardableResult mutating func putRule(_ rule: TaskTextRule) -> Bool {
        var entry = rule
        entry.text = rule.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entry.text.isEmpty, entry.destination == nil || lists.contains(where: { $0.id == entry.destination }) else { return false }
        var ordered = rules
        if let index = ordered.firstIndex(where: { $0.id == entry.id }) { ordered[index] = entry }
        else { ordered.append(entry) }
        settings.textRules = ordered
        return true
    }

    mutating func moveRule(_ id: UUID, by offset: Int) {
        var ordered = rules
        guard let i = ordered.firstIndex(where: { $0.id == id }), ordered.indices.contains(i + offset) else { return }
        ordered.swapAt(i, i + offset)
        settings.textRules = ordered
    }

    func preview(rule: TaskTextRule) -> [TodoItem] {
        var draft = self
        var enabled = rule
        enabled.enabled = true
        guard draft.putRule(enabled) else { return [] }
        let router = draft.router
        let destinations = Set(draft.lists.map(\.id))
        return tasks.filter {
            $0.state == .open && $0.belongsInTodoList &&
            !($0.workspaceOverride.map(destinations.contains) ?? false) && router.matchingRule(for: $0)?.id == rule.id
        }
    }
}
