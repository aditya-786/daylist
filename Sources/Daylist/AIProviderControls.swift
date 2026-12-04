import DaylistCore
import SwiftUI

struct AIProviderControls: View {
    private enum Field: Hashable { case baseURL, model, apiKey, workspaceID }

    var summarizeSavedProvider = false

    @EnvironmentObject private var store: AppStore
    @State private var selection: AIProviderKind = .codex
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var workspaceID = ""
    @State private var useSavedKey = true
    @State private var saveError: String?
    @State private var editingProvider = false
    @State private var testingConnection = false
    @State private var connectionResult: Result<Void, Error>?
    @State private var manualModel = false
    @State private var showModels = false
    @State private var modelListRevision = 0
    @FocusState private var focusedField: Field?

    private var activeProvider: AIProviderKind { store.saved.settings.activeAIProvider }
    private var activeConfiguration: CustomAIProvider? { store.saved.settings.aiConfiguration(for: activeProvider) }
    private var configured: CustomAIProvider? { store.saved.settings.aiConfiguration(for: selection) }
    private var draft: CustomAIProvider? {
        let workspace = workspaceID.trimmingCharacters(in: .whitespacesAndNewlines)
        return CustomAIProvider(baseURL: selection.fixedBaseURL ?? baseURL, model: model,
                                workspaceID: selection == .claude && !workspace.isEmpty ? workspace : nil)
    }
    private var normalizedBaseURL: String? { CustomAIProvider.normalizedBaseURL(selection.fixedBaseURL ?? baseURL) }
    private var hasSavedKey: Bool {
        configured?.credentialID != nil && configured?.baseURL == normalizedBaseURL
    }

    private var needsAPIKey: Bool {
        selection.fixedBaseURL != nil && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !(hasSavedKey && useSavedKey)
    }
    private var canLoadModels: Bool { normalizedBaseURL != nil && !needsAPIKey }

    private var hasChanges: Bool {
        if selection != activeProvider { return true }
        return selection != .codex && ((normalizedBaseURL ?? baseURL) != configured?.baseURL ||
            (draft?.model ?? model) != configured?.model || draft?.workspaceID != configured?.workspaceID ||
            !apiKey.isEmpty || (hasSavedKey && !useSavedKey))
    }

