import AppKit
import DaylistCore
import SwiftUI

private struct ScanProgressLabel: View {
    @ObservedObject var progress: ScanProgress

    var body: some View {
        Text(progress.message.isEmpty ? "Checking sources…" : progress.message).lineLimit(2)
    }
}

private extension AppPage {
    var isTaskPage: Bool { [.today, .snoozed, .completed, .dismissed].contains(self) }
}

struct MainView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var completions = TaskCompletions()
    @State private var sourceFilter: TaskSource?
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(DaylistStyle.divider).frame(width: 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                header
                AppUpdateBanner(updates: store.updates).padding(.horizontal, DaylistStyle.pageInset)
                if let error = store.errorMessage { errorBanner(error) }
                if store.selectedPage == .organization { OrganizationView() }
                else if store.selectedPage == .connections { ConnectionsView() }
                else if store.selectedPage == .settings { PreferencesView() }
                else { taskList }
            }
            .frame(maxWidth: 1280)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DaylistStyle.canvas)
            .overlay(alignment: .bottomTrailing) { CompletionUndoBanner() }
        }
        .font(.system(size: 14))
        .foregroundStyle(DaylistStyle.ink)
        .background(DaylistStyle.canvas)
        .daylistAppearance(dark: store.darkMode)
        .sheet(item: $store.ruleFromTask) { rule in
            RuleEditor(rule: rule).environmentObject(store).daylistAppearance(dark: store.darkMode)
        }
        .onChange(of: store.selectedPage) {
            sourceFilter = nil
            search = ""
            searchFocused = false
        }
        .onChange(of: store.workspace) {
            sourceFilter = nil
            search = ""
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DaylistMark(size: 34)
                Text("Daylist").font(.system(size: 22, weight: .semibold)).tracking(-0.8)
            }.padding(.leading, 8).padding(.top, 19).padding(.bottom, 16)
            WorkspacePicker().padding(.horizontal, 3)
            navigationGroup("To-dos", pages: [.today, .snoozed, .completed, .dismissed])
            navigationGroup("Manage", pages: [.organization, .connections, .settings])
            Spacer(minLength: 10)
            VStack(alignment: .leading, spacing: 13) {
                if store.previewMode { Label("Sample data", systemImage: "eye").font(.caption).foregroundStyle(DaylistStyle.muted) }
                DarkModeToggle()
                Hairline()
                Button { store.selectedPage = .settings } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(DaylistStyle.muted)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Refresh schedule").font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                            Text(scheduleDescription).font(.system(size: 12, weight: .medium))
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium)).foregroundStyle(DaylistStyle.muted)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Change refresh schedule")
            }.padding(.horizontal, 10).padding(.bottom, 20)
        }
        .padding(.horizontal, 12).frame(width: 204)
        .frame(maxHeight: .infinity).background(DaylistStyle.sidebar)
    }

    private var scheduleDescription: String {
        if store.saved.settings.automatic { return store.scheduleLabel }
        return store.saved.settings.monitorsMessages ? "Message checks on" : "Manual"
    }

    private func navigationGroup(_ title: String, pages: [AppPage]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(DaylistStyle.muted)
                .padding(.horizontal, 11).padding(.bottom, 5)
            ForEach(pages) { page in
                SidebarButton(page: page, selected: store.selectedPage == page,
                              count: page == .today ? store.activeTasks.count : nil) {
                    store.selectedPage = page
                }
            }
        }.padding(.top, 22)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                if store.selectedPage == .today {
                    TimelineView(.everyMinute) { clock in
                        VStack(spacing: 0) {
                            Text(clock.date.formatted(.dateTime.month(.abbreviated)).uppercased())
                                .font(.system(size: 10, weight: .bold)).tracking(0.7)
                            Text(clock.date.formatted(.dateTime.day())).monospacedDigit()
                                .font(.system(size: 25, weight: .semibold)).tracking(-1.1)
                        }.foregroundStyle(DaylistStyle.accentInk).frame(width: 54, height: 56)
                            .background(DaylistStyle.blush, in: RoundedRectangle(cornerRadius: 14))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(clock.date.formatted(date: .complete, time: .omitted))
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.selectedPage == .connections && store.needsSetup ? "Set up Daylist" : store.selectedPage.rawValue)
                        .font(.system(size: 34, weight: .semibold))
                        .tracking(-1.15).accessibilityAddTraits(.isHeader)
                    if store.selectedPage.isTaskPage {
                        HStack(spacing: 7) {
                            Label(store.currentList.name, systemImage: store.currentList.symbol)
                                .fontWeight(.medium).lineLimit(1).truncationMode(.tail)
                            if store.selectedPage == .today {
                                Text("·")
                                TimelineView(.everyMinute) { clock in Text(clock.date.formatted(.dateTime.weekday(.wide))) }
                            }
                        }.font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    } else if let subtitle {
                        Text(subtitle).font(.system(size: 13)).foregroundStyle(DaylistStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 5) {
                    if store.selectedPage == .connections {
                        Button { Task { await store.checkConnections() } } label: {
                            Label(store.isCheckingConnections ? "Checking…" : "Check connections", systemImage: "arrow.clockwise")
                        }.buttonStyle(DaylistButtonStyle(kind: .secondary))
                            .disabled(store.isCheckingConnections || store.signInProgress != nil || store.previewMode)
                    } else if !store.canStartFullRefresh {
                        Button("Cancel scan") { store.cancelScan() }.buttonStyle(DaylistButtonStyle(kind: .secondary))
                    } else if store.selectedPage.isTaskPage {
                        Button { store.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            .buttonStyle(DaylistButtonStyle()).disabled(store.previewMode).keyboardShortcut("r", modifiers: .command)
                    }
                    if store.selectedPage == .today, let date = store.saved.lastSuccess {
                        Text("Updated \(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))")
                            .font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                    }
                }.fixedSize()
            }
            if store.isRefreshing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    ScanProgressLabel(progress: store.scanProgress)
                    if store.selectedPage == .connections && !store.canStartFullRefresh {
                        Button("Cancel scan") { store.cancelScan() }.buttonStyle(.plain).underline()
                    }
                }.font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
            }
        }.padding(.horizontal, DaylistStyle.pageInset).padding(.top, 28).padding(.bottom, 24)
    }

    private var subtitle: String? {
        switch store.selectedPage {
        case .connections:
            return store.needsSetup ? "Sign in, connect your apps, and choose what Daylist scans." : "Choose the apps that supply your to-dos."
        case .organization: return "Route incoming to-dos to a list or hide them with a rule."
        default: return nil
        }
    }

    private var taskList: some View {
        let effects = completions.effects(on: store.selectedPage, in: store)
        let rows = store.tasks(on: store.selectedPage, beforeCompletion: effects.mapValues(\.task))
        let visible = sourceFilter == nil && search.isEmpty ? rows : rows.filter { task in
            (sourceFilter == nil || task.source == sourceFilter) &&
                (search.isEmpty || task.title.localizedCaseInsensitiveContains(search) || task.detail.localizedCaseInsensitiveContains(search))
        }
        let groups = store.selectedPage == .today ? Dictionary(grouping: visible, by: \.priority) : [:]
        return VStack(alignment: .leading, spacing: 0) {
            searchBar.padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 16)
            Hairline()
            if visible.isEmpty {
                emptyState.transition(.opacity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if store.selectedPage == .today {
                            ForEach([TaskPriority.high, .normal, .low], id: \.self) { priority in
                                if let group = groups[priority] {
                                    taskSection(group, effects: effects, priority: priority)
                                }
                            }
                        } else {
                            taskSection(visible, effects: effects)
                        }
                    }.padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 24)
                }.id(store.workspace).transition(.opacity)
            }
        }
    }

    private func taskSection(_ tasks: [TodoItem], effects: [String: TaskCompletion], priority: TaskPriority? = nil) -> some View {
        let lists = store.saved.lists
        let day = Calendar.current.startOfDay(for: .now)
        return Section {
            ForEach(tasks, id: \.taskKey) { task in
                VStack(spacing: 0) {
                    TaskRow(store: store, task: task, lists: lists, day: day,
                            sortingExplanation: store.sortingExplanation(for: task), effect: effects[task.taskKey]) {
                        completions.complete(task, on: store.selectedPage, in: store, reduceMotion: reduceMotion)
                    }.equatable()
                    Hairline()
                }.transition(.opacity)
            }
        } header: {
            HStack(spacing: 7) {
                if let priority {
                    Image(systemName: priority.symbol).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(priority == .high ? DaylistStyle.priority : DaylistStyle.muted).accessibilityHidden(true)
                    Text(priority.sectionTitle).font(.system(size: 13, weight: .semibold))
                    Text(tasks.count.formatted()).font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(DaylistStyle.muted).padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18)
                        .background(DaylistStyle.soft, in: RoundedRectangle(cornerRadius: 5))
                } else {
                    Text(tasks.count == 1 ? "1 task" : "\(tasks.count.formatted()) tasks")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(DaylistStyle.muted)
                }
            }.padding(.top, 21).padding(.bottom, 9).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Hairline()
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { searchFocused = true } label: { Image(systemName: "magnifyingglass").frame(width: 18, height: 25) }
                    .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command).accessibilityLabel("Focus task search")
                TextField("Find a task", text: $search).textFieldStyle(.plain).font(.system(size: 13))
                    .foregroundStyle(DaylistStyle.ink).focused($searchFocused).accessibilityLabel("Find a task")
                if !search.isEmpty {
                    Button { search = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                } else {
                    Text("⌘F").font(.system(size: 10, design: .monospaced)).accessibilityHidden(true)
                }
            }.foregroundStyle(DaylistStyle.muted).padding(.horizontal, 10).frame(height: 33)
                .daylistControl(fill: DaylistStyle.card, border: searchFocused ? DaylistStyle.focus : DaylistStyle.border)
            Menu {
                Button { sourceFilter = nil } label: {
                    if sourceFilter == nil { Label("All sources", systemImage: "checkmark") } else { Text("All sources") }
                }
                let sources = Set(store.workspaceTasks.map(\.source)).union(store.saved.settings.sources)
                ForEach(TaskSource.allCases.filter { sources.contains($0) }) { source in
                    Button { sourceFilter = source } label: {
                        if sourceFilter == source { Label(source.title, systemImage: "checkmark") } else { Text(source.title) }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal.decrease")
                    Text(sourceFilter?.title ?? "All sources").lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(DaylistButtonStyle(kind: .secondary))
                .fixedSize().accessibilityLabel("Filter by source").accessibilityValue(sourceFilter?.title ?? "All sources")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: emptyIcon).font(.system(size: 32, weight: .light))
                .frame(width: 80, height: 80).background(DaylistStyle.soft, in: Circle())
            Text(emptyTitle).font(.system(size: 22, weight: .medium)).tracking(-0.4)
            Text(emptyMessage).font(.system(size: 14)).foregroundStyle(DaylistStyle.muted)
                .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 340)
            if !search.isEmpty || sourceFilter != nil {
                Button("Clear filters") { search = ""; sourceFilter = nil }.buttonStyle(DaylistButtonStyle(kind: .secondary))
            } else if store.saved.lastSuccess == nil && store.selectedPage == .today {
                Button("Choose your sources") { store.selectedPage = .connections }.buttonStyle(DaylistButtonStyle())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, 16)
    }

    private var emptyIcon: String { !search.isEmpty || sourceFilter != nil ? "magnifyingglass" : (store.isRefreshing ? "sparkle.magnifyingglass" : "sun.max") }
    private var emptyTitle: String {
        if !search.isEmpty || sourceFilter != nil { return "No matching tasks" }
        if store.isRefreshing { return "Gathering your day" }
        if store.selectedPage == .today { return store.saved.lastSuccess == nil ? "Create your first list" : "No open tasks in \(store.currentList.name)" }
        return "Nothing here yet"
    }
    private var emptyMessage: String {
        if !search.isEmpty || sourceFilter != nil { return "Try a different word or source to find what you're looking for." }
        if store.isRefreshing { return "To-dos appear here as Daylist finds them. You can close this window while it works." }
        switch store.selectedPage {
        case .snoozed: return "Snooze a task to set it aside. It will return to My day tomorrow morning."
        case .completed: return "Tasks you mark done appear here. You can reopen them at any time."
        case .dismissed: return "Suggestions you dismiss will live here. You can bring them back at any time."
        default: return store.saved.lastSuccess == nil
            ? "Choose your sources, then click Refresh to find requests and follow-ups."
            : "Refresh to check your selected sources for new requests."
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(DaylistStyle.error).padding(.top, 2)
            Text(text).font(.system(size: 12)).foregroundStyle(DaylistStyle.body).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button { store.errorMessage = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(RoundButtonStyle(size: 24)).accessibilityLabel("Dismiss notice")
        }.padding(16).daylistCard(fill: DaylistStyle.soft, border: DaylistStyle.divider)
            .padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 20)
    }
}

