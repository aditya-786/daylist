import AppKit
import Combine
import DaylistCore
import ServiceManagement
import SwiftUI

@MainActor
final class AppStore: ObservableObject {
    typealias BridgeCall = @MainActor (String, Data, String, (@MainActor @Sendable (Data) async throws -> Void)?,
                                       @escaping @MainActor @Sendable (String) -> Void) async throws -> Data
    @Published var saved: SavedState {
        didSet {
            stateRevision &+= 1
            if !settingPreparedState, cachedOrganization != nil,
               oldValue.tasks != saved.tasks || oldValue.settings.textRules != saved.settings.textRules ||
               oldValue.settings.customLists != saved.settings.customLists || oldValue.knownAccounts != saved.knownAccounts ||
               oldValue.settings.workspaceAssignments != saved.settings.workspaceAssignments {
                cachedOrganization = nil
            }
        }
    }
    @Published var isRefreshing = false
    @Published var isCheckingConnections = false
    let scanProgress = ScanProgress()
    let updates = AppUpdates()
    @Published var errorMessage: String?
    @Published var connections: [SourceConnection] = []
    @Published private(set) var connectorAccess: ConnectorAccess = .unchecked
    @Published private(set) var signInProgress: String?
    @Published var loginStatus = ""
    @Published var launchAtLogin = false
    @Published var selectedPage: AppPage = .today
    @Published var ruleFromTask: TaskTextRule?
    @Published private(set) var completionUndo: CompletionUndo?
    private let storage: StateFile
    private let diskWrites = DispatchQueue(label: "dev.daylist.state-writes", qos: .userInitiated)
    private let callBridge: BridgeCall
    private let providerKeys: ProviderKeys
    private var canSave = true
    private var stateRevision: UInt64 = 0
    private var settingPreparedState = false
    private var backgroundCommit: Task<Bool, Error>?
    private var scanTask: Task<Void, Never>?
    private var startingFullRefresh = false
    private var fullRefreshRequested = false
    private var macAwake = true
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastConnectionsCheck: Date?
    private var awaitingConnection: TaskSource?
    private var connectionTask: Task<Void, Never>?
    private var signInTask: Task<Void, Never>?
    private var deploymentTask: Task<Void, Never>?
    private var deploymentRetryAt = Date.distantPast
    private var completionUndoExpiry: Task<Void, Never>?
    private let allowAutomaticStart: Bool
    let previewMode: Bool

    private var cachedOrganization: OrganizedTasks?
    var organization: OrganizedTasks {
        if let cachedOrganization { return cachedOrganization }
        let result = OrganizedTasks(saved)
        cachedOrganization = result
        return result
    }
    var workspaceTasks: [TodoItem] { organization.byList[workspace] ?? [] }
    var workspace: TaskWorkspace { saved.selectedWorkspace }
    var currentList: TodoList { saved.list(workspace) }
    var availableLists: [TodoList] {
        saved.lists + (organization.byList[.unsorted]?.isEmpty == false || workspace == .unsorted ? [.unsorted] : [])
    }
    var darkMode: Bool { saved.settings.darkMode ?? false }
    var needsSetup: Bool { saved.settings.finishedSetup == false }
    var showsSources: Bool {
        if AIProviderKind.allCases.contains(where: { saved.settings.aiConfiguration(for: $0)?.credentialID != nil }) {
            return true
        }
        switch connectorAccess {
        case .signedOut, .ready, .unavailable: return true
        case .unchecked, .needsCodex: return false
        }
    }
    var canFinishSetup: Bool {
        canSave && needsSetup && connectorAccess == .ready && connections.contains {
            $0.connected && saved.settings.sources.contains($0.source)
        }
    }
    var activeTasks: [TodoItem] { tasks(on: .today) }
    static let menuTaskLimit = 5
    var menuPriorities: (tasks: ArraySlice<TodoItem>, total: Int) {
        let open = activeTasks
        return (open.prefix(Self.menuTaskLimit), open.count)
    }

    func tasks(on page: AppPage, at now: Date = Date(), beforeCompletion: [String: TodoItem] = [:]) -> [TodoItem] {
        if page == .today, beforeCompletion.isEmpty {
            return organization.openTasks[workspace]?.visible(at: now) ?? []
        }
        let items = beforeCompletion.isEmpty ? workspaceTasks : workspaceTasks.map { task in
            task.state == .done ? beforeCompletion[task.taskKey] ?? task : task
        }
        switch page {
        case .snoozed: return items.filter { $0.state == .open && ($0.snoozedUntil ?? .distantPast) > now }
        case .completed: return items.filter { $0.state == .done }
        case .dismissed: return items.filter { $0.state == .dismissed }
        case .organization, .connections, .settings: return []
        case .today: break
        }
        return items.filter { $0.isVisible(at: now) }.sorted(by: OrganizedTasks.priorityOrder)
    }
    var sourcesLabel: String { saved.settings.sources.map(\.title).joined(separator: ", ") }
    var canStartFullRefresh: Bool { !isRefreshing || (!startingFullRefresh && saved.activeRefresh?.onlyMessageChecks == true) }
    var scheduleLabel: String {
        if let interval = saved.settings.refreshInterval { return "Every \(interval.label)" }
        let time = String(format: "%02d:%02d", saved.settings.scanHour, saved.settings.scanMinute)
        return "Daily at \(time)"
    }