    private var canSave: Bool { hasChanges && (selection == .codex || (draft != nil && !needsAPIKey)) }
    private var savedProvider: CustomAIProvider? {
        selection == .codex || hasChanges ? nil : configured
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if summarizeSavedProvider, !editingProvider, let provider = savedProvider {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("\(selection.title) saved", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DaylistStyle.connected)
                        Text(verbatim: provider.model)
                            .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Button("Edit provider") { editingProvider = true }
                        .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            providerChoice(.codex)
                            providerChoice(.custom)
                        }
                        HStack(spacing: 10) {
                            providerChoice(.claude)
                            providerChoice(.gemini)
                        }
                    }
                    VStack(spacing: 10) {
                        ForEach(AIProviderKind.allCases, id: \.self) { providerChoice($0) }
                    }
                }

                if selection != .codex {
                    externalFields
                } else if !summarizeSavedProvider && store.connectorAccess != .ready {
                    ConnectorSetupCard()
                }
            }

            if hasChanges {
                HStack(spacing: 12) {
                    Text("Currently using \(activeConfiguration?.model ?? activeProvider.title)")
                        .font(.system(size: 12))
                        .foregroundStyle(DaylistStyle.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Save provider", action: apply)
                        .buttonStyle(DaylistButtonStyle())
                        .disabled(!canSave)
                }
            } else if let provider = savedProvider {
                savedProviderActions(provider)
            }
            if let saveError {
                Text(saveError).foregroundStyle(DaylistStyle.error)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: sync)
        .onChange(of: activeProvider) { sync() }
        .onChange(of: activeConfiguration) { sync() }
        .onChange(of: normalizedBaseURL) { modelListRevision &+= 1 }
        .onChange(of: apiKey) { modelListRevision &+= 1 }
        .onChange(of: workspaceID) { modelListRevision &+= 1 }
        .onChange(of: useSavedKey) { modelListRevision &+= 1 }
        .onChange(of: savedProvider) { clearConnectionTest() }
        .onDisappear(perform: clearConnectionTest)
        .task(id: testingConnection) {
            if testingConnection { await testConnection() }
        }
    }

    private func providerChoice(_ kind: AIProviderKind) -> some View {
        let detail: String
        let symbol: String
        switch kind {
        case .codex:
            detail = "ChatGPT sign-in or local Codex setup"
            symbol = "chevron.left.forwardslash.chevron.right"
        case .claude:
            detail = "Claude Console API key"
            symbol = "asterisk"
        case .gemini:
            detail = "Google AI Studio API key"
            symbol = "sparkles"
        case .custom:
            detail = "OpenRouter, LiteLLM, or your own"
            symbol = "link"
        }
        let selected = selection == kind
        return Button {
            guard selection != kind else { return }
            manualModel = false
            loadFields(for: kind)
        } label: {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? DaylistStyle.accentInk : DaylistStyle.body)
                    .frame(width: 34, height: 34)
                    .background(selected ? DaylistStyle.card : DaylistStyle.soft,
                                in: RoundedRectangle(cornerRadius: DaylistStyle.controlRadius))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(DaylistStyle.ink)
                    Text(detail).font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(selected ? DaylistStyle.accentInk : DaylistStyle.muted)
                    .accessibilityHidden(true)
            }
            .padding(11)
            .frame(minWidth: 204, maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .daylistCard(fill: selected ? DaylistStyle.blush : DaylistStyle.card,
                         border: selected ? DaylistStyle.accentInk.opacity(0.55) : DaylistStyle.divider)
            .contentShape(RoundedRectangle(cornerRadius: DaylistStyle.cardRadius))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var externalFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { endpointFields }
                VStack(alignment: .leading, spacing: 12) { endpointFields }
            }

            modelField

            Label("Included source text is sent to this endpoint. API keys are stored in macOS Keychain.", systemImage: "lock")
                .font(.system(size: 11))
                .foregroundStyle(DaylistStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .daylistCard(fill: DaylistStyle.soft, border: DaylistStyle.divider)
    }

    @ViewBuilder private var endpointFields: some View {
        if selection == .custom { baseURLField }
        apiKeyField
        if selection == .claude {
            VStack(alignment: .leading, spacing: 6) {
                input("Workspace ID (optional)", field: .workspaceID) {
                    TextField("Workspace ID (optional)", text: $workspaceID,
                              prompt: Text("wrkspc_…").foregroundStyle(DaylistStyle.muted))
                }
                Text("For organization-scoped Claude keys.")
                    .font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var baseURLField: some View {
        VStack(alignment: .leading, spacing: 6) {
            input("Base URL", field: .baseURL) {
                TextField("Base URL", text: $baseURL,
                          prompt: Text(verbatim: "https://openrouter.ai/api/v1").foregroundStyle(DaylistStyle.muted))
                    .onSubmit { focusedField = .apiKey }
            }
            if focusedField != .baseURL && !baseURL.isEmpty && normalizedBaseURL == nil {
                Text("Enter an HTTPS URL, or use HTTP for localhost.")
                    .font(.system(size: 11)).foregroundStyle(DaylistStyle.error)
            } else {
                Text(verbatim: "Local LiteLLM uses http://localhost:4000.")
                    .font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var apiKeyField: some View {
        VStack(alignment: .leading, spacing: 8) {
            input("API key", field: .apiKey) {
                SecureField("API key", text: $apiKey,
                            prompt: Text(hasSavedKey && useSavedKey ? "Saved in Keychain" :
                                            selection == .custom ? "Enter a key if required" : "Enter your \(selection.title) API key")
                                .foregroundStyle(DaylistStyle.muted))
                    .onSubmit {
                        if manualModel { focusedField = .model }
                        else { browseModels() }
                    }
            }
            if hasSavedKey && apiKey.isEmpty {
                Toggle("Use saved API key", isOn: $useSavedKey)
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox).controlSize(.small)
            }
            if !hasSavedKey, let keyURL {
                Link(selection == .claude ? "Get a key in Claude Console" : "Get a key in Google AI Studio", destination: keyURL)
                    .font(.system(size: 11))
            }
        }
    }

    private var keyURL: URL? {
        switch selection {
        case .claude: return URL(string: "https://platform.claude.com/keys/api-keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .codex, .custom: return nil
        }
    }

    private var modelField: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                fieldLabel("Model")
                if manualModel {
                    Spacer()
                    Button("Browse models", action: browseModels)
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                        .disabled(!canLoadModels)
                }
            }
            if manualModel {
                styledInput(.model) {
                    TextField("Model", text: $model,
                              prompt: Text("Model ID or proxy alias").foregroundStyle(DaylistStyle.muted))
                        .onSubmit(apply)
                }
            } else {
                ProviderModelPicker(model: $model, isPresented: $showModels,
                                    canLoad: canLoadModels, credentialsRevision: modelListRevision,
                                    disabledPrompt: needsAPIKey ? "Enter an API key first" : "Enter a base URL first",
                                    open: browseModels) {
                    try await store.loadProviderModels(kind: selection, baseURL: baseURL, apiKey: apiKey,
                                                       useSavedKey: useSavedKey, workspaceID: workspaceID)
                } enterManually: {
                    manualModel = true
                    focusedField = .model
                }
            }
        }
    }

    private func savedProviderActions(_ provider: CustomAIProvider) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                let message = provider.credentialID == nil
                    ? "Connection settings saved on this Mac."
                    : "API key saved securely in macOS Keychain."
                providerStatus(message, symbol: "lock.circle.fill", color: DaylistStyle.connected)
                Spacer(minLength: 0)
                Button {
                    connectionResult = nil
                    testingConnection = true
                } label: {
                    if testingConnection {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("Testing…")
                        }
                    } else {
                        Label("Test connection", systemImage: "bolt.horizontal.circle")
                    }
                }
                .buttonStyle(DaylistButtonStyle(kind: .secondary))
                .fixedSize()
                .disabled(testingConnection)
                .help("Send a short sample prompt using the saved model and credentials.")
            }
            if let connectionResult {
                switch connectionResult {
                case .success:
                    providerStatus("Connection verified. \(provider.model) accepted a chat request.",
                                   symbol: "checkmark.circle.fill", color: DaylistStyle.connected)
                case .failure(let error):
                    providerStatus(error.localizedDescription, symbol: "exclamationmark.circle.fill", color: DaylistStyle.error)
                }
            }
        }
    }

    private func providerStatus(_ message: String, symbol: String, color: Color) -> some View {
        Label(message, systemImage: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func input<Content: View>(_ title: String, field: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            fieldLabel(title)
            styledInput(field, content: content)
        }
        .frame(minWidth: 174, maxWidth: .infinity, alignment: .leading)
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DaylistStyle.ink).accessibilityHidden(true)
    }

    private func styledInput<Content: View>(_ field: Field, @ViewBuilder content: () -> Content) -> some View {
        content()
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(DaylistStyle.ink)
            .focused($focusedField, equals: field)
            .focusEffectDisabled()
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .daylistControl(fill: DaylistStyle.card,
                            border: focusedField == field ? DaylistStyle.focus : DaylistStyle.border)
    }

    private func browseModels() {
        guard canLoadModels else { return }
        focusedField = nil
        manualModel = false
        showModels = true
    }

    private func clearConnectionTest() {
        testingConnection = false
        connectionResult = nil
    }

    private func testConnection() async {
        do {
            try await store.testProviderConnection()
            try Task.checkCancellation()
            connectionResult = .success(())
        } catch {
            guard !Task.isCancelled else { return }
            connectionResult = .failure(error)
        }
        testingConnection = false
    }

    private func apply() {
        guard canSave else { return }
        do {
            try store.setAIProvider(selection == .codex ? nil : draft, kind: selection, apiKey: apiKey, useSavedKey: useSavedKey)
            editingProvider = false
            sync()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func sync() {
        if selection != activeProvider { manualModel = false }
        loadFields(for: activeProvider)
    }

    private func loadFields(for kind: AIProviderKind) {
        selection = kind
        baseURL = kind.fixedBaseURL ?? configured?.baseURL ?? ""
        model = configured?.model ?? ""
        workspaceID = configured?.workspaceID ?? ""
        apiKey = ""
        useSavedKey = true
        saveError = nil
        focusedField = nil
        showModels = false
        modelListRevision &+= 1
    }
}
