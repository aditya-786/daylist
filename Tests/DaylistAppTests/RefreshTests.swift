import XCTest
import DaylistCore
@testable import Daylist

@MainActor
final class RefreshTests: XCTestCase {
    private func stateFile(_ sources: [TaskSource]) throws -> StateFile {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let file = StateFile(url: directory.appendingPathComponent("state.json"))
        var state = SavedState()
        state.settings.sources = sources
        state.settings.automatic = false
        state.settings.messageMonitoring = false
        try file.save(state)
        return file
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw NSError(domain: "Timed out waiting for Daylist", code: 1)
    }

    func testPreparingScanStateRebasesOnADoneDecision() async throws {
        let file = try stateFile([.slack])
        var initial = try file.load()
        let original = TodoItem(id: "a", title: "Review planning", source: .slack,
                                sourceURL: "https://team.slack.com/archives/C1/p123")
        initial.tasks = [original]
        try file.save(initial)
        let app = AppStore(arguments: ["--state", file.url.path, "--no-auto-scan"]) { _, _, _, _, _ in
            Data(#"{"connections":[]}"#.utf8)
        }
        app.selectWorkspace(.work)
        try await waitFor { app.connectorAccess == .ready }
        let pause = PreparationPause()
        let update = ExtractedTask(id: original.id, title: "Review the revised plan", source: .slack,
                                   sourceURL: original.sourceURL)
        let writer = Task {
            try await app.saveInBackground(rebuildTasks: true) { state in
                pause.waitOnce()
                state.apply(ScanResult(tasks: [update], sources: [], summary: "Reviewed"), at: Date(), finished: false)
                return true
            }
        }
        defer { pause.release.signal(); writer.cancel() }

        try await waitFor { pause.hasPaused }
        XCTAssertTrue(app.setState(original, .done))
        pause.release.signal()
        _ = try await writer.value

        let stored = try XCTUnwrap(file.load().tasks.first)
        XCTAssertEqual(stored.title, update.title)
        XCTAssertEqual(stored.state, .done)
        XCTAssertTrue(app.activeTasks.isEmpty)
        XCTAssertEqual(app.tasks(on: .completed).map(\.taskKey), [original.taskKey])
    }

    func testOneClickStreamsThenDrainsOnlyUnfinishedSources() async throws {
        let file = try stateFile([.gmail, .slack, .jira])
        let early = ExtractedTask(id: "early", title: "Reply", source: .slack, sourceURL: "https://team.slack.com/archives/C1/p123")
        let late = ExtractedTask(id: "late", title: "Review", source: .gmail, sourceURL: "https://mail.google.com/#all/1")
        let gmailMore = SourceReport(source: .gmail, status: "partial", detail: "More pages", canResume: true, continuation: .more)
        let slackMore = SourceReport(source: .slack, status: "partial", detail: "Queued", canResume: true, continuation: .more)
        var passes = [[String]](), cutoffs = [Int]()
        var releaseFirst = false
        let app = AppStore(arguments: ["Daylist", "--state", file.url.path, "--no-auto-scan"]) { command, data, _, batch, _ in
            if command == "connections" { return Data(#"{"connections":[]}"#.utf8) }
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            passes.append(try XCTUnwrap(request["sources"] as? [String]))
            cutoffs.append(try XCTUnwrap(request["through"] as? Int))
            let result: ScanResult
            switch passes.count {
            case 1:
                try await batch?(JSONEncoder().encode(ScanResult(tasks: [early], sources: [slackMore], summary: "Reviewed")))
                while !releaseFirst { try await Task.sleep(for: .milliseconds(5)) }
                var jira = ScanResult(tasks: [], sources: [.init(source: .jira, status: "ok", detail: "Checked")], summary: "Checked")
                jira.finishedSources = [.jira]
                try await batch?(JSONEncoder().encode(jira))
                result = ScanResult(tasks: [early], sources: [gmailMore, slackMore] + jira.sources, summary: "Checked")
            case 2:
                let known = try XCTUnwrap(request["previousTasks"] as? [[String: Any]])
                XCTAssertEqual(known.first?["state"] as? String, "done")
                result = ScanResult(tasks: [], sources: [gmailMore, .init(source: .slack, status: "ok", detail: "Caught up")], summary: "Checked")
            case 3, 4:
                result = ScanResult(tasks: [], sources: [gmailMore], summary: "Checked")
            default:
                result = ScanResult(tasks: [late], sources: [.init(source: .gmail, status: "ok", detail: "Caught up")], summary: "Checked")
            }
            return try JSONEncoder().encode(result)
        }
        app.refresh()
        app.refresh()
        try await waitFor { app.saved.tasks.first?.id == "early" }
        XCTAssertTrue(app.isRefreshing)
        XCTAssertNil(try file.load().lastDailySuccess)
        XCTAssertTrue(app.activeTasks.isEmpty)
        app.selectWorkspace(.work)
        let first = try XCTUnwrap(app.activeTasks.first)
        app.move(first, to: .personal)
        app.selectWorkspace(.personal)
        app.setDarkMode(true)
        XCTAssertEqual(app.activeTasks.map(\.id), ["early"])
        app.setState(first, .done)
        releaseFirst = true
        try await waitFor { !app.isRefreshing }
        XCTAssertEqual(passes, [["gmail", "slack", "jira"], ["gmail", "slack"], ["gmail"], ["gmail"], ["gmail"]])
        XCTAssertEqual(Set(cutoffs).count, 1)
        let saved = try file.load()
        XCTAssertEqual(saved.tasks.map(\.id), ["early", "late"])
        XCTAssertEqual(saved.tasks.map(\.state), [.done, .open])
        XCTAssertEqual(saved.workspace(for: saved.tasks[0]), .personal)
        XCTAssertEqual(saved.settings.darkMode, true)
        XCTAssertNil(saved.activeRefresh)
        XCTAssertNotNil(saved.lastDailySuccess)
    }

    func testAutomaticRefreshSendsOnlyTheDueConnectionAndManualRefreshSendsAll() async throws {
        let file = try stateFile([.gmail, .slack])
        var initial = try file.load()
        let previous = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 660)
        initial.settings.automatic = true
        initial.settings.refreshInterval = RefreshInterval(amount: 2, unit: .hours)
        initial.settings.connectionRefreshIntervals = ["slack": RefreshInterval(amount: 10, unit: .minutes)]
        initial.lastSourceRefreshes = ["gmail": previous, "slack": previous]
        try file.save(initial)

        var passes = [[String]]()
        let app = AppStore(arguments: ["Daylist", "--state", file.url.path]) { command, data, _, _, _ in
            if command == "connections" { return Data(#"{"connections":[]}"#.utf8) }
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let sources = try XCTUnwrap(request["sources"] as? [String])
            passes.append(sources)
            if sources == ["slack"] {
                XCTAssertEqual((request["sourceThrough"] as? [String: Int])?["slack"], request["through"] as? Int)
            }
            let reports = sources.compactMap(TaskSource.init(rawValue:)).map {
                SourceReport(source: $0, status: "ok", detail: "Read")
            }
            return try JSONEncoder().encode(ScanResult(tasks: [], sources: reports, summary: "Checked"))
        }
        try await waitFor { !app.isRefreshing && passes.count == 1 }
        XCTAssertEqual(passes, [["slack"]])
        let scheduledState = try file.load()
        XCTAssertEqual(scheduledState.lastSourceRefreshes?["gmail"], previous)
        XCTAssertGreaterThan(try XCTUnwrap(scheduledState.lastSourceRefreshes?["slack"]), previous)

        app.setConnectionRefreshInterval(nil, for: .slack)
        XCTAssertNil(try file.load().settings.connectionRefreshIntervals?["slack"])
        app.refresh()
        try await waitFor { !app.isRefreshing && passes.count == 2 }
        XCTAssertEqual(passes, [["slack"], ["gmail", "slack"]])
    }

    func testCustomProviderStoresKeySeparatelyAndScopesItToTheSavedURL() async throws {
        let file = try stateFile([.gmail])
        var keys: [UUID: String] = [:]
        let keyStore = ProviderKeys { provider in
            try XCTUnwrap(provider.credentialID.flatMap { keys[$0] })
        } insert: { provider, secret in
            keys[try XCTUnwrap(provider.credentialID)] = secret
        } remove: { provider in
            if let identifier = provider.credentialID { keys.removeValue(forKey: identifier) }
        }
        var requests: [[String: Any]] = []
        let app = AppStore(arguments: ["--state", file.url.path, "--no-auto-scan"], providerKeys: keyStore) { command, data, _, _, _ in
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if command == "connections" {
                XCTAssertNil(request["inference"])
                return Data(#"{"signedIn":true,"connections":[]}"#.utf8)
            }
            XCTAssertEqual(command, "scan")
            requests.append(request)
            return try JSONEncoder().encode(ScanResult(tasks: [], sources: [
                SourceReport(source: .gmail, status: "ok", detail: "Read")
            ], summary: "Done"))
        }
        try await waitFor { app.connectorAccess == .ready }
        let model = try XCTUnwrap(CustomAIProvider(baseURL: "https://openrouter.ai/api/v1/chat/completions/", model: "example/model"))
        let token = "provider-test-secret"
        try app.setAIProvider(model, apiKey: token, useSavedKey: true)
        XCTAssertEqual(try file.load().settings.customAIProvider?.baseURL, "https://openrouter.ai/api/v1")
        XCTAssertFalse(try String(contentsOf: file.url, encoding: .utf8).contains(token))
        XCTAssertEqual(Array(keys.values), [token])
        app.refresh()
        try await waitFor { !app.isRefreshing && requests.count == 1 }
        let first = try XCTUnwrap(requests[0]["inference"] as? [String: String])
        XCTAssertEqual(first, ["baseURL": "https://openrouter.ai/api/v1", "model": "example/model", "apiKey": token])

        let proxy = try XCTUnwrap(CustomAIProvider(baseURL: "http://localhost:4000", model: "local"))
        try app.setAIProvider(proxy, apiKey: "", useSavedKey: true)
        XCTAssertTrue(keys.isEmpty)
        app.refresh()
        try await waitFor { !app.isRefreshing && requests.count == 2 }
        let second = try XCTUnwrap(requests[1]["inference"] as? [String: String])
        XCTAssertEqual(second, ["baseURL": "http://localhost:4000", "model": "local"])

        try app.setAIProvider(nil, apiKey: "", useSavedKey: true)
        app.refresh()
        try await waitFor { !app.isRefreshing && requests.count == 3 }
        XCTAssertNil(requests[2]["inference"])
        XCTAssertEqual(try file.load().settings.customAIProvider?.enabled, false)
        XCTAssertEqual(try file.load().settings.customAIProvider?.model, "local")
    }

    func testProviderCatalogueUsesDraftCredentialsAndKeepsSavedKeyOnItsEndpoint() async throws {
        let file = try stateFile([.gmail])
        var state = try file.load()
        var provider = try XCTUnwrap(CustomAIProvider(baseURL: "https://gateway.example/v1", model: "existing"))
        provider.credentialID = UUID()
        state.settings.customAIProvider = provider
        try file.save(state)

        var requests: [[String: String]] = []
        let keys = ProviderKeys { saved in
            XCTAssertEqual(saved, provider)
            return "saved-key"
        } insert: { _, _ in
            XCTFail("Loading a model catalogue must not save the key.")
        } remove: { _ in
            XCTFail("Loading a model catalogue must not remove a key.")
        }
        let app = AppStore(arguments: ["--state", file.url.path, "--no-auto-scan"], providerKeys: keys) { command, data, _, _, _ in
            if command == "connections" { return Data(#"{"signedIn":false,"connections":[]}"#.utf8) }
            XCTAssertEqual(command, "provider-models")
            requests.append(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String]))
            return try JSONEncoder().encode(["one-model", "two-model"])
        }
        try await waitFor { app.connectorAccess == .signedOut }
        let candidates = try await app.loadProviderModels(baseURL: "https://gateway.example/v1/", apiKey: "new-key", useSavedKey: true)
        XCTAssertEqual(candidates, ["one-model", "two-model"])
        _ = try await app.loadProviderModels(baseURL: "https://gateway.example/v1/chat/completions", apiKey: "", useSavedKey: true)
        _ = try await app.loadProviderModels(baseURL: "https://another-gateway.example/v1", apiKey: "", useSavedKey: true)
        _ = try await app.loadProviderModels(baseURL: "https://gateway.example/v1", apiKey: "", useSavedKey: false)
        XCTAssertEqual(requests, [
            ["baseURL": "https://gateway.example/v1", "apiKey": "new-key"],
            ["baseURL": "https://gateway.example/v1", "apiKey": "saved-key"],
            ["baseURL": "https://another-gateway.example/v1"],
            ["baseURL": "https://gateway.example/v1"]
        ])
        XCTAssertEqual(try file.load().settings.customAIProvider, provider)
    }

    func testSwitchingAIProvidersKeepsEachModelAndKeyAcrossLaunches() async throws {
        let file = try stateFile([.gmail])
        var state = try file.load()
        var custom = try XCTUnwrap(CustomAIProvider(baseURL: "https://gateway.example/v1", model: "custom-model"))
        let customID = UUID()
        custom.credentialID = customID
        state.settings.customAIProvider = custom
        try file.save(state)

        var keys = [customID: "custom-key"]
        let keyStore = ProviderKeys { provider in
            try XCTUnwrap(provider.credentialID.flatMap { keys[$0] })
        } insert: { provider, secret in
            keys[try XCTUnwrap(provider.credentialID)] = secret
        } remove: { provider in
            if let id = provider.credentialID { keys.removeValue(forKey: id) }
        }
        var requests: [(String, [String: String]?)] = []
        let bridge: AppStore.BridgeCall = { command, data, _, _, _ in
            if command == "connections" { return Data(#"{"signedIn":true,"connections":[]}"#.utf8) }
            if command == "scan" {
                let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                requests.append((command, request["inference"] as? [String: String]))
                return try JSONEncoder().encode(ScanResult(tasks: [], sources: [
                    SourceReport(source: .gmail, status: "ok", detail: "Read")
                ], summary: "Done"))
            }
            requests.append((command, try JSONDecoder().decode([String: String].self, from: data)))
            return command == "provider-models" ? Data(#"["claude-model"]"#.utf8) : Data(#"{"ok":true}"#.utf8)
        }
        let arguments = ["--state", file.url.path, "--no-auto-scan"]
        let app = AppStore(arguments: arguments, providerKeys: keyStore, callBridge: bridge)
        XCTAssertEqual(app.saved.settings.activeAIProvider, .custom)

        let claudeURL = try XCTUnwrap(AIProviderKind.claude.fixedBaseURL)
        let geminiURL = try XCTUnwrap(AIProviderKind.gemini.fixedBaseURL)
        let claude = try XCTUnwrap(CustomAIProvider(baseURL: claudeURL, model: "claude-model", workspaceID: "wrkspc_fixture"))
        let gemini = try XCTUnwrap(CustomAIProvider(baseURL: geminiURL, model: "gemini-model"))
        XCTAssertThrowsError(try app.setAIProvider(claude, kind: .claude, apiKey: "", useSavedKey: true))
        XCTAssertThrowsError(try app.setAIProvider(custom, kind: .claude, apiKey: "claude-key", useSavedKey: false))
        try app.setAIProvider(claude, kind: .claude, apiKey: "claude-key", useSavedKey: true)
        try app.setAIProvider(gemini, kind: .gemini, apiKey: "gemini-key", useSavedKey: true)
        XCTAssertEqual(Set(keys.values), ["custom-key", "claude-key", "gemini-key"])
        let savedJSON = try String(contentsOf: file.url, encoding: .utf8)
        XCTAssertTrue(keys.values.allSatisfy { !savedJSON.contains($0) })

        let relaunched = AppStore(arguments: arguments, providerKeys: keyStore, callBridge: bridge)
        try await waitFor { relaunched.connectorAccess == .ready }
        XCTAssertEqual(relaunched.saved.settings.activeAIProvider, .gemini)
        try await relaunched.testProviderConnection()
        let models = try await relaunched.loadProviderModels(kind: .claude, baseURL: custom.baseURL, apiKey: "",
                                                            useSavedKey: true, workspaceID: claude.workspaceID)
        XCTAssertEqual(models, ["claude-model"])
        let savedClaude = try XCTUnwrap(relaunched.saved.settings.aiConfiguration(for: .claude))
        try relaunched.setAIProvider(savedClaude, kind: .claude, apiKey: "", useSavedKey: true)
        relaunched.refresh()
        try await waitFor { !relaunched.isRefreshing && requests.count == 3 }
        try relaunched.setAIProvider(nil, kind: .codex, apiKey: "", useSavedKey: true)
        relaunched.refresh()
        try await waitFor { !relaunched.isRefreshing && requests.count == 4 }
        XCTAssertEqual(requests.map { $0.0 }, ["provider-test", "provider-models", "scan", "scan"])
        XCTAssertEqual(requests[0].1, ["provider": "gemini", "baseURL": geminiURL,
                                       "apiKey": "gemini-key", "model": gemini.model])
        XCTAssertEqual(requests[1].1, ["provider": "claude", "baseURL": claudeURL,
                                       "apiKey": "claude-key", "workspaceID": "wrkspc_fixture"])
        XCTAssertEqual(requests[2].1, ["provider": "claude", "baseURL": claudeURL, "apiKey": "claude-key",
                                       "workspaceID": "wrkspc_fixture", "model": claude.model])
        XCTAssertNil(requests[3].1)
        XCTAssertEqual(keys[customID], "custom-key")
    }

    func testSwitchingScopesEveryPageAndRememberedSettingsWithoutScanning() async throws {
        let file = try stateFile([.gmail, .slack])
        var initial = try file.load()
        initial.knownAccounts = ["gmail": [.init(email: "me@family.example", suggestedWorkspace: .personal)]]
        let now = Date()
        for source in [TaskSource.gmail, .slack] {
            let url = source == .gmail ? "https://mail.google.com/mail/u/me%40family.example/#all/abc" : "https://studio.slack.com/archives/C1/p2"
            for (id, state, snooze) in [("a", TaskState.open, nil as Date?), ("b", .open, now.addingTimeInterval(3_600)),
                                         ("c", .done, nil), ("d", .dismissed, nil)] {
                initial.tasks.append(.init(id: id, title: id, source: source, sourceURL: url, state: state, snoozedUntil: snooze))
            }
        }
        try file.save(initial)
        let arguments = ["Daylist", "--state", file.url.path, "--no-auto-scan"]
        let bridge: AppStore.BridgeCall = { command, _, _, _, _ in
            XCTAssertEqual(command, "connections")
            return Data(#"{"connections":[{"source":"gmail","connected":true,"accounts":[{"email":"me@gmail.com","suggestedWorkspace":"personal"}]}]}"#.utf8)
        }
        let app = AppStore(arguments: arguments, callBridge: bridge)
        for workspace in app.availableLists.map(\.id) {
            app.selectWorkspace(workspace)
            let prefix = workspace == .work ? "slack/" : "gmail/"
            for (page, id) in [(AppPage.today, "a"), (.snoozed, "b"), (.completed, "c"), (.dismissed, "d")] {
                XCTAssertEqual(app.tasks(on: page, at: now).map(\.taskKey), [prefix + id])
            }
        }
        app.setDarkMode(true)
        let workTask = try XCTUnwrap(app.activeTasks.first)
        app.setState(workTask, .done)
        app.move(workTask, to: .personal)
        let origin = TaskOrigin(workTask)
        app.assign(origin, to: .personal)
        XCTAssertTrue(app.workspaceTasks.isEmpty)
        app.assign(origin, to: .work)
        XCTAssertEqual(app.workspaceTasks.count, 3)
        try await waitFor { app.saved.knownAccounts?["gmail"]?.count == 2 }
        let restored = AppStore(arguments: arguments, callBridge: bridge)
        XCTAssertTrue(restored.darkMode)
        XCTAssertEqual(restored.workspace, .work)
        restored.selectWorkspace(.personal)
        XCTAssertEqual(Set(restored.tasks(on: .completed).map(\.taskKey)), ["slack/a", "gmail/c"])
        XCTAssertEqual(restored.activeTasks.map(\.taskKey), ["gmail/a"])
        restored.setDarkMode(false)
        XCTAssertEqual(try file.load().settings.darkMode, false)
        XCTAssertNil(try file.load().lastAttempt)
    }

    func testOnlyConfirmedDeploymentBecomesVisibleAcrossWorkspacesAndAfterRelaunch() async throws {
        let file = try stateFile([.gmail, .github])
        var state = try file.load()
        let run = "https://github.com/studio/app/actions/runs/"
        for (i, id) in ["mine", "other", "unknown"].enumerated() {
            var task = TodoItem(id: id, title: "Approve the production deployment", source: .gmail,
                                sourceURL: "https://mail.google.com/mail/u/me%40studio.example/#all/abc")
            task.recognizeProductionReview(runURL: run + String(i + 1))
            state.tasks.append(task)
        }
        try file.save(state)
        var checks = 0
        let bridge: AppStore.BridgeCall = { command, _, _, _, _ in
            if command == "connections" { return Data(#"{"connections":[]}"#.utf8) }
            XCTAssertEqual(command, "deployments")
            checks += 1
            let decisions = ["mine", "other", "unknown"].enumerated().map { i, id in
                ["key": "gmail/" + id, "runURL": run + String(i + 1), "ownership": id == "unknown" ? "unverified" : id]
            }
            return try JSONEncoder().encode(["decisions": decisions])
        }
        let args = ["Daylist", "--state", file.url.path, "--no-auto-scan"]
        let app = AppStore(arguments: args, callBridge: bridge)
        app.selectWorkspace(.work)
        XCTAssertTrue(app.activeTasks.isEmpty)
        app.checkProductionReviews()
        app.checkProductionReviews()
        try await waitFor { app.activeTasks.map(\.id) == ["mine"] }
        app.checkProductionReviews()
        await Task.yield()
        XCTAssertEqual(checks, 1)
        let second = AppStore(arguments: args, callBridge: bridge)
        XCTAssertEqual(second.activeTasks.map(\.id), ["mine"])
        second.selectWorkspace(.personal)
        XCTAssertTrue(second.activeTasks.isEmpty)
        second.setSource(.github, enabled: false)
        second.checkProductionReviews(retryUnverified: true)
        XCTAssertEqual(checks, 1)
    }

    func testRelaunchResumesManualJobAndCancelInterruptsRetryWait() async throws {
        let file = try stateFile([.gmail, .jira])
        var state = try file.load()
        let cutoff = Date(timeIntervalSince1970: 1_790_000_032)
        state.startRefresh(at: cutoff)
        state.applyRefreshBatch(ScanResult(tasks: [], sources: [.init(source: .jira, status: "ok", detail: "Done")], summary: "Saved"),
                                finishedSources: [.jira], at: cutoff)
        try file.save(state)
        var passes = 0
        let app = AppStore(arguments: ["Daylist", "--state", file.url.path]) { command, data, _, _, _ in
            if command == "connections" { return Data(#"{"connections":[]}"#.utf8) }
            passes += 1
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(request["sources"] as? [String], ["gmail"])
            XCTAssertEqual(request["through"] as? Int, Int(cutoff.timeIntervalSince1970))
            throw DaylistError.temporary("Offline")
        }
        try await waitFor { app.saved.activeRefresh?.pending.first?.retryAt != nil }
        XCTAssertTrue(app.isRefreshing)
        app.cancelScan()
        try await waitFor { !app.isRefreshing }
        app.checkSchedule()
        XCTAssertEqual(passes, 1)
        let cancelled = try file.load()
        XCTAssertNil(cancelled.activeRefresh)
        XCTAssertNotNil(cancelled.lastRefreshStopped)
    }

    func testWakeFindsPostRefreshSlackMessageDuringGmailCatchupWithoutRerunningJira() async throws {
        let file = try stateFile([.gmail, .slack, .jira])
        let start = Date().addingTimeInterval(-900)
        var initial = try file.load()
        initial.settings.messageMonitoring = true
        initial.startRefresh(at: start)
        let done = [TaskSource.slack, .jira].map { SourceReport(source: $0, status: "ok", detail: "Checked") }
        initial.applyRefreshBatch(.init(tasks: [], sources: done, summary: "Checked"), finishedSources: [.slack, .jira], at: start)
        try file.save(initial)
        var passes = [[String]]()
        var releaseGmail = false
        let app = AppStore(arguments: ["Daylist", "--state", file.url.path]) { command, data, _, batch, _ in
            if command == "connections" { return Data(#"{"connections":[]}"#.utf8) }
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            passes.append(try XCTUnwrap(request["sources"] as? [String]))
            let windows = try XCTUnwrap(request["messageWindows"] as? [String: [String: Any]])
            XCTAssertEqual(windows["slack"]?["recentOnly"] as? Bool, true)
            XCTAssertEqual(windows["gmail"]?["recentOnly"] as? Bool, false)
            XCTAssertEqual(windows["slack"]?["since"] as? Int, Int(start.timeIntervalSince1970))
            XCTAssertGreaterThan(try XCTUnwrap(windows["slack"]?["through"] as? Int), Int(start.timeIntervalSince1970))
            let task = ExtractedTask(id: "arrival", title: "Reply to the new request", source: .slack,
                                     sourceURL: "https://team.slack.com/archives/C1/p456")
            var slack = SourceReport(source: .slack, status: "ok", detail: "Checked")
            slack.hasNewMessages = true
            var found = ScanResult(tasks: [task], sources: [slack], summary: "Checked")
            found.finishedSources = [.slack]
            try await batch?(JSONEncoder().encode(found))
            while !releaseGmail { try await Task.sleep(for: .milliseconds(5)) }
            var gmail = SourceReport(source: .gmail, status: "ok", detail: "Caught up")
            gmail.hasNewMessages = false
            return try JSONEncoder().encode(ScanResult(tasks: [], sources: [slack, gmail], summary: "Checked"))
        }
        app.setMacAwake(false)
        await Task.yield()
        app.checkSchedule()
        XCTAssertTrue(passes.isEmpty)
        app.setMacAwake(true)
        try await waitFor { app.saved.tasks.first?.id == "arrival" }
        XCTAssertTrue(app.isRefreshing)
        app.checkSchedule()
        releaseGmail = true
        try await waitFor { !app.isRefreshing }
        app.checkSchedule()
        XCTAssertEqual(passes, [["gmail", "slack"]])
        let restored = try file.load()
        XCTAssertEqual(restored.messageChecks?["gmail"]?.interval, 600)
        XCTAssertEqual(restored.messageChecks?["slack"]?.interval, 300)
        XCTAssertEqual(restored.tasks.map(\.id), ["arrival"])
        XCTAssertNil(restored.activeRefresh)
    }
}

private final class PreparationPause: @unchecked Sendable {
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var paused = false
    var hasPaused: Bool { lock.withLock { paused } }

    func waitOnce() {
        let first = lock.withLock {
            if paused { return false }
            paused = true
            return true
        }
        if first { _ = release.wait(timeout: .now() + 5) }
    }
}