    init(arguments: [String] = ProcessInfo.processInfo.arguments, providerKeys: ProviderKeys = .keychain,
         callBridge: @escaping BridgeCall = { command, data, path, batch, progress in
        try await BridgeRunner().run(command: command, request: data, codex: path, batch: batch, progress: progress)
    }) {
        self.callBridge = callBridge
        self.providerKeys = providerKeys
        previewMode = arguments.contains("--preview")
        allowAutomaticStart = !arguments.contains("--no-auto-scan")
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Daylist", isDirectory: true)
        let stateURL: URL
        if let index = arguments.firstIndex(of: "--state"), arguments.indices.contains(index + 1) {
            stateURL = URL(fileURLWithPath: arguments[index + 1])
        } else { stateURL = folder.appendingPathComponent("state.json") }
        storage = StateFile(url: stateURL)
        if previewMode {
            saved = SavedState()
            loadPreview()
            return
        }
        var initial = SavedState()
        var loadError: String?
        do { initial = try storage.load() }
        catch { loadError = "Could not read the saved list. The original file is preserved at \(stateURL.path)."; canSave = false }
        if !FileManager.default.fileExists(atPath: stateURL.path) {
            initial.settings.finishedSetup = false
            initial.settings.sources = []
        }
        saved = initial
        if needsSetup { selectedPage = .connections }
        errorMessage = loadError ?? initial.coverageNotice
        launchAtLogin = SMAppService.mainApp.status == .enabled
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSchedule() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setMacAwake(false) }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setMacAwake(true) }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkSchedule() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.selectedPage == .connections { self?.checkConnectionsIfStale() }
                self?.checkSchedule()
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.scanTask?.cancel()
                self?.connectionTask?.cancel()
                self?.deploymentTask?.cancel()
                self?.signInTask?.cancel()
            }
        })
        checkConnectionsIfStale()
        if allowAutomaticStart { updates.checkIfDue() }
    }

    func setMacAwake(_ awake: Bool) {
        macAwake = awake
        if awake { checkSchedule() }
        else { scanTask?.cancel(); deploymentTask?.cancel() }
    }

    func checkSchedule() {
        objectWillChange.send() // Wake expired snoozes, even when no scan is needed.
        if allowAutomaticStart && macAwake && !previewMode { updates.checkIfDue() }
        guard !previewMode, canSave, !needsSetup, !connectorAccess.needsSignInOrInstall,
              allowAutomaticStart, macAwake, !isRefreshing, !saved.settings.sources.isEmpty else { return }
        let now = Date()
        if saved.messageChecksPaused != true && (saved.settings.automatic || saved.settings.monitorsMessages || saved.activeRefresh != nil) {
            checkProductionReviews()
        }
        var next = saved
        if next.scheduleFullRefresh(at: now) || next.scheduleMessageChecks(at: now) {
            runActiveRefresh(.scheduled(onlyMessages: next.activeRefresh?.onlyMessageChecks == true))
        } else if saved.activeRefresh.map({ $0.onlyMessageChecks != true || !$0.ready(at: now).isEmpty }) == true {
            runActiveRefresh(.resume)
        }
    }

    func refresh() {
        guard !previewMode, canSave, canStartFullRefresh else { return }
        if needsSetup || connectorAccess.needsSignInOrInstall {
            selectedPage = .connections
            checkConnectionsIfStale()
            return
        }
        if isRefreshing {
            fullRefreshRequested = true
            scanTask?.cancel()
            return
        }
        guard !saved.settings.sources.isEmpty else {
            selectedPage = .connections; errorMessage = "Choose a source to scan in Connections."; return
        }
        runActiveRefresh(.manual)
    }

    private enum RefreshStart {
        case manual, resume, scheduled(onlyMessages: Bool)
    }

    private func runActiveRefresh(_ start: RefreshStart) {
        let onlyMessages: Bool
        switch start {
        case .manual:
            startingFullRefresh = true
            onlyMessages = false
        case .resume:
            startingFullRefresh = false
            onlyMessages = saved.activeRefresh?.onlyMessageChecks == true
        case .scheduled(let messagesOnly):
            startingFullRefresh = !messagesOnly
            onlyMessages = messagesOnly
        }
        isRefreshing = true
        errorMessage = nil
        scanProgress.update(onlyMessages ? "Checking for new messages…" : "Checking your sources…")
        scanTask = Task { [self] in
            defer {
                startingFullRefresh = false
                isRefreshing = false
                scanTask = nil
                if fullRefreshRequested {
                    fullRefreshRequested = false
                    refresh()
                }
            }
            do {
                switch start {
                case .manual:
                    try await saveInBackground { state in
                        state.startRefresh(at: Date())
                        return true
                    }
                    checkProductionReviews(retryUnverified: true)
                case .scheduled:
                    try await saveInBackground { state in
                        let now = Date()
                        return state.scheduleFullRefresh(at: now) || state.scheduleMessageChecks(at: now)
                    }
                case .resume:
                    break
                }
                while saved.activeRefresh != nil {
                    try Task.checkCancellation()
                    let now = Date()
                    let automatic = allowAutomaticStart && macAwake && !connectorAccess.needsSignInOrInstall
                    if try await saveInBackground({ state in
                        state.finishDisabledMessageChecks(at: now) ||
                            (automatic && (state.scheduleFullRefresh(at: now) || state.scheduleMessageChecks(at: now)))
                    }) { continue }
                    guard let session = saved.activeRefresh else { break }
                    let sources = session.ready(at: now)
                    if let retry = session.pending.compactMap(\.retryAt).min(), sources.isEmpty {
                        if session.onlyMessageChecks == true { return } // The local timer will wake it when due.
                        let names = session.pending.filter { $0.retryAt == retry }.map { $0.source.title }.joined(separator: " and ")
                        scanProgress.update("\(names) will retry at \(retry.formatted(date: .omitted, time: .shortened)).")
                        // Recheck wall time after wake, even if a monotonic sleep spans the night.
                        try await Task.sleep(for: .seconds(min(30, max(0, retry.timeIntervalSince(now)))))
                    } else {
                        try await scanPass(sources, session: session)
                    }
                }
                errorMessage = saved.coverageNotice
                scanProgress.update(errorMessage == nil ? "Your list is up to date." : "Scan progress saved.")
            } catch is CancellationError {
                scanProgress.update("Scan paused at the last saved batch.")
                errorMessage = saved.coverageNotice
            }
            catch { errorMessage = error.localizedDescription; scanProgress.update("Couldn't finish the scan.") }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        deploymentTask?.cancel()
        saved.cancelRefresh(at: Date())
        persist()
    }

    private struct ProviderRequest: Encodable, Sendable {
        let provider: String?
        let baseURL: String
        let model: String?
        let apiKey: String?
        let workspaceID: String?
    }

    private struct ScanRequest: Encodable {
        let sources: [TaskSource]
        let lookbackDays: Int
        let through: Int
        let sourceThrough: [String: Int]
        let messageWindows: [String: MessageWindow]
        let checkpoints: [String: SourceCheckpoint]
        let previousTasks: [TodoItem]
        let inference: ProviderRequest?
    }

    private func scanPass(_ sources: [TaskSource], session: RefreshSession) async throws {
        let selected = Set(sources)
        let snapshot = saved
        var finished = Set<TaskSource>()
        let result: ScanResult
        do {
            let inference: ProviderRequest?
            let kind = snapshot.settings.activeAIProvider
            if kind == .codex {
                inference = nil
            } else {
                guard let provider = snapshot.settings.aiConfiguration(for: kind) else {
                    throw DaylistError.message("Save \(kind.title) in Settings → AI provider.")
                }
                inference = try savedProviderRequest(provider, kind: kind)
            }
            let request = try await Task.detached(priority: .userInitiated) {
                var windows = [String: MessageWindow]()
                var cutoffs = [String: Int]()
                for item in session.pending where selected.contains(item.source) {
                    windows[item.source.rawValue] = item.messageWindow
                    if let through = item.through { cutoffs[item.source.rawValue] = Int(through.timeIntervalSince1970) }
                }
                let keys = Set(sources.map(\.rawValue))
                let payload = ScanRequest(sources: sources, lookbackDays: session.lookbackDays,
                                          through: Int(session.through.timeIntervalSince1970), sourceThrough: cutoffs,
                                          messageWindows: windows,
                                          checkpoints: (snapshot.checkpoints ?? [:]).filter { keys.contains($0.key) },
                                          previousTasks: snapshot.tasks.filter { selected.contains($0.source) },
                                          inference: inference)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                return try encoder.encode(payload)
            }.value
            try Task.checkCancellation()
            let data = try await callBridge("scan", request, snapshot.settings.codexPath, { data in
                let batch = try await Self.decodeScanResult(data)
                let completed = Set(batch.finishedSources ?? []).subtracting(finished)
                try await self.commit(batch, finished: completed)
                finished.formUnion(completed)
            }) { [weak self] message in self?.scanProgress.update(message) }
            try Task.checkCancellation()
            result = try await Self.decodeScanResult(data)
        } catch let error as DaylistError {
            try Task.checkCancellation()
            let action: ScanContinuation
            switch error {
            case .temporary: action = .retry
            case .message: action = .blocked
            case .codexMissing:
                connectorAccess = .needsCodex
                action = .blocked
            case .signInRequired:
                connectorAccess = .signedOut
                action = .blocked
            }
            let reports = sources.map { SourceReport(source: $0, status: "error", detail: error.localizedDescription,
                                                     canResume: saved.checkpoints?[$0.rawValue] != nil, continuation: action) }
            result = ScanResult(tasks: [], sources: reports, summary: "Scan interrupted.")
        }
        // Workers normally finish independently. A helper that exits between its last
        // batch and final result must retry only the workers that were still outstanding.
        let remaining = selected.subtracting(finished)
        guard !remaining.isEmpty else { return }
        var final = result
        final.tasks = result.tasks.filter { remaining.contains($0.source) }
        final.sources = result.sources.filter { remaining.contains($0.source) }
        final.checkpoints = result.checkpoints?.filter { key, _ in remaining.contains { $0.rawValue == key } }
        for missing in remaining.subtracting(final.sources.map(\.source)) {
            final.sources.append(SourceReport(source: missing, status: "error", detail: "The helper returned no result for this source.",
                                              continuation: .stalled))
        }
        try await commit(final, finished: remaining)
    }

    private static func decodeScanResult(_ data: Data) async throws -> ScanResult {
        try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(ScanResult.self, from: data)
        }.value
    }

    private func commit(_ result: ScanResult, finished: Set<TaskSource>) async throws {
        try await saveInBackground(rebuildTasks: !result.tasks.isEmpty) { state in
            guard state.activeRefresh != nil else { return false }
            state.applyRefreshBatch(result, finishedSources: finished, at: Date())
            return true
        }
        if !result.tasks.isEmpty { checkProductionReviews() }
    }

    private struct PreparedState: Sendable {
        let state: SavedState
        let write: StateFile.StagedWrite
        let organization: OrganizedTasks?
    }

    @discardableResult
    func saveInBackground(rebuildTasks: Bool = false,
                          _ change: @escaping @Sendable (inout SavedState) -> Bool) async throws -> Bool {
        while true {
            try Task.checkCancellation()
            let revision = stateRevision
            let snapshot = saved
            let file = storage
            let prepared = try await Task.detached(priority: .userInitiated) { () throws -> PreparedState? in
                var next = snapshot
                guard change(&next) else { return nil }
                let organization = rebuildTasks ? OrganizedTasks(next) : nil
                return PreparedState(state: next, write: try file.stage(next), organization: organization)
            }.value
            guard let prepared else {
                if revision == stateRevision { return false }
                continue
            }
            do {
                if try await commitPrepared(prepared, revision: revision) { return true }
            } catch {
                diskWrites.async { prepared.write.discard() }
                throw error
            }
            diskWrites.async { prepared.write.discard() }
        }
    }

    private func commitPrepared(_ prepared: PreparedState, revision: UInt64) async throws -> Bool {
        // Keep background writes ordered through publication. Foreground saves use the same disk queue.
        while let pending = backgroundCommit { _ = try? await pending.value }
        try Task.checkCancellation()
        guard revision == stateRevision else { return false }
        let commit = Task { @MainActor in
            defer { backgroundCommit = nil }
            try Task.checkCancellation()
            guard revision == stateRevision else { return false }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                diskWrites.async { continuation.resume(with: Result { try prepared.write.commit() }) }
            }
            // A foreground save may have landed while the file was being replaced.
            guard revision == stateRevision else { return false }
            settingPreparedState = true
            saved = prepared.state
            settingPreparedState = false
            if let organization = prepared.organization { cachedOrganization = organization }
            return true
        }
        backgroundCommit = commit
        let published = try await withTaskCancellationHandler {
            try await commit.value
        } onCancel: { commit.cancel() }
        try Task.checkCancellation()
        return published
    }

    private struct DeploymentRequest: Encodable {
        let sources: [TaskSource]
        let candidates: [DeploymentCandidate]
    }

    private struct DeploymentResponse: Decodable { let decisions: [DeploymentDecision] }

    func checkProductionReviews(retryUnverified: Bool = false) {
        guard !previewMode, canSave, !needsSetup, !connectorAccess.needsSignInOrInstall,
              macAwake, deploymentTask == nil, saved.settings.sources.contains(.github),
              retryUnverified || deploymentRetryAt <= Date() else { return }
        func pending(excluding attempted: Set<String>) -> [DeploymentCandidate] {
            let now = Date()
            return Array(saved.tasks.lazy.filter { task in
                !attempted.contains(task.taskKey) && (retryUnverified || (task.productionReview?.retryAfter ?? .distantPast) <= now)
            }.compactMap(\.deploymentCandidate).prefix(8))
        }
        let first = pending(excluding: [])
        guard !first.isEmpty else { return }
        deploymentTask = Task {
            defer { deploymentTask = nil }
            var candidates = first, attempted = Set<String>()
            while !candidates.isEmpty, !Task.isCancelled, macAwake, saved.settings.sources.contains(.github) {
                var decisions = [DeploymentDecision]()
                do {
                    let request = DeploymentRequest(sources: saved.settings.sources, candidates: candidates)
                    let response = try await callBridge("deployments", try JSONEncoder().encode(request), saved.settings.codexPath, nil) { _ in }
                    decisions = try JSONDecoder().decode(DeploymentResponse.self, from: response).decisions
                } catch { /* A failed read leaves the review hidden and eligible for retry. */ }
                guard !Task.isCancelled, macAwake else { return }
                let checked = decisions, requested = candidates
                do {
                    try await saveInBackground(rebuildTasks: true) { state in
                        state.applyDeploymentDecisions(checked, requested: requested, at: Date())
                        return true
                    }
                }
                catch is CancellationError { return }
                catch { errorMessage = error.localizedDescription; deploymentRetryAt = Date().addingTimeInterval(1800); return }
                if decisions.isEmpty { deploymentRetryAt = Date().addingTimeInterval(1800); return }
                attempted.formUnion(candidates.map(\.key))
                candidates = pending(excluding: attempted)
            }
        }
    }

    private func save(_ next: SavedState) throws {
        try diskWrites.sync { try storage.save(next) }
        saved = next
    }

    func checkConnectionsIfStale() {
        let stale = lastConnectionsCheck.map { Date().timeIntervalSince($0) > 60 } ?? true
        if !previewMode, !isRefreshing, !isCheckingConnections, signInProgress == nil, stale || awaitingConnection != nil {
            connectionTask = Task { await checkConnections() }
        }
    }

    func checkConnections() async {
        guard !previewMode, !isCheckingConnections, signInProgress == nil else { return }
        isCheckingConnections = true
        defer {
            isCheckingConnections = false
            checkSchedule()
        }
        do {
            let data = try await callBridge("connections", Data("{}".utf8), saved.settings.codexPath, nil) { _ in }
            try Task.checkCancellation()
            let result = try JSONDecoder().decode(ConnectionResult.self, from: data)
            connections = result.connections
            connectorAccess = result.signedIn == false ? .signedOut : .ready
            if connections.contains(where: { $0.source == awaitingConnection && $0.connected }) { awaitingConnection = nil }
            if result.connections.contains(where: { $0.accounts != nil }) {
                do {
                    try await saveInBackground(rebuildTasks: true) { state in
                        var known = state.knownAccounts ?? [:]
                        for connection in result.connections {
                            guard let accounts = connection.accounts else { continue }
                            let source = connection.source
                            let current = Set(accounts.map(\.email))
                            let used = Set(state.tasks.filter { $0.source == source }.compactMap { TaskOrigin($0).identifier })
                            // A removed account's saved tasks keep the list suggested by its original label.
                            let historical = (known[source.rawValue] ?? []).filter { used.contains($0.email) && !current.contains($0.email) }
                            known[source.rawValue] = (accounts + historical).sorted { $0.email < $1.email }
                        }
                        guard !known.isEmpty, state.knownAccounts != known else { return false }
                        state.knownAccounts = known
                        return true
                    }
                } catch is CancellationError {
                    return
                } catch {
                    errorMessage = "Your changes couldn't be saved: \(error.localizedDescription)"
                }
            }
            lastConnectionsCheck = Date()
        } catch is CancellationError {
            return
        } catch DaylistError.codexMissing {
            connectorAccess = .needsCodex
        } catch {
            connectorAccess = .unavailable(error.localizedDescription)
        }
    }

    func signIn() {
        guard !previewMode, !isRefreshing, !isCheckingConnections, signInTask == nil else { return }
        signInProgress = "Opening ChatGPT sign-in…"
        signInTask = Task { [self] in
            defer { signInProgress = nil; signInTask = nil }
            do {
                _ = try await callBridge("sign-in", Data("{}".utf8), saved.settings.codexPath, nil) { [weak self] message in
                    self?.signInProgress = message
                }
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch DaylistError.codexMissing {
                connectorAccess = .needsCodex
                return
            } catch {
                connectorAccess = .unavailable(error.localizedDescription)
                return
            }
            signInProgress = nil
            await checkConnections()
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func chooseCodex() {
        let picker = NSOpenPanel()
        picker.title = "Choose the Codex executable"
        picker.prompt = "Use Codex"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard CodexExecutable.isExecutable(at: url.path) else {
            errorMessage = "Choose an executable Codex file."
            return
        }
        setCodexPath(url.path)
    }

    func setCodexPath(_ path: String) {
        guard !isRefreshing, !isCheckingConnections, signInProgress == nil else { return }
        updateSettings { $0.codexPath = path }
        connections = []
        connectorAccess = .unchecked
        lastConnectionsCheck = nil
        checkConnectionsIfStale()
    }

    func finishSetup() {
        guard canFinishSetup else { return }
        var next = saved
        next.settings.finishedSetup = true
        let connected = Set(connections.filter(\.connected).map(\.source))
        next.settings.sources.removeAll { !connected.contains($0) }
        do { try save(next) }
        catch { errorMessage = error.localizedDescription; return }
        selectedPage = .today
        refresh()
    }

    func setSource(_ source: TaskSource, enabled: Bool) {
        guard !isRefreshing else { return }
        if !enabled && (source == .gmail || source == .github) { deploymentTask?.cancel() }
        saved.setSource(source, enabled: enabled, at: Date())
        persist()
        if enabled && (source == .gmail || source == .github) { checkProductionReviews(retryUnverified: true) }
    }

    func updateSettings(_ change: (inout AppSettings) -> Void) { change(&saved.settings); persist() }

    func loadProviderModels(kind: AIProviderKind = .custom, baseURL: String, apiKey: String,
                            useSavedKey: Bool, workspaceID: String? = nil) async throws -> [String] {
        guard !previewMode, kind != .codex,
              let baseURL = CustomAIProvider.normalizedBaseURL(kind.fixedBaseURL ?? baseURL) else {
            throw DaylistError.message("Enter a valid base URL to load models.")
        }
        let enteredKey = try Self.validatedProviderKey(apiKey)
        let key: String?
        if !enteredKey.isEmpty {
            key = enteredKey
        } else if useSavedKey, let savedProvider = saved.settings.aiConfiguration(for: kind),
                  savedProvider.baseURL == baseURL, savedProvider.credentialID != nil {
            key = try providerKeys.read(savedProvider)
        } else {
            key = nil
        }
        let request = try JSONEncoder().encode(providerRequest(kind: kind, baseURL: baseURL, model: nil,
                                                               apiKey: key, workspaceID: workspaceID))
        let response = try await callBridge("provider-models", request, "", nil) { _ in }
        return try JSONDecoder().decode([String].self, from: response)
    }

    func testProviderConnection() async throws {
        let kind = saved.settings.activeAIProvider
        guard !previewMode, let provider = saved.settings.aiConfiguration(for: kind) else {
            throw DaylistError.message("Save your API provider before testing the connection.")
        }
        let request = try JSONEncoder().encode(savedProviderRequest(provider, kind: kind))
        _ = try await callBridge("provider-test", request, "", nil) { _ in }
    }

    private func savedProviderRequest(_ provider: CustomAIProvider, kind: AIProviderKind) throws -> ProviderRequest {
        guard kind.fixedBaseURL.map({ $0 == provider.baseURL }) != false else {
            throw DaylistError.message("Save \(kind.title) again in Settings → AI provider.")
        }
        let key = try provider.credentialID.map { _ in try providerKeys.read(provider) }
        return try providerRequest(kind: kind, baseURL: provider.baseURL, model: provider.model, apiKey: key,
                                   workspaceID: provider.workspaceID)
    }

    private func providerRequest(kind: AIProviderKind, baseURL: String, model: String?, apiKey: String?,
                                 workspaceID: String?) throws -> ProviderRequest {
        if kind.fixedBaseURL != nil, apiKey?.isEmpty != false {
            throw DaylistError.message("Enter a \(kind.title) API key.")
        }
        return ProviderRequest(provider: kind == .custom ? nil : kind.rawValue, baseURL: baseURL,
                               model: model, apiKey: apiKey, workspaceID: try Self.validatedWorkspaceID(workspaceID, for: kind))
    }

    func setAIProvider(_ provider: CustomAIProvider?, kind: AIProviderKind = .custom,
                       apiKey: String, useSavedKey: Bool) throws {
        guard !previewMode, canSave else { throw DaylistError.message("Daylist can’t save settings right now.") }
        let previous = provider == nil ? nil : saved.settings.aiConfiguration(for: kind)
        var next = saved
        var inserted: CustomAIProvider?
        if var provider {
            guard kind != .codex, kind.fixedBaseURL.map({ $0 == provider.baseURL }) != false else {
                throw DaylistError.message("Choose the provider’s API endpoint.")
            }
            provider.enabled = true
            provider.workspaceID = try Self.validatedWorkspaceID(provider.workspaceID, for: kind)
            let key = try Self.validatedProviderKey(apiKey)
            provider.credentialID = useSavedKey && previous?.baseURL == provider.baseURL ? previous?.credentialID : nil
            if kind.fixedBaseURL != nil, key.isEmpty, provider.credentialID == nil {
                throw DaylistError.message("Enter a \(kind.title) API key.")
            }
            if !key.isEmpty {
                provider.credentialID = UUID()
                try providerKeys.insert(provider, key)
                inserted = provider
            }
            if kind == .custom {
                next.settings.customAIProvider = provider
            } else {
                var configurations = next.settings.savedAIProviders ?? [:]
                configurations[kind.rawValue] = provider
                next.settings.savedAIProviders = configurations
            }
            next.settings.selectedAIProvider = kind.rawValue
        } else {
            next.settings.selectedAIProvider = AIProviderKind.codex.rawValue
        }
        if next.settings.activeAIProvider != .custom {
            next.settings.customAIProvider?.enabled = false
        }
        do { try save(next) }
        catch {
            if let inserted { providerKeys.remove(inserted) }
            throw DaylistError.message("Daylist couldn’t save the AI provider settings.")
        }
        if let previous, let identifier = previous.credentialID,
           identifier != next.settings.aiConfiguration(for: kind)?.credentialID {
            providerKeys.remove(previous)
        }
    }

    private static func validatedWorkspaceID(_ workspaceID: String?, for kind: AIProviderKind) throws -> String? {
        guard kind == .claude, let value = workspaceID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        guard value.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else {
            throw DaylistError.message("Enter a valid Claude workspace ID.")
        }
        return value
    }

    private static func validatedProviderKey(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.utf8.count <= 8192, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw DaylistError.message("Enter an API key without spaces or line breaks.")
        }
        return key
    }

    func selectWorkspace(_ selection: TaskWorkspace) {
        guard workspace != selection else { return }
        updateSettings { $0.selectedWorkspace = selection }
    }

    @discardableResult
    func editOrganization(_ edit: (inout SavedState) -> Void) -> Bool {
        var next = saved
        edit(&next)
        if previewMode { saved = next; return true }
        guard canSave else { return false }
        do { try save(next); return true }
        catch { errorMessage = "Couldn't save your lists and rules. \(error.localizedDescription)"; return false }
    }

    func sortingExplanation(for task: TodoItem) -> String {
        guard let route = organization.routes[task.taskKey] else { return "" }
        let name = route.list.map { saved.list($0).name } ?? "Hidden"
        switch route.reason {
        case .manual: return "You moved this task to \(name)."
        case .rule(let id):
            let text = saved.rules.first { $0.id == id }?.text ?? ""
            return "\(name) · Matches your rule “\(text)”."
        case .assignedSource: return "\(name) · Your assignment in Connections."
        case .referencedAccount: return "\(name) · The task concerns one of your linked accounts."
        case .personalAction: return "\(name) · The text describes a personal errand or account."
        case .workAction: return "\(name) · The text describes a team or customer responsibility."
        case .reviewedContent: return "\(name) · The source message describes this task’s purpose."
        case .account: return "\(name) · From the connected mailbox."
        case .source: return "\(name) · From the connected workspace."
        case .unknownAccount: return "Unsorted · The message doesn’t identify which mailbox it belongs to."
        }
    }

    func setDarkMode(_ enabled: Bool) {
        guard darkMode != enabled else { return }
        updateSettings { $0.darkMode = enabled }
    }

    func assign(_ origin: TaskOrigin, to workspace: TaskWorkspace?) {
        saved.assign(origin, to: workspace)
        persist()
    }

    func move(_ task: TodoItem, to workspace: TaskWorkspace?) {
        guard let index = saved.tasks.firstIndex(where: { $0.taskKey == task.taskKey }) else { return }
        saved.tasks[index].workspaceOverride = workspace
        persist()
    }

    func setMessageMonitoring(_ enabled: Bool) {
        if !enabled && saved.activeRefresh?.onlyMessageChecks == true { scanTask?.cancel() }
        saved.setMessageMonitoring(enabled, at: Date())
        persist()
        checkSchedule()
    }

    func setRefreshInterval(_ interval: RefreshInterval?) {
        guard saved.settings.refreshInterval != interval else { return }
        updateSettings { $0.refreshInterval = interval }
        checkSchedule()
    }

    func setConnectionRefreshInterval(_ interval: RefreshInterval?, for source: TaskSource) {
        var intervals = saved.settings.connectionRefreshIntervals ?? [:]
        guard intervals[source.rawValue] != interval else { return }
        intervals[source.rawValue] = interval
        updateSettings { $0.connectionRefreshIntervals = intervals.isEmpty ? nil : intervals }
        checkSchedule()
    }

    @discardableResult
    func setState(_ task: TodoItem, _ state: TaskState) -> Bool {
        guard let index = saved.tasks.firstIndex(where: { $0.taskKey == task.taskKey }) else { return false }
        let previous = saved.tasks[index]
        guard saveTaskState(at: index, state: state, snoozedUntil: nil) else { return false }
        if state == .done, previous.state != .done {
            setCompletionUndo(CompletionUndo(task: previous))
        } else if state != .done, completionUndo?.taskKey == task.taskKey {
            setCompletionUndo(nil)
        }
        return true
    }

    @discardableResult
    func undoCompletion(_ id: UUID) -> Bool {
        guard let offer = completionUndo, offer.id == id else { return false }
        guard ContinuousClock.now < offer.expiresAt,
              let index = saved.tasks.firstIndex(where: { $0.taskKey == offer.taskKey }),
              saved.tasks[index].state == .done else {
            setCompletionUndo(nil)
            return false
        }
        guard saveTaskState(at: index, state: offer.previousState, snoozedUntil: offer.previousSnooze) else { return false }
        setCompletionUndo(nil)
        return true
    }

    private func setCompletionUndo(_ offer: CompletionUndo?) {
        completionUndoExpiry?.cancel()
        completionUndoExpiry = nil
        completionUndo = offer
        guard let offer else { return }
        completionUndoExpiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: offer.expiresAt) }
            catch { return }
            guard let self, self.completionUndo?.id == offer.id else { return }
            self.completionUndo = nil
            self.completionUndoExpiry = nil
        }
    }

    private func saveTaskState(at index: Int, state: TaskState, snoozedUntil: Date?) -> Bool {
        guard canSave,
              saved.tasks[index].state != state || saved.tasks[index].snoozedUntil != snoozedUntil else { return false }
        var next = saved
        next.tasks[index].state = state
        next.tasks[index].snoozedUntil = snoozedUntil
        if previewMode {
            saved = next
            return true
        }
        do {
            try save(next)
            return true
        } catch {
            errorMessage = "Your changes couldn't be saved: \(error.localizedDescription)"
            return false
        }
    }

    func snooze(_ task: TodoItem) {
        guard let index = saved.tasks.firstIndex(where: { $0.taskKey == task.taskKey }) else { return }
        saved.tasks[index].snoozedUntil = DailySchedule.tomorrowMorning(now: Date(), hour: saved.settings.scanHour,
                                                                      minute: saved.settings.scanMinute)
        persist()
    }

    func unsnooze(_ task: TodoItem) {
        guard let index = saved.tasks.firstIndex(where: { $0.taskKey == task.taskKey }) else { return }
        saved.tasks[index].snoozedUntil = nil
        persist()
    }

    func openSource(_ task: TodoItem) { if let url = task.safeURL { NSWorkspace.shared.open(url) } }

    var canConnectSources: Bool {
        connectorAccess == .ready && !isCheckingConnections && signInProgress == nil && !previewMode
    }

    func connect(_ source: TaskSource) {
        guard canConnectSources else { return }
        let url = connections.first(where: { $0.source == source })?.safeInstallURL ?? URL(string: "https://chatgpt.com/apps")!
        if NSWorkspace.shared.open(url) { awaitingConnection = source }
    }

    func setLogin(_ enabled: Bool) {
        guard !previewMode else { return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loginStatus = SMAppService.mainApp.status == .requiresApproval ? "Allow Daylist in System Settings → General → Login Items." : ""
        } catch { loginStatus = error.localizedDescription; launchAtLogin = SMAppService.mainApp.status == .enabled }
    }

    func showDataFolder() { NSWorkspace.shared.activateFileViewerSelecting([storage.url]) }

    func persist() {
        guard !previewMode, canSave else { return }
        do { try diskWrites.sync { try storage.save(saved) } }
        catch { errorMessage = "Your changes couldn't be saved: \(error.localizedDescription)" }
    }

    private func loadPreview() {
        let now = Date()
        saved.settings.sources = [.slack, .gmail, .jira]
        saved.tasks = [
            TodoItem(id: "demo-1", title: "Review the onboarding proposal", detail: "A teammate is waiting for your feedback before the next review.", source: .slack,
                     sourceURL: "https://studio.slack.com/archives/C123/p123", evidence: "Could you review the onboarding proposal before tomorrow's sync?", priority: .high),
            TodoItem(id: "demo-2", title: "Send the updated project estimate", detail: "Reply with the revised timeline and cost breakdown.", source: .gmail,
                     sourceURL: "https://mail.google.com/mail/u/?authuser=alex%40studio.example#all/2", evidence: "Please send over the revised estimate when you have a moment."),
            TodoItem(id: "demo-3", title: "Investigate the sign-in redirect", detail: "An assigned issue is ready for investigation.", source: .jira,
                     sourceURL: "https://example.atlassian.net/browse/APP-42", evidence: "Sign-in redirects to an empty page on Safari."),
            TodoItem(id: "demo-4", title: "Confirm the Saturday dinner booking", detail: "Send the restaurant the final number of guests.", source: .gmail,
                     sourceURL: "https://mail.google.com/mail/u/?authuser=alex%40gmail.com#all/4", evidence: "Could you confirm how many of you are coming on Saturday?")
        ]
        saved.lastSuccess = now
        saved.summary = "Preview data · These are sample tasks, not messages from your accounts."
        connections = TaskSource.allCases.map { SourceConnection(source: $0, connected: true) }
        connectorAccess = .ready
    }
}

