import DaylistCore
import SwiftUI

struct CompletionUndo {
    let id = UUID()
    let taskKey: String
    let title: String
    let previousState: TaskState
    let previousSnooze: Date?
    let expiresAt = ContinuousClock.now.advanced(by: .seconds(6))

    init(task: TodoItem) {
        taskKey = task.taskKey
        title = task.title
        previousState = task.state
        previousSnooze = task.snoozedUntil
    }
}

struct CompletionUndoBanner: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var compact = false

    var body: some View {
        if let offer = store.completionUndo {
            banner(offer)
                .frame(width: compact ? nil : 326)
                .padding(.top, compact ? 10 : 0)
                .padding(.trailing, compact ? 0 : DaylistStyle.pageInset)
                .padding(.bottom, compact ? 10 : 24)
                .transition(.identity)
        }
    }

    private func banner(_ offer: CompletionUndo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(DaylistStyle.accentInk)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("To-do completed").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DaylistStyle.ink)
                Text(offer.title).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                    .lineLimit(1).help(offer.title)
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            Button("Undo") {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                    _ = store.undoCompletion(offer.id)
                }
            }.buttonStyle(DaylistButtonStyle(compact: true))
                .accessibilityLabel("Undo completion of \(offer.title)")
                .accessibilityIdentifier("completion.undo")
        }.padding(.horizontal, 12).padding(.vertical, compact ? 7 : 10)
            .daylistCard(fill: compact ? DaylistStyle.soft : DaylistStyle.card)
            .shadow(color: .black.opacity(compact ? 0 : 0.12), radius: 12, y: 5)
    }
}
