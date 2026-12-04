import SwiftUI

struct ProviderModelPicker: View {
    @Binding var model: String
    @Binding var isPresented: Bool
    let canLoad: Bool
    let load: () async throws -> [String]
    let enterManually: () -> Void

    @State private var models: [String]?
    @State private var loadError: String?
    @State private var filter = ""
    @State private var reload = 0

    private var selectionLabel: String {
        if !model.isEmpty { return model }
        return canLoad ? "Choose a model" : "Enter a base URL first"
    }

    var body: some View {
        Button { isPresented.toggle() } label: {
            HStack(spacing: 10) {
                Text(verbatim: selectionLabel)
                    .foregroundStyle(model.isEmpty ? DaylistStyle.muted : DaylistStyle.ink)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DaylistStyle.muted)
                    .accessibilityHidden(true)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .daylistControl(fill: DaylistStyle.card, border: isPresented ? DaylistStyle.focus : DaylistStyle.border)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model")
        .accessibilityValue(selectionLabel)
        .disabled(!canLoad)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                if let models, !models.isEmpty {
                    catalogue(models)
                } else if let loadError {
                    Text(loadError).foregroundStyle(DaylistStyle.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else if models != nil {
                    Text("The endpoint returned no models.").foregroundStyle(DaylistStyle.muted)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading models…").foregroundStyle(DaylistStyle.muted)
                    }.padding(.vertical, 5)
                }
                Hairline()
                HStack {
                    Button("Enter model ID", action: chooseManual)
                        .buttonStyle(.link)
                    Spacer()
                    if models != nil || loadError != nil {
                        Button(loadError == nil ? "Refresh list" : "Try again", systemImage: "arrow.clockwise") {
                            models = nil
                            loadError = nil
                            reload += 1
                        }
                        .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    }
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(width: 380)
            .background(DaylistStyle.card)
            .task(id: reload) { await loadIfNeeded() }
        }
    }

    private func catalogue(_ models: [String]) -> some View {
        let matches = filter.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(filter) }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Search models", text: $filter)
                .textFieldStyle(.roundedBorder)
            if matches.isEmpty {
                Text("No matching models.").foregroundStyle(DaylistStyle.muted)
                    .padding(.vertical, 5)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(matches, id: \.self) { identifier in
                            Button {
                                model = identifier
                                isPresented = false
                            } label: {
                                HStack(spacing: 8) {
                                    Text(verbatim: identifier).foregroundStyle(DaylistStyle.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    if identifier == model {
                                        Image(systemName: "checkmark").foregroundStyle(DaylistStyle.accentInk)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(identifier == model ? DaylistStyle.blush : Color.clear,
                                            in: RoundedRectangle(cornerRadius: DaylistStyle.controlRadius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(identifier == model ? .isSelected : [])
                        }
                    }
                }
                .frame(maxHeight: 272)
            }
        }
    }

    private func chooseManual() {
        isPresented = false
        enterManually()
    }

    private func loadIfNeeded() async {
        guard models == nil, loadError == nil else { return }
        do {
            let result = try await load()
            try Task.checkCancellation()
            models = result
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
        }
    }
}