enum AppPage: String, CaseIterable, Identifiable {
    case today = "My day", snoozed = "Snoozed", completed = "Completed", dismissed = "Dismissed", organization = "Lists & rules", connections = "Connections", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .today: return "sun.max"
        case .snoozed: return "moon.zzz"
        case .completed: return "checkmark.circle"
        case .dismissed: return "archivebox"
        case .organization: return "line.3.horizontal.decrease.circle"
        case .connections: return "square.grid.2x2"
        case .settings: return "slider.horizontal.3"
        }
    }
}

@MainActor
final class ScanProgress: ObservableObject {
    @Published private(set) var message = ""

    func update(_ value: String) {
        if message != value { message = value }
    }
}

struct OrganizedTasks: Sendable {
    var byList: [TaskWorkspace: [TodoItem]] = [:]
    var hidden: [TodoItem] = []
    var routes: [String: TaskRoute] = [:]
    let openTasks: [TaskWorkspace: OpenTasks]

    init(_ saved: SavedState) {
        let router = saved.router
        for task in saved.tasks where task.state != .open || task.belongsInTodoList {
            let route = router.route(task)
            routes[task.taskKey] = route
            if let list = route.list { byList[list, default: []].append(task) }
            else { hidden.append(task) }
        }
        let now = Date()
        openTasks = byList.mapValues { tasks in
            let ranked = tasks.filter { $0.state == .open }.sorted(by: Self.priorityOrder)
            return OpenTasks(ranked: ranked, at: now)
        }
    }

    static func priorityOrder(_ first: TodoItem, _ second: TodoItem) -> Bool {
        if first.priority != second.priority { return rank(first.priority) < rank(second.priority) }
        if first.due != second.due { return (first.due ?? "9999") < (second.due ?? "9999") }
        return first.firstSeen > second.firstSeen
    }

    private static func rank(_ priority: TaskPriority) -> Int { priority == .high ? 0 : priority == .normal ? 1 : 2 }
}

struct OpenTasks: Sendable {
    private let ranked: [TodoItem]
    private let visibleAtBuild: [TodoItem]
    private let builtAt: Date
    private let nextWake: Date?

    init(ranked: [TodoItem], at now: Date) {
        self.ranked = ranked
        builtAt = now
        nextWake = ranked.lazy.compactMap(\.snoozedUntil).filter { $0 > now }.min()
        visibleAtBuild = nextWake == nil ? ranked : ranked.filter { ($0.snoozedUntil ?? .distantPast) <= now }
    }

    func visible(at now: Date) -> [TodoItem] {
        if builtAt <= now, nextWake.map({ now < $0 }) ?? true { return visibleAtBuild }
        return ranked.filter { ($0.snoozedUntil ?? .distantPast) <= now }
    }
}
