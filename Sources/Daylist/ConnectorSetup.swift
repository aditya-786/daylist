import SwiftUI

enum ConnectorAccess: Equatable {
    case unchecked, needsCodex, signedOut, ready
    case unavailable(String)

    var needsSignInOrInstall: Bool { self == .needsCodex || self == .signedOut }
}

struct ConnectorSetupCard: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: store.connectorAccess == .ready ? "checkmark.circle.fill" : "person.crop.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(store.connectorAccess == .ready ? DaylistStyle.connected : DaylistStyle.accentInk)
                    .frame(width: 36, height: 36)
                    .background(DaylistStyle.soft, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(detail).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if store.isCheckingConnections || store.signInProgress != nil {
                    ProgressView().controlSize(.small)
                }
            }
            actions
        }.padding(14).daylistCard(border: DaylistStyle.divider)
    }

    private var title: String {
        if store.signInProgress != nil { return "Sign in with ChatGPT" }
        switch store.connectorAccess {
        case .unchecked: return "Checking Codex"
        case .needsCodex: return "Install Codex to connect your apps"
        case .signedOut: return "Sign in to connect your apps"
        case .ready: return "ChatGPT connected"
        case .unavailable: return "Check your Codex connection"
        }
    }

    private var detail: String {
        if let progress = store.signInProgress { return progress }
        switch store.connectorAccess {
        case .unchecked: return "Daylist looks for Codex on this Mac and checks whether you’re signed in."
        case .needsCodex: return "Install ChatGPT for Mac or the standalone Codex CLI. Return to Daylist once it’s installed."
        case .signedOut: return "Sign in with ChatGPT to authorize Gmail, Slack, and other sources through Codex."
        case .ready: return "Connect the apps you use and turn on Include for the ones you want Daylist to scan."
        case .unavailable(let detail): return detail
        }
    }

    @ViewBuilder private var actions: some View {
        if store.signInProgress != nil {
            Button("Cancel sign-in", action: store.cancelSignIn)
                .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
        } else {
            switch store.connectorAccess {
            case .needsCodex:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { installActions }
                    VStack(alignment: .leading, spacing: 9) { installActions }
                }
            case .signedOut, .unavailable:
                HStack(spacing: 9) {
                    Button("Sign in with ChatGPT", action: store.signIn)
                        .buttonStyle(DaylistButtonStyle(compact: true))
                        .disabled(store.isCheckingConnections || store.isRefreshing)
                    chooseButton
                }
            case .unchecked, .ready:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var installActions: some View {
        #if arch(arm64)
        Link("Get ChatGPT for Mac", destination: URL(string: "https://chatgpt.com/download")!)
            .buttonStyle(DaylistButtonStyle(compact: true))
        #endif
        Link("Install Codex CLI", destination: URL(string: "https://learn.chatgpt.com/docs/cli")!)
            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
        chooseButton
    }

    private var chooseButton: some View {
        Button("Choose Codex…", action: store.chooseCodex)
            .buttonStyle(DaylistButtonStyle(kind: .secondary, compact: true))
            .disabled(store.isCheckingConnections || store.isRefreshing)
    }
}