struct WorkspacePicker: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var indicator

    var body: some View {
        let others = store.availableLists.filter { $0.id != .personal && $0.id != .work }
        let otherSelected = store.workspace != .personal && store.workspace != .work
        HStack(spacing: 2) {
            ForEach([TodoList.personal, .work]) { list in
                let selected = store.workspace == list.id
                Button { store.selectWorkspace(list.id) } label: {
                    HStack(spacing: 4) {
                        if others.isEmpty || otherSelected {
                            Image(systemName: list.symbol).font(.system(size: 11, weight: .medium))
                        }
                        if !otherSelected { Text(list.name).lineLimit(1) }
                    }
                    .frame(width: otherSelected ? 28 : nil)
                    .frame(maxWidth: otherSelected ? nil : .infinity, minHeight: 28)
                }
                .buttonStyle(ListSegmentStyle(selected: selected, indicator: indicator))
                .accessibilityLabel(list.name).accessibilityIdentifier("workspace.\(list.id.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : []).help("Show \(list.name) to-dos")
            }
            if !others.isEmpty {
                Menu {
                    ForEach(others) { list in
                        Button { store.selectWorkspace(list.id) } label: {
                            Label(list.name, systemImage: store.workspace == list.id ? "checkmark" : list.symbol)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if otherSelected { Text(store.currentList.name).lineLimit(1).truncationMode(.tail) }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .frame(width: otherSelected ? nil : 24)
                    .frame(maxWidth: otherSelected ? .infinity : nil, minHeight: 28)
                }
                .menuStyle(.button).menuIndicator(.hidden)
                .buttonStyle(ListSegmentStyle(selected: otherSelected, indicator: indicator))
                .accessibilityLabel("More lists").accessibilityValue(otherSelected ? store.currentList.name : "")
                .help(otherSelected ? "\(store.currentList.name) · Switch list" : "More lists")
            }
        }
        .padding(3).daylistPill(fill: DaylistStyle.card, border: DaylistStyle.border)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: store.workspace)
        .accessibilityElement(children: .contain).accessibilityLabel("Task list")
    }
}

private struct ListSegmentStyle: ButtonStyle {
    let selected: Bool
    let indicator: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(selected ? DaylistStyle.onAccent : DaylistStyle.body)
            .background {
                if selected {
                    Capsule(style: .circular).fill(configuration.isPressed ? DaylistStyle.accentPressed : DaylistStyle.accent)
                        .matchedGeometryEffect(id: "activeList", in: indicator)
                } else if configuration.isPressed {
                    Capsule(style: .circular).fill(DaylistStyle.strong)
                }
            }
            .contentShape(Capsule())
    }
}

