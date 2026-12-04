import DaylistCore
import SwiftUI

private extension TaskSource {
    var explanation: String {
        switch self {
        case .gmail: return "Email requests and follow-ups"
        case .slack: return "Direct messages, mentions, and replies"
        case .jira: return "Assigned issues and blockers"
        case .calendar: return "Meeting preparation and follow-ups"
        case .github: return "Issues, PR reviews, and deploy approvals for your merges"
        }
    }
}

struct ConnectionsView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if store.needsSetup {
                    SettingsCard(title: "AI provider", symbol: "sparkle") {
                        AIProviderControls(summarizeSavedProvider: true)
                    }
                }
                if store.needsSetup || store.connectorAccess != .ready {
                    ConnectorSetupCard()
                }
                if store.showsSources { directory }
                Label("Daylist saves your tasks and settings on this Mac. Codex connects your apps, and your selected AI provider reviews content for to-dos.",
                      systemImage: "lock").font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
            }.padding(.horizontal, DaylistStyle.pageInset).padding(.bottom, 16)
        }.safeAreaInset(edge: .bottom, spacing: 0) {
            if store.needsSetup {
                VStack(spacing: 0) {
                    Hairline()
                    HStack(spacing: 10) {
                        Button("Set up later") { store.selectedPage = .today }
                            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                        Spacer()
                        Button("Find my to-dos", action: store.finishSetup)
                            .buttonStyle(DaylistButtonStyle()).disabled(!store.canFinishSetup)
                    }.padding(.horizontal, DaylistStyle.pageInset).padding(.vertical, 13)
                }.background(DaylistStyle.canvas)
            }
        }.onAppear { store.checkConnectionsIfStale() }
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 7) {
                Text("Sources").font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(store.saved.settings.sources.count) of \(TaskSource.allCases.count) included in scans")
                    .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
            }
            VStack(spacing: 0) {
                HStack(spacing: Directory.spacing) {
                    Text("Application").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Connection").frame(width: Directory.statusWidth, alignment: .leading)
                    Text("Include").frame(width: Directory.toggleWidth)
                    Color.clear.frame(width: Directory.disclosureWidth, height: 1)
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(DaylistStyle.muted)
                    .padding(.horizontal, Directory.inset).frame(height: 31)
                    .background { Rectangle().fill(DaylistStyle.soft) }
                ForEach(TaskSource.allCases) { source in
                    Hairline()
                    ConnectionRow(source: source)
                }
            }.background(DaylistStyle.card)
                .clipShape(RoundedRectangle(cornerRadius: DaylistStyle.cardRadius))
                .daylistCard(border: DaylistStyle.border)
        }
    }
}

private enum Directory {
    static let spacing: CGFloat = 12
    static let inset: CGFloat = 16
    static let statusWidth: CGFloat = 98
    static let toggleWidth: CGFloat = 45
    static let disclosureWidth: CGFloat = 24
}

private struct ConnectionRow: View {
    @EnvironmentObject var store: AppStore
    let source: TaskSource
    @State private var expanded = false

    private var connection: SourceConnection? { store.connections.first { $0.source == source } }
    private var selected: Bool { store.saved.settings.sources.contains(source) }
    private var connected: Bool { store.connectorAccess == .ready && connection?.connected == true }
    private var report: SourceReport? { store.saved.sources.first { $0.source == source } }
    private var pending: RefreshSession.Pending? {
        store.saved.activeRefresh?.pending.first { $0.source == source && $0.messageWindow?.recentOnly != true }
    }

