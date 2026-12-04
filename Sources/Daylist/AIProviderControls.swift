import DaylistCore
import SwiftUI

struct AIProviderControls: View {
    private enum Field: Hashable { case baseURL, model, apiKey }

    @EnvironmentObject private var store: AppStore
    @State private var useCustom = false
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var useSavedKey = true
    @State private var saveError: String?
    @FocusState private var focusedField: Field?

    private var configured: CustomAIProvider? { store.saved.settings.customAIProvider }
    private var draft: CustomAIProvider? { CustomAIProvider(baseURL: baseURL, model: model) }
    private var hasSavedKey: Bool {
        configured?.credentialID != nil && configured?.baseURL == draft?.baseURL
    }

    private var hasChanges: Bool {
        if useCustom != (configured?.enabled == true) { return true }
        return useCustom && ((draft?.baseURL ?? baseURL) != configured?.baseURL ||
            (draft?.model ?? model) != configured?.model || !apiKey.isEmpty || (hasSavedKey && !useSavedKey))
    }

    private var canSave: Bool { hasChanges && (!useCustom || draft != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { providerChoices }
                VStack(spacing: 10) { providerChoices }
            }

            if useCustom { customFields }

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
            }
            if let saveError {
                Text(saveError).foregroundStyle(DaylistStyle.error)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: sync)
        .onChange(of: configured) { sync() }
    }

    @ViewBuilder private var providerChoices: some View {
        providerChoice("Codex", detail: "Use your installed setup", symbol: "chevron.left.forwardslash.chevron.right", custom: false)
        providerChoice("Custom endpoint", detail: "OpenRouter, LiteLLM, or your own", symbol: "link", custom: true)
    }

    private func providerChoice(_ title: String, detail: String, symbol: String, custom: Bool) -> some View {
        let selected = useCustom == custom
        return Button {
            useCustom = custom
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
            VStack(alignment: .leading, spacing: 6) {
                input("Base URL", field: .baseURL) {
                    TextField("Base URL", text: $baseURL,
                              prompt: Text("https://openrouter.ai/api/v1").foregroundStyle(DaylistStyle.muted))
                        .onSubmit { focusedField = .model }
                }
                if focusedField != .baseURL && !baseURL.isEmpty && CustomAIProvider(baseURL: baseURL, model: "model") == nil {
                    Text("Enter an HTTPS URL, or use HTTP for localhost.")
                        .font(.system(size: 11)).foregroundStyle(DaylistStyle.error)
                } else {
                    Text(verbatim: "Chat Completions base URL. Local LiteLLM uses http://localhost:4000.")
                        .font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { modelFields }
                VStack(alignment: .leading, spacing: 12) { modelFields }
            }

            Label("Included source text is sent to this endpoint. API keys are stored in macOS Keychain.", systemImage: "lock")
                .font(.system(size: 11))
                .foregroundStyle(DaylistStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .daylistCard(fill: DaylistStyle.soft, border: DaylistStyle.divider)
    }

    @ViewBuilder private var modelFields: some View {
        input("Model", field: .model) {
            TextField("Model", text: $model, prompt: Text("Model ID or proxy alias").foregroundStyle(DaylistStyle.muted))
                .onSubmit { focusedField = .apiKey }
        }
        VStack(alignment: .leading, spacing: 8) {
            input("API key", field: .apiKey) {
                SecureField("API key", text: $apiKey,
                            prompt: Text(hasSavedKey && useSavedKey ? "Saved in Keychain" : "Enter a key if required")
                                .foregroundStyle(DaylistStyle.muted))
                    .onSubmit(apply)
            }
            if hasSavedKey && apiKey.isEmpty {
                Toggle("Use saved API key", isOn: $useSavedKey)
                    .font(.system(size: 12))
                    .toggleStyle(.checkbox).controlSize(.small)
            }
        }
    }

    private func input<Content: View>(_ title: String, field: Field, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DaylistStyle.ink)
                .accessibilityHidden(true)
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
        .frame(minWidth: 174, maxWidth: .infinity, alignment: .leading)
    }

    private func apply() {
        guard canSave else { return }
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
        focusedField = nil
    }
}