private struct DarkModeToggle: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        Toggle(isOn: Binding(get: { store.darkMode }, set: store.setDarkMode)) {
            Label("Dark mode", systemImage: "moon").font(.system(size: 12))
        }
        .toggleStyle(.switch).controlSize(.small).tint(DaylistStyle.accent)
    }
}

private struct SidebarButton: View {
    let page: AppPage
    let selected: Bool
    let count: Int?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: page.symbol).font(.system(size: 14, weight: selected ? .semibold : .regular)).frame(width: 18)
                    .accessibilityHidden(true)
                Text(page.rawValue).font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if let count, count > 0 {
                    Text(count.formatted()).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(DaylistStyle.muted)
                }
            }
            .foregroundStyle(selected ? DaylistStyle.ink : DaylistStyle.body)
            .padding(.horizontal, 10).frame(height: 33)
            .background(selected ? DaylistStyle.selection : (hovered ? DaylistStyle.strong.opacity(0.65) : .clear),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PreferencesView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                SettingsCard(title: "App updates", symbol: "arrow.down.circle") {
                    AppUpdateSettings(updates: store.updates)
                }
                SettingsCard(title: "Refresh schedule", symbol: "clock") {
                    Toggle(isOn: Binding(get: { store.saved.settings.automatic }, set: { v in store.updateSettings { $0.automatic = v } })) {
                        Text("Refresh automatically").frame(maxWidth: .infinity, alignment: .leading)
                    }.toggleStyle(SwitchToggleStyle(tint: DaylistStyle.accent)).controlSize(.small)
                    Hairline()
                    RefreshFrequencyControls()
                    settingNote("Full refreshes check all selected connections. If a refresh is due, Daylist catches up on launch or wake.")
                    Hairline()
                    Toggle(isOn: Binding(get: { store.launchAtLogin }, set: { store.setLogin($0) })) {
                        Text("Launch Daylist at login").frame(maxWidth: .infinity, alignment: .leading)
                    }.toggleStyle(SwitchToggleStyle(tint: DaylistStyle.accent)).controlSize(.small)
                    if !store.loginStatus.isEmpty { Text(store.loginStatus).font(.system(size: 12)).foregroundStyle(DaylistStyle.error) }
                }
                SettingsCard(title: "New messages", symbol: "envelope") {
                    Toggle(isOn: Binding(get: { store.saved.settings.monitorsMessages }, set: { store.setMessageMonitoring($0) })) {
                        Text("Check Gmail and Slack while my Mac is awake").frame(maxWidth: .infinity, alignment: .leading)
                    }.toggleStyle(SwitchToggleStyle(tint: DaylistStyle.accent)).controlSize(.small)
                    settingNote("Checks the sources you selected about every 5 minutes after activity and up to every 30 minutes when quiet. AI reviews messages only when a check finds them.")
                    if store.saved.messageChecksPaused == true && store.saved.settings.monitorsMessages {
                        settingNote("Message checks are paused until your next refresh.")
                    }
                }
                SettingsCard(title: "Scan scope", symbol: "slider.horizontal.3") {
                    HStack {
                        Text("Look back")
                        Spacer()
                        Picker("Look back", selection: Binding(get: { store.saved.settings.lookbackDays }, set: { v in store.updateSettings { $0.lookbackDays = v } })) {
                            Text("3 days").tag(3); Text("7 days").tag(7); Text("14 days").tag(14); Text("30 days").tag(30)
                        }.labelsHidden().frame(width: 130)
                    }
                    settingNote("Gmail and Slack start with this lookback. Each refresh keeps checking in the background through the time it started. Changing the lookback starts a new search.")
                }.disabled(store.isRefreshing)
                SettingsCard(title: "AI provider", symbol: "sparkle") {
                    AIProviderControls()
                }
                SettingsCard(title: "Codex", symbol: "sparkle") {
                    settingNote(store.saved.settings.codexPath.isEmpty
                                ? "Daylist automatically looks for ChatGPT for Mac and the Codex CLI."
                                : "Preferred executable · \(store.saved.settings.codexPath)")
                    HStack {
                        Button("Choose Codex…", action: store.chooseCodex)
                            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                        if !store.saved.settings.codexPath.isEmpty {
                            Button("Detect automatically") { store.setCodexPath("") }
                                .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                        }
                    }
                }.disabled(store.isRefreshing || store.isCheckingConnections || store.signInProgress != nil)
                SettingsCard(title: "Your data", symbol: "lock") {
                    settingNote("Task titles, source links, short evidence excerpts and your Done/Snooze choices are stored on this Mac. Done and Dismiss only change Daylist.")
                    Button("Show local data folder") { store.showDataFolder() }
                        .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                }
            }.padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 32)
        }.scrollIndicators(.hidden).disabled(store.previewMode)
    }

    private func settingNote(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(DaylistStyle.muted)
            .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
    }
}

