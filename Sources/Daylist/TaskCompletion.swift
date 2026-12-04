import DaylistCore
import SwiftUI

struct TaskCompletion {
    static let duration: TimeInterval = 0.36
    let task: TodoItem
    let startedAt = Date.now
}

@MainActor
final class TaskCompletions: ObservableObject {
    private struct Entry {
        let effect: TaskCompletion
        let page: AppPage
        let list: TaskWorkspace
    }

    @Published private var entries: [String: Entry] = [:]

    func effects(on page: AppPage, in store: AppStore) -> [String: TaskCompletion] {
        guard !entries.isEmpty else { return [:] }
        let list = store.workspace
        return store.workspaceTasks.reduce(into: [:]) { effects, task in
            guard task.state == .done, let entry = entries[task.taskKey],
                  entry.page == page, entry.list == list else { return }
            effects[task.taskKey] = entry.effect
        }
    }

    func complete(_ task: TodoItem, on page: AppPage, in store: AppStore, reduceMotion: Bool) {
        guard store.setState(task, .done), !reduceMotion else { return }

        // The saved task is already done. Hold its former row only while the checkmark animates.
        let effect = TaskCompletion(task: task)
        let key = task.taskKey
        entries[key] = Entry(effect: effect, page: page, list: store.workspace)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(TaskCompletion.duration))
            guard let self, self.entries[key]?.effect.startedAt == effect.startedAt else { return }
            withAnimation(.easeInOut(duration: 0.22)) { self.entries[key] = nil }
        }
    }
}

struct TaskCompletionMark: View {
    let checked: Bool
    let compact: Bool
    let effect: TaskCompletion?

    private var size: CGFloat { compact ? 16 : 19 }

    var body: some View {
        Group {
            if let effect {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { clock in
                    let progress = min(1, max(0, clock.date.timeIntervalSince(effect.startedAt) / TaskCompletion.duration))
                    let pop = easeOut(min(progress / 0.30, 1))
                    let settle = easeOut(min(max((progress - 0.30) / 0.50, 0), 1))

                    mark.scaleEffect(0.82 + 0.45 * pop - 0.27 * settle)
                        .overlay {
                            CompletionSparks(progress: progress, radius: size / 2)
                        }
                }
            } else {
                mark
            }
        }.frame(width: compact ? 23 : 26, height: 28).contentShape(Rectangle())
    }

    private var mark: some View {
        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
            .font(.system(size: size))
            .foregroundStyle(checked ? DaylistStyle.accentInk : DaylistStyle.disabled)
    }

    private func easeOut(_ progress: Double) -> Double {
        1 - pow(1 - progress, 3)
    }
}

private struct CompletionSparks: View {
    let progress: Double
    let radius: CGFloat

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let travel = 1 - pow(1 - progress, 2)
            let fade = pow(1 - progress, 1.6)
            let ringRadius = radius + 8 * travel
            let ring = Path(ellipseIn: CGRect(x: center.x - ringRadius, y: center.y - ringRadius,
                                              width: 2 * ringRadius, height: 2 * ringRadius))
            context.stroke(ring, with: .color(DaylistStyle.accent.opacity(0.42 * fade)), lineWidth: 1)

            for index in 0..<6 {
                let angle = Double(index) * .pi / 3 + .pi / 12
                let distance = radius + 2 + (index.isMultiple(of: 2) ? 8 : 6) * travel
                let length = (index.isMultiple(of: 2) ? 4.5 : 3) * (1 - 0.45 * progress)
                let start = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
                let end = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
                let line = Path { path in
                    path.move(to: start)
                    path.addLine(to: end)
                }
                context.stroke(line, with: .color(DaylistStyle.accent.opacity(fade)),
                               style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }.frame(width: 48, height: 48).allowsHitTesting(false).accessibilityHidden(true)
    }
}
