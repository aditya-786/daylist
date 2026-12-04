import SwiftUI

struct ProviderModelPicker: View {
    private struct LoadID: Equatable {
        let credentialsRevision: Int
        let attempt: Int
    }

    @Binding var model: String
    @Binding var isPresented: Bool
    let canLoad: Bool
    let credentialsRevision: Int
    var disabledPrompt = "Enter a base URL first"
    let open: () -> Void
    let load: () async throws -> [String]
    let enterManually: () -> Void

    @State private var loadedCatalogue: (id: LoadID, result: Result<[String], Error>)?
    @State private var filter = ""
    @State private var attempt = 0

    private static let rowHeight: CGFloat = 30

    private var selectionLabel: String {
        if !model.isEmpty { return model }
        return canLoad ? "Choose a model" : disabledPrompt
    }

    var body: some View {
        Button(action: open) {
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
            let id = LoadID(credentialsRevision: credentialsRevision, attempt: attempt)
            let result = loadedCatalogue?.id == id ? loadedCatalogue?.result : nil
            VStack(alignment: .leading, spacing: 10) {
                switch result {
                case .success(let models) where !models.isEmpty:
                    catalogue(models)
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(DaylistStyle.error)
                        .fixedSize(horizontal: false, vertical: true)
                case .success:
                    Text("The endpoint returned no models.").foregroundStyle(DaylistStyle.muted)
                case nil:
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
                    if let result {
                        Button(refreshLabel(result), systemImage: "arrow.clockwise") {
                            attempt &+= 1
                        }
                        .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
                    }
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(width: 380)
            .background(DaylistStyle.card)
            .task(id: id) { await loadIfNeeded(id) }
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
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches, id: \.self) { identifier in
                            Button {
                                model = identifier
                                isPresented = false
                            } label: {
                                HStack(spacing: 8) {
                                    Text(verbatim: identifier).foregroundStyle(DaylistStyle.ink)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if identifier == model {
                                        Image(systemName: "checkmark").foregroundStyle(DaylistStyle.accentInk)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: Self.rowHeight)
                                .background(identifier == model ? DaylistStyle.blush : Color.clear,
                                            in: RoundedRectangle(cornerRadius: DaylistStyle.controlRadius))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(identifier)
                            .accessibilityAddTraits(identifier == model ? .isSelected : [])
                        }
                    }
                }
                // The popover needs a concrete list height when the catalogue first arrives.
                .frame(height: min(270, CGFloat(matches.count) * Self.rowHeight))
            }
        }
    }

    private func chooseManual() {
        isPresented = false
        enterManually()
    }

    private func refreshLabel(_ result: Result<[String], Error>) -> String {
        if case .failure = result { return "Try again" }
        return "Refresh list"
    }

    private func loadIfNeeded(_ id: LoadID) async {
        guard loadedCatalogue?.id != id else { return }
        filter = ""
        do {
            let result = try await load()
            try Task.checkCancellation()
            loadedCatalogue = (id, .success(result))
        } catch {
            if !Task.isCancelled { loadedCatalogue = (id, .failure(error)) }
        }
    }
}