private struct RefreshFrequencyControls: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        HStack {
            Text("Frequency")
            Spacer()
            Picker("Refresh frequency", selection: Binding(get: { store.saved.settings.refreshInterval != nil },
                                                           set: { repeats in
                store.setRefreshInterval(repeats ? AppSettings.defaultRefreshInterval : nil)
            })) {
                Text("Daily").tag(false)
                Text("Every…").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 190)
        }

        if let interval = store.saved.settings.refreshInterval {
            RefreshIntervalEditor(interval: interval) { store.setRefreshInterval($0) }
        } else {
            HStack {
                Text("Daily scan time")
                Spacer()
                Picker("Hour", selection: Binding(get: { store.saved.settings.scanHour },
                                                  set: { value in store.updateSettings { $0.scanHour = value } })) {
                    ForEach(0..<24) { Text(String(format: "%02d", $0)).tag($0) }
                }.labelsHidden().frame(width: 70)
                Text(":").foregroundStyle(DaylistStyle.muted)
                Picker("Minute", selection: Binding(get: { store.saved.settings.scanMinute },
                                                    set: { value in store.updateSettings { $0.scanMinute = value } })) {
                    ForEach(0..<60) { Text(String(format: "%02d", $0)).tag($0) }
                }.labelsHidden().frame(width: 70)
            }
        }
    }

}

