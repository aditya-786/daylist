import DaylistCore
import SwiftUI

struct AIProviderControls: View {
    private enum Field: Hashable { case baseURL, model, apiKey }

    var summarizeSavedProvider = false

    @EnvironmentObject private var store: AppStore
    @State private var useCustom = false
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var useSavedKey = true
    @State private var saveError: String?
    @State private var editingProvider = false
    @State private var testingConnection = false
    @State private var connectionResult: Result<Void, Error>?
    @State private var manualModel = false
    @State private var showModels = false
    @State private var modelListRevision = 0
    @FocusState private var focusedField: Field?

    private var configured: CustomAIProvider? { store.saved.settings.customAIProvider }
    private var draft: CustomAIProvider? { CustomAIProvider(baseURL: baseURL, model: model) }
    private var normalizedBaseURL: String? { CustomAIProvider.normalizedBaseURL(baseURL) }
    private var hasSavedKey: Bool {
        configured?.credentialID != nil && configured?.baseURL == normalizedBaseURL
    }

    private var hasChanges: Bool {
        if useCustom != (configured?.enabled == true) { return true }
        return useCustom && ((draft?.baseURL ?? baseURL) != configured?.baseURL ||
            (draft?.model ?? model) != configured?.model || !apiKey.isEmpty || (hasSavedKey && !useSavedKey))
    }

    private var canSave: Bool { hasChanges && (!useCustom || draft != nil) }
    private var savedCustomProvider: CustomAIProvider? {
        guard useCustom, !hasChanges, configured?.enabled == true else { return nil }
        return configured
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if summarizeSavedProvider, !editingProvider, let provider = savedCustomProvider {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Custom endpoint saved", systemImage: "checkmark.circle.fill")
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
                    HStack(spacing: 10) { providerChoices }
                    VStack(spacing: 10) { providerChoices }
                }

                if useCustom { customFields }
            }

            if hasChanges {
                HStack(spacing: 12) {
                    Text(configured?.enabled == true ? "Currently using \(configured?.model ?? "")" : "Currently using Codex")
                        .font(.system(size: 12))
                        .foregroundStyle(DaylistStyle.muted)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Save provider", action: apply)
                        .buttonStyle(DaylistButtonStyle())
                        .disabled(!canSave)
                }
            } else if let provider = savedCustomProvider {
                savedProviderActions(provider)
            }
            if let saveError {
                Text(saveError).foregroundStyle(DaylistStyle.error)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: sync)
        .onChange(of: configured) { sync() }
        .onChange(of: normalizedBaseURL) { modelListRevision &+= 1 }
        .onChange(of: apiKey) { modelListRevision &+= 1 }
        .onChange(of: useSavedKey) { modelListRevision &+= 1 }
        .onChange(of: savedCustomProvider) { clearConnectionTest() }
        .onDisappear(perform: clearConnectionTest)
        .task(id: testingConnection) {
            if testingConnection { await testConnection() }
        }
    }

    @ViewBuilder private var providerChoices: some View {
        providerChoice("Codex", detail: "Use your installed setup", symbol: "chevron.left.forwardslash.chevron.right", custom: false)
        providerChoice("Custom endpoint", detail: "OpenRouter, LiteLLM, or your own", symbol: "link", custom: true)
    }

    private func providerChoice(_ title: String, detail: String, symbol: String, custom: Bool) -> some View {
        let selected = useCustom == custom
        return Button {
            useCustom = custom
            showModels = false
            focusedField = nil
            saveError = nil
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
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(DaylistStyle.ink)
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

    private var customFields: some View {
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
        VStack(alignment: .leading, spacing: 8) {
            input("API key", field: .apiKey) {
                SecureField("API key", text: $apiKey,
                            prompt: Text(hasSavedKey && useSavedKey ? "Saved in Keychain" : "Enter a key if required")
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
                        .disabled(normalizedBaseURL == nil)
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
                                    canLoad: normalizedBaseURL != nil, credentialsRevision: modelListRevision,
                                    open: browseModels) {
                    try await store.loadProviderModels(baseURL: baseURL, apiKey: apiKey, useSavedKey: useSavedKey)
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
        guard normalizedBaseURL != nil else { return }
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
            try store.setAIProvider(useCustom ? draft : nil, apiKey: apiKey, useSavedKey: useSavedKey)
            editingProvider = false
            sync()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func sync() {
        useCustom = configured?.enabled == true
        baseURL = configured?.baseURL ?? ""
        model = configured?.model ?? ""
        apiKey = ""
        useSavedKey = true
        saveError = nil
        focusedField = nil
        showModels = false
        modelListRevision &+= 1
    }
}
