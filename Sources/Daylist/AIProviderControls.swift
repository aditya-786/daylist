import DaylistCore
import SwiftUI

struct AIProviderControls: View {
    @EnvironmentObject private var store: AppStore
    @State private var useCustom = false
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var useSavedKey = true
    @State private var saveError: String?

    private var configured: CustomAIProvider? { store.saved.settings.customAIProvider }
    private var draft: CustomAIProvider? { CustomAIProvider(baseURL: baseURL, model: model) }
    private var hasSavedKey: Bool {
        configured?.credentialID != nil && configured?.baseURL == draft?.baseURL
    }

    private var canSave: Bool {
        guard useCustom else { return configured?.enabled == true }
        guard let draft else { return false }
        return configured?.enabled != true || draft.baseURL != configured?.baseURL ||
            draft.model != configured?.model || !apiKey.isEmpty || (hasSavedKey && !useSavedKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker("AI provider", selection: $useCustom) {
                Text("Codex").tag(false)
                Text("Custom endpoint").tag(true)
            }
            .pickerStyle(.segmented)

            if useCustom {
                customFields
            } else {
                Text("Use your installed Codex setup to find to-dos in connected sources.")
                    .foregroundStyle(DaylistStyle.muted).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text(configured?.enabled == true ? "Active provider · \(configured?.model ?? "")" : "Active provider · Codex")
                    .foregroundStyle(DaylistStyle.muted)
                Spacer()
                Button("Save provider", action: apply)
                    .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    .disabled(!canSave)
            }
            if let saveError {
                Text(saveError).foregroundStyle(DaylistStyle.error)
            } else if useCustom && draft == nil && !baseURL.isEmpty && !model.isEmpty {
                Text("Enter a valid HTTPS base URL, or use HTTP for localhost.")
                    .foregroundStyle(DaylistStyle.error)
            }
        }
        .onAppear(perform: sync)
        .onChange(of: configured) { sync() }
    }

    @ViewBuilder private var customFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Base URL") {
                TextField("Base URL", text: $baseURL, prompt: Text("https://openrouter.ai/api/v1"))
                    .labelsHidden()
            }
            LabeledContent("Model") {
                TextField("Model", text: $model, prompt: Text("Model ID or proxy alias"))
                    .labelsHidden()
            }
            LabeledContent("API key") {
                SecureField("API key", text: $apiKey, prompt: Text(hasSavedKey ? "Saved in Keychain" : "Optional if your endpoint allows it"))
                    .labelsHidden()
            }
        }.textFieldStyle(.roundedBorder)

        if hasSavedKey && apiKey.isEmpty {
            Toggle("Use the saved API key", isOn: $useSavedKey)
                .toggleStyle(SwitchToggleStyle(tint: DaylistStyle.accent)).controlSize(.small)
        }
        Text("Use a Chat Completions endpoint. For local LiteLLM, enter http://localhost:4000. Daylist sends content from included sources to the endpoint to find to-dos. API keys are stored in macOS Keychain.")
            .foregroundStyle(DaylistStyle.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func apply() {
        do {
            try store.setAIProvider(useCustom ? draft : nil, apiKey: apiKey, useSavedKey: useSavedKey)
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
    }
}