struct RefreshIntervalEditor: View {
    let interval: RefreshInterval
    let onApply: (RefreshInterval) -> Void
    @State private var amount: String
    @State private var unit: RefreshInterval.Unit

    init(interval: RefreshInterval, onApply: @escaping (RefreshInterval) -> Void) {
        self.interval = interval
        self.onApply = onApply
        _amount = State(initialValue: String(interval.amount))
        _unit = State(initialValue: interval.unit)
    }

    private var draftInterval: RefreshInterval? {
        guard let value = Int(amount.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else { return nil }
        return RefreshInterval(amount: value, unit: unit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("Refresh every")
                Spacer()
                TextField("Interval amount", text: $amount)
                    .labelsHidden().frame(width: 76).onSubmit(applyInterval)
                Picker("Interval unit", selection: $unit) {
                    Text("Minutes").tag(RefreshInterval.Unit.minutes)
                    Text("Hours").tag(RefreshInterval.Unit.hours)
                }.labelsHidden().frame(width: 105)
                Button("Apply", action: applyInterval)
                    .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    .disabled(draftInterval == nil || draftInterval == interval)
            }
            if draftInterval == nil {
                Text("Enter a whole number greater than zero.").foregroundStyle(DaylistStyle.error)
            }
        }
        .onChange(of: interval) {
            amount = String(interval.amount)
            unit = interval.unit
        }
    }