    private var summary: String {
        if selected, store.saved.settings.monitorsMessages, store.saved.messageChecksPaused != true,
           store.saved.messageChecks?[source.rawValue]?.suspended == true {
            return "Message checks paused"
        }
        if let report, pending != nil || report.status != "ok" { return SourceCoverage.label(for: report, pending: pending) }
        return source.explanation
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Directory.spacing) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 12) {
                        ConnectorIcon(source: source)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(DaylistStyle.ink)
                            Text(summary).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(source.title) settings").accessibilityValue(expanded ? "Expanded" : "Collapsed")
                status.frame(width: Directory.statusWidth, alignment: .leading)
                Group {
                    if connected || selected {
                        Toggle("Include \(source.title) in scans", isOn: Binding(get: { selected }, set: { store.setSource(source, enabled: $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityIdentifier("include.\(source.rawValue)")
                            .disabled(store.connectorAccess != .ready || store.isRefreshing || store.previewMode)
                    } else {
                        Text("—").foregroundStyle(DaylistStyle.disabled).accessibilityLabel("Connect \(source.title) to include it")
                    }
                }.frame(width: Directory.toggleWidth)
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DaylistStyle.muted).frame(width: Directory.disclosureWidth, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Settings for \(source.title)").accessibilityLabel("Show settings for \(source.title)")
                    .accessibilityIdentifier("connection.\(source.rawValue)").accessibilityValue(expanded ? "Expanded" : "Collapsed")
            }.padding(.horizontal, Directory.inset).padding(.vertical, 12)
            if expanded {
                Hairline()
                details.padding(.horizontal, Directory.inset + 8).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading).background { Rectangle().fill(DaylistStyle.soft) }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if connected {
            Label("Connected", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(DaylistStyle.connected)
        } else if let status = setupStatus {
            Text(status).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
        } else {
            connectButton
        }
    }

    private var setupStatus: String? {
        if store.signInProgress != nil { return "Signing in…" }
        if store.isCheckingConnections { return "Checking…" }
        switch store.connectorAccess {
        case .needsCodex: return "Needs Codex"
        case .signedOut: return "Sign-in needed"
        case .unchecked, .unavailable: return "Check needed"
        case .ready: return nil
        }
    }

    private var connectButton: some View {
        Button { store.connect(source) } label: { Label("Connect", systemImage: "plus") }
            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
            .disabled(!store.canConnectSources).accessibilityLabel("Connect \(source.title) with Codex")
    }

    private var connectionHint: String {
        switch store.connectorAccess {
        case .needsCodex: return "Install Codex using the setup options above to connect \(source.title)."
        case .signedOut: return "Sign in with ChatGPT above to connect \(source.title)."
        case .unchecked, .unavailable: return "Choose Check connections above to check source access."
        case .ready:
            if source == .jira { return "Choose Connect and look for Atlassian in ChatGPT to authorize Jira." }
            return "Choose Connect to authorize \(source.title) in ChatGPT, then return to Daylist."
        }
    }

    private var details: some View {
        let origins = store.saved.origins(for: source)
        return VStack(alignment: .leading, spacing: 10) {
            if connected || selected {
                refreshSettings
                Hairline()
            }
            if connected || selected || !origins.isEmpty || store.saved.tasks.contains(where: { $0.source == source }) {
                Text("Send to-dos to").font(.system(size: 12, weight: .semibold))
                assignmentRow(TaskOrigin(source: source))
                ForEach(origins) { origin in assignmentRow(origin) }
            }
            if !connected {
                Text(connectionHint)
                    .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
            }
            if source == .github {
                let count = store.saved.tasks.filter { $0.deploymentCandidate != nil }.count
                if count > 0 {
                    Text(count == 1 ? "One production review is waiting for merge verification." : "\(count) production reviews are waiting for merge verification.")
                        .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                }
            }
            if let report { SourceCoverage(report: report, pending: pending) }
            if selected, store.saved.settings.monitorsMessages, store.saved.messageChecksPaused != true,
               let check = store.saved.messageChecks?[source.rawValue] {
                let retry = store.saved.activeRefresh?.pending.first { $0.source == source }?.retryAt
                let date = max(check.nextCheck, retry ?? .distantPast)
                Text(check.suspended ? (check.issue ?? "Check this connection.") : "Next message check at \(date.formatted(date: .omitted, time: .shortened)).")
                    .font(.system(size: 12)).foregroundStyle(check.suspended ? DaylistStyle.error : DaylistStyle.muted)
            }
        }
    }

    private var refreshSettings: some View {
        let interval = store.saved.settings.connectionRefreshIntervals?[source.rawValue]
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Full refresh schedule").fontWeight(.semibold)
                Spacer()
                Picker("\(source.title) refresh schedule", selection: Binding(get: { interval != nil },
                                                                               set: { custom in
                    store.setConnectionRefreshInterval(custom ? RefreshInterval(amount: 10, unit: .minutes) : nil,
                                                       for: source)
                })) {
                    Text("App schedule").tag(false)
                    Text("Every…").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
            }
            if let interval {
                RefreshIntervalEditor(interval: interval) { store.setConnectionRefreshInterval($0, for: source) }
            } else if store.saved.settings.automatic {
                Text(store.scheduleLabel).foregroundStyle(DaylistStyle.muted)
            }
            if !store.saved.settings.automatic {
                Text("Automatic refresh is off in Settings.").foregroundStyle(DaylistStyle.muted)
            }
        }.font(.system(size: 12)).disabled(store.previewMode)
    }

    private func assignmentRow(_ origin: TaskOrigin) -> some View {
        let label = origin.identifier ?? "Source default"
        let assignment = store.saved.settings.workspaceAssignments?[origin.id]
        let current = assignment.map { store.saved.list($0).name } ?? (origin.identifier == nil ? "Automatic" : "Auto · \(store.saved.list(store.saved.workspace(for: origin)).name)")
        return HStack(spacing: 8) {
            Text(label).font(.system(size: 12)).foregroundStyle(DaylistStyle.body)
                .lineLimit(2).truncationMode(.middle).help(label)
            Spacer(minLength: 0)
            Menu(current) {
                Picker("Task list", selection: Binding(get: { assignment }, set: { store.assign(origin, to: $0) })) {
                    Text("Automatic").tag(nil as TaskWorkspace?)
                    ForEach(store.saved.lists) { list in Text(list.name).tag(Optional(list.id)) }
                }.pickerStyle(.inline)
            }
            .menuStyle(.borderlessButton).fixedSize().font(.system(size: 12, weight: .medium))
            .accessibilityLabel("List for \(label)").accessibilityValue(current)
        }
    }
}

private struct SourceCoverage: View {
    let report: SourceReport
    let pending: RefreshSession.Pending?
    @State private var expanded = false

    static func label(for report: SourceReport, pending: RefreshSession.Pending?) -> String {
        if let retry = pending?.retryAt, retry > Date() {
            return "Retrying at \(retry.formatted(date: .omitted, time: .shortened))"
        }
        if pending != nil { return "Checking in background" }
        switch report.status {
        case "ok": return "Last scan complete"
        case "partial": return report.canResume == true ? "Review paused" : "Partial coverage"
        case "unavailable": return "Source unavailable"
        default: return "Scan needs attention"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: report.status == "ok" ? "checkmark.circle" : (report.canResume == true ? "arrow.clockwise.circle" : "exclamationmark.circle"))
                    Text(Self.label(for: report, pending: pending))
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                }.font(.system(size: 12)).foregroundStyle(report.status == "ok" || report.status == "partial" && report.canResume == true ? DaylistStyle.muted : DaylistStyle.error)
                    .padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                Text(report.detail).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }
}
