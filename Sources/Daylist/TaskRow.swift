import AppKit
import DaylistCore
import SwiftUI

extension TaskPriority {
    var sectionTitle: String {
        switch self {
        case .high: return "High priority"
        case .normal: return "Normal priority"
        case .low: return "Low priority"
        }
    }

    var symbol: String {
        switch self {
        case .high: return "flag.fill"
        case .normal: return "equal"
        case .low: return "arrow.down"
        }
    }
}

struct TaskRow: View, Equatable {
    @Environment(\.openWindow) private var openWindow
    let store: AppStore
    let task: TodoItem
    let lists: [TodoList]
    let day: Date
    var sortingExplanation = ""
    var compact = false
    var effect: TaskCompletion?
    let onComplete: () -> Void
    @State private var expanded = false
    @State private var hovered = false

    nonisolated static func == (first: TaskRow, second: TaskRow) -> Bool {
        guard first.store === second.store, first.lists == second.lists, first.day == second.day,
              first.sortingExplanation == second.sortingExplanation, first.compact == second.compact,
              first.effect?.startedAt == second.effect?.startedAt else { return false }
        // A scan can see the same task again without changing any of its visible content.
        var presentation = first.task
        presentation.lastSeen = second.task.lastSeen
        return presentation == second.task
    }

    private var checked: Bool { task.state == .done || effect != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: compact ? 7 : 10) {
                completionControl
                if compact {
                    VStack(alignment: .leading, spacing: 3) {
                        title
                        HStack(spacing: 6) {
                            sourceLink
                            if task.priority == .high {
                                Image(systemName: task.priority.symbol).foregroundStyle(DaylistStyle.priority).accessibilityLabel("High priority")
                            } else {
                                Text(task.priority == .normal ? "Normal" : "Low")
                            }
                            timing
                        }.font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                title
                                HStack(spacing: 7) {
                                    timing
                                    if !expanded && !task.detail.isEmpty {
                                        Text(task.detail).font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                                            .lineLimit(1).truncationMode(.tail)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(hovered || expanded ? DaylistStyle.ink : DaylistStyle.disabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(task.title).accessibilityIdentifier("task.details.\(task.taskKey)")
                        .accessibilityValue(expanded ? "Details expanded" : "Details collapsed")
                        .accessibilityHint("Show task details, source excerpt and list assignment")
                    sourceLink.frame(width: 112, alignment: .leading)
                }
                actions
            }.padding(.horizontal, compact ? 3 : 5).padding(.vertical, compact ? 8 : 12)
            if expanded && !compact {
                VStack(alignment: .leading, spacing: 7) {
                    if !task.detail.isEmpty { Text(task.detail).font(.system(size: 13)).textSelection(.enabled) }
                    if !task.evidence.isEmpty {
                        Text("Source excerpt").font(.system(size: 11, weight: .semibold)).foregroundStyle(DaylistStyle.muted)
                        Text(task.evidence).font(.system(size: 13)).textSelection(.enabled)
                    }
                    Label(sortingExplanation, systemImage: "folder")
                        .font(.system(size: 12)).foregroundStyle(DaylistStyle.muted)
                }.foregroundStyle(DaylistStyle.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(DaylistStyle.soft, in: RoundedRectangle(cornerRadius: 9))
                    .padding(.leading, 40).padding(.trailing, 6).padding(.bottom, 12)
            }
        }.background(rowFill, in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
            .disabled(effect != nil)
            .allowsHitTesting(effect == nil)
            .accessibilityHidden(effect != nil)
    }

    @ViewBuilder private var completionControl: some View {
        let mark = TaskCompletionMark(checked: checked, compact: compact, effect: effect)
        if effect != nil {
            mark
        } else {
            Button {
                if task.state == .done { store.setState(task, .open) }
                else { onComplete() }
            } label: {
                mark
            }.buttonStyle(.plain).accessibilityLabel(task.state == .done ? "Reopen \(task.title)" : "Mark \(task.title) done")
        }
    }

    private var rowFill: Color {
        if effect != nil { return DaylistStyle.blush }
        return hovered ? DaylistStyle.soft.opacity(0.65) : .clear
    }

    private var title: some View {
        Text(task.title).font(.system(size: compact ? 13 : 15, weight: .medium))
            .foregroundStyle(DaylistStyle.ink).strikethrough(checked)
            .lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true).help(task.title)
    }

    private var sourceLink: some View {
        Button { store.openSource(task) } label: {
            HStack(spacing: 5) {
                ConnectorIcon(source: task.source, size: compact ? 14 : 16, tiled: false)
                Text(task.source.title).font(.system(size: compact ? 11 : 12)).lineLimit(1)
            }.foregroundStyle(DaylistStyle.body).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Open in \(task.source.title)").accessibilityLabel("Open source in \(task.source.title)")
    }

    @ViewBuilder private var timing: some View {
        if let due = task.due {
            let info = dueLabel(due)
            Label(info.text, systemImage: "calendar").font(.system(size: 11, weight: .medium))
                .foregroundStyle(info.overdue ? DaylistStyle.error : DaylistStyle.muted)
                .lineLimit(1).fixedSize().help(due)
        }
        if let until = task.snoozedUntil, until > Date.now {
            Label(until.formatted(date: .abbreviated, time: .omitted), systemImage: "moon")
                .font(.system(size: 11)).foregroundStyle(DaylistStyle.muted)
        }
    }

    private static let dateParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func dueLabel(_ raw: String) -> (text: String, overdue: Bool) {
        guard let date = Self.dateParser.date(from: raw) else { return ("Due \(raw)", false) }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: day) { return ("Due today", false) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: day), calendar.isDate(date, inSameDayAs: tomorrow) {
            return ("Due tomorrow", false)
        }
        let overdue = task.state == .open && date < day
        let formatted = calendar.isDate(date, equalTo: day, toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(date: .abbreviated, time: .omitted)
        return (overdue ? "Overdue · \(formatted)" : "Due \(formatted)", overdue)
    }

    private var actions: some View {
        Menu {
            Button("Open source") { store.openSource(task) }
            if task.state != .open { Button("Reopen") { store.setState(task, .open) } }
            else {
                Button("Done", action: onComplete)
                if task.snoozedUntil != nil { Button("Bring back now") { store.unsnooze(task) } }
                Button("Snooze until tomorrow") { store.snooze(task) }
                Button("Dismiss suggestion") { store.setState(task, .dismissed) }
            }
            Divider()
            Menu("Move to list") {
                ForEach(lists) { list in
                    Button { store.move(task, to: list.id) } label: { Label(list.name, systemImage: list.symbol) }
                }
            }
            if task.workspaceOverride != nil {
                Button("Use automatic sorting") { store.move(task, to: nil) }
            }
            Button("Create rule from this task…") {
                if compact {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                store.ruleFromTask = TaskTextRule(text: task.title, source: task.source,
                                                  destination: store.workspace == .unsorted ? .personal : store.workspace)
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DaylistStyle.muted).frame(width: 28, height: 28)
                .background(hovered ? DaylistStyle.soft : .clear, in: Circle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).tint(DaylistStyle.ink).fixedSize().accessibilityLabel("Task actions")
    }
}