    private func applyInterval() {
        guard let draftInterval, draftInterval != interval else { return }
        onApply(draftInterval)
    }
}

private struct AppUpdateBanner: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        if let update = updates.availableUpdate {
            HStack(spacing: 8) {
                Label("Daylist \(update.version.description) is available", systemImage: "arrow.down.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DaylistStyle.accentInk)
                Spacer(minLength: 4)
                Button(updates.installing ? "Updating…" : "Update…", action: updates.installUpdate)
                    .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    .disabled(updates.installing)
            }
            .padding(10).daylistCard(fill: DaylistStyle.blush, border: DaylistStyle.divider)
            .padding(.bottom, 10)
        }
    }
}

private struct AppUpdateSettings: View {
    @ObservedObject var updates: AppUpdates

    var body: some View {
        HStack {
            Text(updates.installedVersion.map { "Version \($0.description)" } ?? "Development build")
            Spacer()
            Button(updates.state == .checking ? "Checking…" : "Check for Updates") { updates.check() }
                .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                .disabled(updates.state == .checking)
        }
        if case let .failed(message) = updates.state {
            Text(message).foregroundStyle(DaylistStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            Link("View releases on GitHub", destination: DaylistReleases.page)
        } else if updates.state == .checked && updates.availableUpdate == nil {
            Text("Daylist is up to date.").foregroundStyle(DaylistStyle.muted)
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 13) {
                content
            }.padding(17).frame(maxWidth: .infinity, alignment: .leading).daylistCard(border: DaylistStyle.divider)
        }.font(.system(size: 13))
    }
}

