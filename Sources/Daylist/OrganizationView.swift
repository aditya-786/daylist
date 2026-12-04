import DaylistCore
import SwiftUI

private enum OrganizerSheet: Identifiable {
    case list(TodoList), rule(TaskTextRule), hidden
    var id: String {
        switch self {
        case .list(let list): return list.id.rawValue
        case .rule(let rule): return rule.id.uuidString
        case .hidden: return "hidden"
        }
    }
}

struct OrganizationView: View {
    @EnvironmentObject var store: AppStore
    @State private var sheet: OrganizerSheet?
    @State private var removal: OrganizerSheet?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        sectionTitle("Your lists")
                        Spacer()
                        Button { sheet = .list(TodoList(name: "")) } label: { Label("New list", systemImage: "plus") }
                            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: min(3, store.availableLists.count)),
                              alignment: .leading, spacing: 12) {
                        ForEach(store.availableLists) { list in listCard(list) }
                    }
                }
                Hairline()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        sectionTitle("Text rules")
                        Spacer()
                        Button {
                            sheet = .rule(TaskTextRule(destination: store.workspace == .unsorted ? .personal : store.workspace))
                        } label: { Label("New rule", systemImage: "plus") }
                            .buttonStyle(DaylistButtonStyle(compact: true))
                    }
                    if store.saved.rules.isEmpty {
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: "text.magnifyingglass").font(.system(size: 21)).foregroundStyle(DaylistStyle.muted)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Sort by a word or phrase").font(.system(size: 15, weight: .semibold))
                                Text("For example, send “credit card bill” to Personal or hide a recurring notification.")
                                    .font(.system(size: 13)).foregroundStyle(DaylistStyle.muted).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).daylistCard(fill: DaylistStyle.soft, border: DaylistStyle.divider)
                    } else {
                        Text("The first enabled match wins. Tasks you’ve moved by hand stay in their list.")
                            .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                        VStack(spacing: 0) {
                            ForEach(store.saved.rules) { rule in
                                if rule.id != store.saved.rules.first?.id { Hairline() }
                                ruleRow(rule)
                            }
                        }.daylistCard()
                    }
                    if !store.organization.hidden.isEmpty {
                        Button { sheet = .hidden } label: {
                            Label("Review hidden to-dos (\(store.organization.hidden.count))", systemImage: "eye.slash")
                        }.buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    }
                }
            }.padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 32).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $sheet) { item in
            Group {
                switch item {
                case .list(let list): ListEditor(list: list)
                case .rule(let rule): RuleEditor(rule: rule)
                case .hidden: HiddenTasksView()
                }
            }.environmentObject(store).daylistAppearance(dark: store.darkMode)
        }
        .alert(removalTitle, isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("Remove", role: .destructive) {
                switch item {
                case .list(let list): store.editOrganization { $0.removeList(list.id) }
                case .rule(let rule): store.editOrganization { $0.settings.textRules?.removeAll { $0.id == rule.id } }
                case .hidden: break
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            if case .list = item {
                Text("Rules that send tasks here will be removed. Daylist will sort those tasks again and keep their completion and snooze choices.")
            } else {
                Text("Matching tasks will follow the remaining rules and automatic sorting.")
            }
        }
    }

    private var removalTitle: String {
        switch removal {
        case .list(let list): return "Remove “\(list.name)”?"
        case .rule(let rule): return "Remove the rule for “\(rule.text)”?"
        default: return ""
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }

    private func listCard(_ list: TodoList) -> some View {
        let count = store.organization.byList[list.id]?.filter { $0.isVisible(at: Date.now) }.count ?? 0
        return HStack(alignment: .top, spacing: 4) {
            Button {
                store.selectWorkspace(list.id)
                store.selectedPage = .today
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: list.symbol).font(.system(size: 15, weight: .medium))
                        .foregroundStyle(DaylistStyle.accentInk).frame(width: 34, height: 34)
                        .background(DaylistStyle.blush, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(list.name).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        Text("\(count) open").font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open \(list.name)")
            if store.saved.settings.customLists?.contains(where: { $0.id == list.id }) == true {
                Menu {
                    Button("Edit list") { sheet = .list(list) }
                    Button("Remove list…", role: .destructive) { removal = .list(list) }
                } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for \(list.name)")
            }
        }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).daylistCard()
    }

    private func ruleRow(_ rule: TaskTextRule) -> some View {
        let list = rule.destination.map(store.saved.list)
        return HStack(spacing: 12) {
            Button { sheet = .rule(rule) } label: {
                HStack(spacing: 12) {
                    Image(systemName: list?.symbol ?? "eye.slash").frame(width: 34, height: 34)
                        .background(DaylistStyle.soft, in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Contains “\(rule.text)”").font(.system(size: 14, weight: .medium)).lineLimit(2)
                        Text((rule.source?.title ?? "All sources") + "  →  " + (list?.name ?? "Hide from lists"))
                            .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted).lineLimit(2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Edit rule").opacity(rule.enabled ? 1 : 0.65)
            Toggle("Enable rule for \(rule.text)", isOn: Binding(get: { rule.enabled }, set: { enabled in
                store.editOrganization { state in
                    if let i = state.settings.textRules?.firstIndex(where: { $0.id == rule.id }) { state.settings.textRules?[i].enabled = enabled }
                }
            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            Menu {
                Button("Edit rule") { sheet = .rule(rule) }
                Button("Move up") { store.editOrganization { $0.moveRule(rule.id, by: -1) } }.disabled(rule.id == store.saved.rules.first?.id)
                Button("Move down") { store.editOrganization { $0.moveRule(rule.id, by: 1) } }.disabled(rule.id == store.saved.rules.last?.id)
                Divider()
                Button("Remove rule…", role: .destructive) { removal = .rule(rule) }
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Options for rule \(rule.text)")
        }.padding(14)
    }
}

private struct EditorField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain).font(.system(size: 14)).padding(11).daylistCard()
    }
}

struct RuleEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool
    @State private var rule: TaskTextRule

    init(rule: TaskTextRule) { _rule = State(initialValue: rule) }

    var body: some View {
        let exists = store.saved.rules.contains { $0.id == rule.id }
        let valid = !rule.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 17) {
            Text(exists ? "Edit text rule" : "New text rule").font(.system(size: 23, weight: .semibold))
            VStack(alignment: .leading, spacing: 7) {
                Text("When the task contains").fontWeight(.medium)
                TextField("A word or phrase", text: $rule.text).modifier(EditorField()).focused($focus)
                    .accessibilityLabel("Text to match")
                Text("Matches the title, description or source excerpt, regardless of case.")
                    .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
            }
            HStack {
                Text("Look in")
                Spacer()
                Picker("Look in", selection: $rule.source) {
                    Text("All sources").tag(nil as TaskSource?)
                    ForEach(TaskSource.allCases) { source in Text(source.title).tag(Optional(source)) }
                }.labelsHidden().fixedSize()
            }
            HStack {
                Text("Then")
                Spacer()
                Picker("Rule action", selection: $rule.destination) {
                    ForEach(store.saved.lists) { list in Label("Show in \(list.name)", systemImage: list.symbol).tag(Optional(list.id)) }
                    Divider()
                    Label("Hide from all lists", systemImage: "eye.slash").tag(nil as TaskWorkspace?)
                }.labelsHidden().lineLimit(1).frame(maxWidth: 265, alignment: .trailing)
            }
            Hairline()
            MatchPreview(tasks: valid ? store.saved.preview(rule: rule) : [], hasText: valid)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true)).keyboardShortcut(.cancelAction)
                Button("Save rule") {
                    if store.editOrganization({ _ = $0.putRule(rule) }) { dismiss() }
                }.buttonStyle(DaylistButtonStyle(compact: true)).disabled(!valid).keyboardShortcut(.defaultAction)
            }
        }.font(.system(size: 14)).foregroundStyle(DaylistStyle.ink).padding(24).frame(width: 460)
            .background(DaylistStyle.canvas).onAppear { focus = true }
    }
}