struct MenuPanel: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var completions = TaskCompletions()

    var body: some View {
        let (priorities, openCount) = store.menuPriorities
        let effects = completions.effects(on: .today, in: store)
        let rows = effects.isEmpty ? priorities : store.tasks(on: .today, beforeCompletion: effects.mapValues(\.task))
            .prefix(AppStore.menuTaskLimit)
        let countLabel = openCount == 1 ? "1 open task" : "\(openCount) open tasks"
        let lists = store.saved.lists
        let day = Calendar.current.startOfDay(for: .now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                DaylistMark(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top priorities").font(.system(size: 21, weight: .semibold)).tracking(-0.65)
                    Text(priorities.count < openCount ? "\(priorities.count) of \(countLabel)" : countLabel)
                        .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                }
                Spacer()
                if store.isRefreshing { ProgressView().controlSize(.small) }
                if !store.canStartFullRefresh {
                    Button { store.cancelScan() } label: { Image(systemName: "xmark") }
                        .buttonStyle(RoundButtonStyle()).help("Cancel scan").accessibilityLabel("Cancel scan")
                } else {
                    Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(RoundButtonStyle(prominent: true, size: 32)).help("Refresh tasks")
                        .accessibilityLabel("Refresh tasks").disabled(store.previewMode)
                }
            }.padding(.bottom, 13)
            HStack(spacing: 20) {
                WorkspacePicker().frame(maxWidth: 184)
                Spacer(minLength: 0)
                DarkModeToggle()
            }.padding(.bottom, 12)
            if store.previewMode {
                Text("Sample data").font(.system(size: 11)).foregroundStyle(DaylistStyle.muted).padding(.bottom, 6)
            }
            if store.isRefreshing {
                ScanProgressLabel(progress: store.scanProgress).font(.system(size: 12))
                    .foregroundStyle(DaylistStyle.muted).padding(.bottom, 6)
            }
            if let error = store.errorMessage { Text(error).font(.system(size: 12)).foregroundStyle(DaylistStyle.error).lineLimit(3).padding(.bottom, 6) }
            AppUpdateBanner(updates: store.updates)
            Hairline()
            if rows.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "sun.max").font(.system(size: 30, weight: .light))
                        .frame(width: 64, height: 64).background(DaylistStyle.soft, in: Circle())
                    Text(store.isRefreshing ? "Checking sources…" : "No open tasks in \(store.currentList.name)")
                        .font(.system(size: 18, weight: .medium))
                    Text("Open Daylist to choose sources and see your full list.").font(.system(size: 13))
                        .foregroundStyle(DaylistStyle.muted).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, minHeight: 160).transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.taskKey) { task in
                        VStack(spacing: 0) {
                            if task.taskKey != rows.first?.taskKey { Hairline().padding(.leading, 32) }
                            TaskRow(store: store, task: task, lists: lists, day: day, compact: true, effect: effects[task.taskKey]) {
                                completions.complete(task, on: .today, in: store, reduceMotion: reduceMotion)
                            }.equatable()
                        }.transition(.opacity)
                    }
                }.transition(.opacity)
            }
            CompletionUndoBanner(compact: true)
            Hairline()
            HStack(spacing: 12) {
                Button {
                    store.selectedPage = .today
                    showMain()
                } label: {
                    Label(openCount > priorities.count ? "View all \(openCount) to-dos" : "Open Daylist", systemImage: "arrow.up.right")
                }
                    .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                Spacer(minLength: 0)
                if store.saved.settings.automatic {
                    Label(store.scheduleLabel, systemImage: "clock").font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                }
                Menu {
                    Button("Lists & rules") { store.selectedPage = .organization; showMain() }
                    Button("Connections") { store.selectedPage = .connections; showMain() }
                    Button("Settings") { store.selectedPage = .settings; showMain() }
                    Button("Check for Updates…") {
                        store.selectedPage = .settings
                        showMain()
                        store.updates.check()
                    }.disabled(store.previewMode)
                    Divider()
                    Button("Quit Daylist") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape").frame(width: 32, height: 32)
                        .background(DaylistStyle.soft, in: Circle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(DaylistStyle.ink).fixedSize().accessibilityLabel("Daylist options")
            }.padding(.top, 10)
        }.padding(16).frame(width: 420)
            .foregroundStyle(DaylistStyle.ink).background(DaylistStyle.canvas)
            .daylistAppearance(dark: store.darkMode)
    }

    private func showMain() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