private struct MatchPreview: View {
    let tasks: [TodoItem]
    let hasText: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Preview", systemImage: "eye").font(.system(size: 13, weight: .semibold))
                Spacer()
                if hasText { Text(tasks.count == 1 ? "1 open match" : "\(tasks.count) open matches").monospacedDigit() }
            }
            if !hasText || tasks.isEmpty {
                Text(hasText ? "No open tasks would follow this rule yet." : "Enter a phrase to see the to-dos that would follow this rule.")
            } else {
                ForEach(tasks.prefix(3), id: \.taskKey) { task in
                    Label(task.title, systemImage: task.source.symbol).lineLimit(1).help(task.title)
                }
            }
        }.font(.system(size: 12)).foregroundStyle(DaylistStyle.body).padding(14)
            .frame(maxWidth: .infinity, alignment: .leading).daylistCard(fill: DaylistStyle.soft, border: DaylistStyle.divider)
    }
}

struct ListEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var list: TodoList
    @State private var firstRule: TaskTextRule
    @FocusState private var focus: Bool

    init(list: TodoList) {
        _list = State(initialValue: list)
        _firstRule = State(initialValue: TaskTextRule(destination: list.id))
    }

    private static let symbols = [("folder", "Folder"), ("airplane", "Travel"), ("creditcard", "Finance"),
                                  ("hammer", "Projects"), ("house", "Home"), ("heart", "Health"),
                                  ("book", "Learning"), ("cart", "Shopping")]

    var body: some View {
        let exists = store.saved.lists.contains { $0.id == list.id }
        let valid = store.saved.listNameAvailable(list.name, for: list.id)
        let hasRule = !firstRule.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 16) {
            Text(exists ? "Edit list" : "New list").font(.system(size: 23, weight: .semibold))
            VStack(alignment: .leading, spacing: 7) {
                Text("List name").fontWeight(.medium)
                TextField("e.g. Travel", text: $list.name).modifier(EditorField()).focused($focus).accessibilityLabel("List name")
                if !valid && !list.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("A list with this name already exists.").font(.caption).foregroundStyle(DaylistStyle.error)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("Icon").fontWeight(.medium)
                HStack(spacing: 7) {
                    ForEach(Self.symbols, id: \.0) { symbol, name in
                        Button { list.symbol = symbol } label: {
                            Image(systemName: symbol).frame(width: 36, height: 36)
                                .foregroundStyle(list.symbol == symbol ? DaylistStyle.accent : DaylistStyle.body)
                                .daylistCard(fill: DaylistStyle.soft, border: list.symbol == symbol ? DaylistStyle.accent : DaylistStyle.divider)
                        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
                            .accessibilityAddTraits(list.symbol == symbol ? .isSelected : [])
                    }
                }
            }
            if !exists {
                Hairline()
                VStack(alignment: .leading, spacing: 7) {
                    Text("Send matching to-dos here").fontWeight(.medium)
                    TextField("Optional word or phrase", text: $firstRule.text).modifier(EditorField()).accessibilityLabel("Optional first rule")
                    if hasRule {
                        MatchPreview(tasks: initialMatches, hasText: true)
                    } else {
                        Text("You can also move tasks here by hand or add rules later.")
                            .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true)).keyboardShortcut(.cancelAction)
                Button(exists ? "Save list" : "Create list") {
                    if store.editOrganization({ saved in
                        guard saved.putList(list) else { return }
                        if !exists && hasRule { _ = saved.putRule(firstRule) }
                    }) { dismiss() }
                }.buttonStyle(DaylistButtonStyle(compact: true)).disabled(!valid).keyboardShortcut(.defaultAction)
            }
        }.font(.system(size: 14)).foregroundStyle(DaylistStyle.ink).padding(24).frame(width: 460)
            .background(DaylistStyle.canvas).onAppear { focus = true }
    }

    private var initialMatches: [TodoItem] {
        var draft = store.saved
        var candidate = list
        if !draft.listNameAvailable(candidate.name, for: candidate.id) { candidate.name = candidate.id.rawValue }
        guard draft.putList(candidate) else { return [] }
        return draft.preview(rule: firstRule)
    }
}

private struct HiddenTasksView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Hidden to-dos").font(.system(size: 23, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true)).keyboardShortcut(.cancelAction)
            }
            if store.organization.hidden.isEmpty {
                Text("No to-dos are hidden by your rules.").foregroundStyle(DaylistStyle.muted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(store.organization.hidden, id: \.taskKey) { task in
                            HStack {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(task.title).font(.system(size: 14, weight: .medium))
                                    Text(store.sortingExplanation(for: task)).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Menu("Move to…") {
                                    ForEach(store.saved.lists) { list in Button(list.name) { store.move(task, to: list.id) } }
                                }.fixedSize()
                            }.padding(.vertical, 4)
                            Hairline()
                        }
                    }
                }
            }
        }.foregroundStyle(DaylistStyle.ink).padding(24).frame(width: 520, height: 400, alignment: .topLeading)
            .background(DaylistStyle.canvas)
    }
}
