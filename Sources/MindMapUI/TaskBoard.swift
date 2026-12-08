import SwiftUI
import AppKit
import Foundation
import MindMapCore

@MainActor private enum BoardDates {
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .current
        value.firstWeekday = Calendar.current.firstWeekday
        return value
    }()
    private static let format: DateFormatter = {
        let value = DateFormatter()
        value.calendar = calendar
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = calendar.timeZone
        value.dateFormat = "yyyy-MM-dd"
        value.isLenient = false
        return value
    }()

    /// Tasks are calendar dates. Imported ISO timestamps retain their written
    /// date, so the timeline and its editor always agree across time zones.
    static func date(_ value: String?) -> Date? {
        guard let value else { return nil }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(raw.prefix(10))
        let bytes = Array(prefix.utf8)
        guard bytes.count == 10,
              bytes.enumerated().allSatisfy({ index, byte in
                  index == 4 || index == 7 ? byte == 45 : (48...57).contains(byte)
              }),
              raw.count == 10 || raw.dropFirst(10).first == "T" || raw.dropFirst(10).first == " ",
              let parsed = format.date(from: prefix),
              format.string(from: parsed) == prefix else { return nil }
        return calendar.startOfDay(for: parsed)
    }

    static func string(_ value: Date) -> String { format.string(from: value) }
}

private struct BoardTask: Identifiable {
    let sheetID: UUID
    let topic: Topic
    let breadcrumb: String
    let startDate: Date?
    let dueDate: Date?
    let calculatedProgress: Int?
    var id: UUID { topic.id }
    var task: TaskInfo { topic.task ?? TaskInfo() }
    var progress: Int { calculatedProgress ?? max(0, min(100, task.progress)) }
}

/// Project once per document revision, rather than walking every topic again
/// when the user selects a row, types a filter, or changes timeline scale.
@MainActor private final class BoardTaskProjection: ObservableObject {
    @Published private(set) var tasks: [BoardTask] = []
    private var sheetID: UUID?
    private var revision = -1
    private var taskIndices: [UUID: Int] = [:]

    init(sheet: Sheet, revision: Int) { refresh(sheet: sheet, revision: revision) }

    func calculatedProgress(for id: UUID) -> Int? {
        guard let index = taskIndices[id], tasks.indices.contains(index) else { return nil }
        return tasks[index].calculatedProgress
    }

    func refresh(sheet: Sheet, revision: Int) {
        guard sheetID != sheet.id || self.revision != revision else { return }
        sheetID = sheet.id
        self.revision = revision
        var nodes: [(topic: Topic, path: String, parent: Int?)] = []
        var pending: [(topic: Topic, path: String, parent: Int?)] =
            sheet.floating.reversed().map { ($0, "Floating", nil) }
        pending.append((sheet.root, "", nil))
        var seen = Set<UUID>()
        while let item = pending.popLast() {
            guard seen.insert(item.topic.id).inserted else { continue }
            let index = nodes.count
            nodes.append(item)
            let next = item.path.isEmpty ? item.topic.displayTitle : item.path + " / " + item.topic.displayTitle
            pending.append(contentsOf: item.topic.children.reversed().map { ($0, next, index) })
        }

        // Match Core's terminal-task weighting in one reverse pass. Computing
        // derivedTaskProgress separately for every row would revisit deep trees.
        var totals = [Int](repeating: 0, count: nodes.count)
        var counts = [Int](repeating: 0, count: nodes.count)
        var calculated = [Int?](repeating: nil, count: nodes.count)
        for index in nodes.indices.reversed() {
            if counts[index] > 0 {
                if nodes[index].topic.task != nil {
                    calculated[index] = totals[index] / counts[index]
                }
            } else if let task = nodes[index].topic.task {
                totals[index] = max(0, min(100, task.progress))
                counts[index] = 1
            }
            if let parent = nodes[index].parent {
                totals[parent] += totals[index]
                counts[parent] += counts[index]
            }
        }

        var result: [BoardTask] = []
        var indices: [UUID: Int] = [:]
        for (index, item) in nodes.enumerated() {
            guard let task = item.topic.task else { continue }
            indices[item.topic.id] = result.count
            result.append(BoardTask(sheetID: sheet.id, topic: item.topic, breadcrumb: item.path,
                                    startDate: BoardDates.date(task.start),
                                    dueDate: BoardDates.date(task.due),
                                    calculatedProgress: calculated[index]))
        }
        taskIndices = indices
        tasks = result
    }
}

private struct BoardEditingTarget: Identifiable {
    let sheetID: UUID
    let topicID: UUID
    var id: UUID { topicID }
}

private enum BoardScrollSpace: Hashable { case viewport }

private struct BoardTimelineLabel: Identifiable {
    let id: Int
    let title: String
    let x: CGFloat
    let width: CGFloat
}

@MainActor private struct BoardHoverHighlight: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(hovered ? MindMapTheme.hoverFill : Color.clear)
                    .animation(MindMapMotion.animation(MindMapMotion.hover,
                                                     reduceMotion: reduceMotion || snapshotRecorder != nil),
                               value: hovered)
            }
            .onHover { hovered = $0 && enabled }
    }
}

@MainActor private struct BoardSegments: View {
    let title: String
    let values: [String]
    @Binding var selection: String
    var geometryPrefix = "tasks.filter"
    var display: (String) -> String = { $0 }
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let selected = selection == value
                Button { selection = value } label: {
                    Text(display(value))
                        .font(MindMapTheme.Typography.control.weight(selected ? .medium : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, MindMapTheme.Spacing.sm)
                        .frame(maxWidth: .infinity, minHeight: MindMapTheme.Metrics.minimumHitTarget)
                        .foregroundStyle(selected ? MindMapTheme.primaryText : MindMapTheme.secondaryText)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                                    .fill(MindMapTheme.panel)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                                            .strokeBorder(MindMapTheme.border,
                                                          lineWidth: MindMapTheme.hairline(for: displayScale))
                                    }
                                    .matchedGeometryEffect(id: "selection", in: indicator)
                            }
                        }
                        .modifier(BoardHoverHighlight())
                        .contentShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                }
                .buttonStyle(MindMapPressStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(geometryPrefix + "." + value.lowercased())
                .snapshotGeometry(geometryPrefix + "." + value.lowercased())
            }
        }
        .padding(MindMapTheme.Spacing.xxs)
        .background(MindMapTheme.controlFill, in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.card, style: .continuous))
        .animation(MindMapMotion.animation(MindMapMotion.reflow,
                                         reduceMotion: reduceMotion || snapshotRecorder != nil),
                   value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

@MainActor private struct BoardProgressMeter: View {
    let progress: Double
    var tint: Color = MindMapTheme.controlAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh

    var body: some View {
        let bounded = max(0, min(100, progress))
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(MindMapTheme.controlFill)
                Capsule().fill(tint)
                    .frame(width: geometry.size.width * CGFloat(bounded / 100))
                    .animation(MindMapMotion.animation(MindMapMotion.panel,
                                                     reduceMotion: reduceMotion || snapshotRecorder != nil),
                               value: bounded)
            }
        }
        .frame(height: MindMapTheme.Spacing.xxs)
        .accessibilityLabel(zh ? "进度" : "Progress")
        .accessibilityValue("\(Int(bounded.rounded()))%")
    }
}

/// Only this overlay observes the horizontal offset; rows and their calendar
/// content do not publish scroll positions or rebuild the task projection.
@MainActor private struct BoardPinnedColumns<Content: View>: View {
    let width: CGFloat
    let background: Color
    let content: Content
    @Environment(\.displayScale) private var displayScale

    init(width: CGFloat, background: Color, @ViewBuilder content: () -> Content) {
        self.width = width
        self.background = background
        self.content = content()
    }

    var body: some View {
        GeometryReader { geometry in
            content
                .frame(width: width, height: geometry.size.height, alignment: .leading)
                .background(background)
                .overlay(alignment: .trailing) {
                    Rectangle().fill(MindMapTheme.separator).frame(width: MindMapTheme.hairline(for: displayScale))
                }
                .offset(x: max(0, -geometry.frame(in: .named(BoardScrollSpace.viewport)).minX))
                .zIndex(1)
        }
    }
}

/// A local, document-backed task timeline. The same task fields are editable
/// from a topic, the CLI, or this view; there is no second task database.
@MainActor public struct TaskBoardView: View {
    @ObservedObject private var store: MindStore
    @StateObject private var projection: BoardTaskProjection
    private var onReveal: () -> Void
    private let onClose: () -> Void
    private let searchRequest: Int

    public init(store: MindStore, onReveal: @escaping () -> Void = {}, searchRequest: Int = 0,
                onClose: (() -> Void)? = nil) {
        self.store = store
        self.onReveal = onReveal
        self.onClose = onClose ?? onReveal
        self.searchRequest = searchRequest
        _projection = StateObject(wrappedValue: BoardTaskProjection(sheet: store.sheet, revision: store.revision))
    }
    @State private var search=""
    @State private var filter="All"
    @State private var scale="Week"
    @State private var editing: BoardEditingTarget?
    @State private var sortByDue=false
    @State private var includeTodayInRange = false
    @State private var scrollToTodayToken = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @Environment(\.displayScale) private var displayScale

    private func localizedFilterLabel(_ value: String) -> String {
        guard zh else { return value }
        switch value {
        case "All": return "全部"
        case "Open": return "进行中"
        case "Done": return "已完成"
        case "Unscheduled": return "未排期"
        default: return value
        }
    }

    private func localizedScaleLabel(_ value: String) -> String {
        guard zh else { return value }
        switch value {
        case "Day": return "日"
        case "Week": return "周"
        case "Month": return "月"
        default: return value
        }
    }
    @FocusState private var searchFocused: Bool
    private var motionDisabled: Bool { reduceMotion || snapshotRecorder != nil }
    private var hasMarkedInput: Bool {
        WorkspaceInputCommit.activeTextEditor(store: store)?.hasMarkedText() == true
    }
    private var calendar: Calendar { BoardDates.calendar }
    private let labelWidth:CGFloat=232
    private let infoWidth:CGFloat=130
    private let rowHeight:CGFloat=44

    private func filtered(_ all:[BoardTask])->[BoardTask] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let values = all.filter { item in
            let task = item.task
            let matches = query.isEmpty || item.topic.displayTitle.localizedStandardContains(query)
                || item.breadcrumb.localizedStandardContains(query)
                || task.assignee.localizedStandardContains(query)
            return matches && (filter == "All" || filter == "Open" && item.progress < 100
                || filter == "Done" && item.progress >= 100
                || filter == "Unscheduled" && item.startDate == nil && item.dueDate == nil)
        }
        guard sortByDue else { return values }
        // Keep the document order for equal dates and unscheduled tasks.
        return values.enumerated().sorted { left, right in
            switch (left.element.dueDate, right.element.dueDate) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.offset < right.offset
            }
        }.map { $0.element }
    }
    private var pointsPerDay:CGFloat {scale=="Day" ? 32:scale=="Week" ? 14:5}
    private var today:Date {calendar.startOfDay(for:Date())}
    private func timelineRange(_ all:[BoardTask], minimumWidth: CGFloat)->(Date,Int) {
        var dates=all.flatMap{[$0.startDate,$0.dueDate].compactMap{$0}}
        if includeTodayInRange { dates.append(today) }
        let first=dates.min() ?? today
        let last=dates.max() ?? today
        // Avoid forcing a distant "today" into historical template schedules unless requested.
        let start=calendar.date(byAdding:.day,value:-7,to:first) ?? first
        let end=calendar.date(byAdding:.day,value:14,to:last) ?? last
        let count=calendar.dateComponents([.day],from:start,to:end).day ?? 28
        let visibleDays = Int(ceil(max(560, minimumWidth) / pointsPerDay))
        return (start,min(3650,max(28,max(count,visibleDays))))
    }
    private func width(_ range:(Date,Int))->CGFloat {max(560,CGFloat(range.1)*pointsPerDay)}
    private func day(_ i:Int,_ range:(Date,Int))->Date {calendar.date(byAdding:.day,value:i,to:range.0) ?? range.0}
    private func index(_ value:Date,_ range:(Date,Int))->Int {calendar.dateComponents([.day],from:range.0,to:value).day ?? 0}
    public var body: some View {
        let all = projection.tasks
        let tasks = filtered(all)
        let completed = all.filter { $0.progress >= 100 }.count
        VStack(spacing: 0) {
            header(all: all, completed: completed)
            DetailHairline()
            if all.isEmpty {
                emptyState
            } else {
                timeline(all: all, tasks: tasks)
                DetailHairline()
                footer
            }
        }
        .font(MindMapTheme.Typography.control)
        .foregroundStyle(MindMapTheme.primaryText)
        .tint(MindMapTheme.controlAccent)
        .accentColor(MindMapTheme.controlAccent)
        .background(MindMapTheme.canvas)
        .sheet(item: $editing) { target in
            if store.sheet.id == target.sheetID, let topic = store.sheet.find(target.topicID), topic.task != nil {
                TaskEditorView(store: store, projection: projection, sheetID: target.sheetID, topic: topic)
            }
        }
        .onAppear { refreshProjection() }
        .onChange(of: store.revision) { _, _ in refreshProjection() }
        .onChange(of: searchRequest) { _, _ in
            // Find stays in the visible task view. The workspace owns Escape
            // and respects native sheet / marked-text input before requesting it.
            guard editing == nil else { return }
            searchFocused = true
        }
        .onChange(of: store.sheet.id) { _, _ in
            editing = nil
            refreshProjection()
        }
    }

    private func header(all: [BoardTask], completed: Int) -> some View {
        HStack(spacing: MindMapTheme.Spacing.sm) {
            headerSummary(all: all, completed: completed)

            if !all.isEmpty {
                Rectangle()
                    .fill(MindMapTheme.separator)
                    .frame(width: MindMapTheme.hairline(for: displayScale), height: 16)
                    .accessibilityHidden(true)

                BoardSegments(title: zh ? "任务筛选" : "Task filter", values: ["All", "Open", "Done", "Unscheduled"], selection: $filter, display: localizedFilterLabel)
                    .frame(width: 244)

                searchField

                Spacer(minLength: MindMapTheme.Spacing.xs)

                Toggle(zh ? "截止日期" : "Due", isOn: $sortByDue)
                    .toggleStyle(.mindMapCheckbox)
                    .font(MindMapTheme.Typography.caption)
                    .help(zh ? "按截止日期排序" : "Sort tasks by due date")

                Button {
                    includeTodayInRange = true
                    scrollToTodayToken += 1
                } label: {
                    HStack(spacing: 4) {
                        MindMapIcon(.today, size: 13)
                        Text(zh ? "今天" : "Today")
                            .font(MindMapTheme.Typography.caption.weight(.medium))
                    }
                    .foregroundStyle(MindMapTheme.selection)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(MindMapTheme.selectionSurface,
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                }
                .buttonStyle(MindMapPressStyle())
                .help(zh ? "跳转到时间线上的今天" : "Jump to today on the timeline")
                .accessibilityLabel(zh ? "跳转到今天" : "Jump to Today")
                .accessibilityIdentifier("tasks.today")
                .snapshotGeometry("tasks.today")

                BoardSegments(title: zh ? "时间轴刻度" : "Timeline scale", values: ["Day", "Week", "Month"],
                              selection: $scale, geometryPrefix: "tasks.scale", display: localizedScaleLabel)
                    .frame(width: 174)
            } else {
                Spacer(minLength: MindMapTheme.Spacing.sm)
            }

            trackButton
        }
        .padding(.horizontal, MindMapTheme.Spacing.md)
        .padding(.vertical, 6)
        .background(MindMapTheme.chrome)
    }

    private func headerSummary(all: [BoardTask], completed: Int) -> some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            Button(action: onClose) {
                MindMapIcon(.arrowLeft, size: 14)
                    .frame(width: 26, height: 26)
                    .modifier(BoardHoverHighlight())
                    .contentShape(Rectangle())
            }
            .buttonStyle(NativeActionButtonStyle(identifier: "tasks.back", title: "Back to Mind Map", kind: .plain))
            .help(zh ? "返回思维导图 (Esc)" : "Back to mind map (Esc)")
            .accessibilityLabel(zh ? "返回思维导图" : "Back to mind map")
            .accessibilityIdentifier("tasks.back")
            .snapshotGeometry("tasks.back")

            Text(zh ? "\(all.count) 项任务" : (all.count == 1 ? "1 task" : "\(all.count) tasks"))
                .font(MindMapTheme.Typography.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(MindMapTheme.primaryText)
                .fixedSize()
            if !all.isEmpty {
                Text(zh ? "· 已完成 \(completed)" : "· \(completed) done")
                    .font(MindMapTheme.Typography.caption.monospacedDigit())
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .fixedSize()
                BoardProgressMeter(progress: Double(completed) / Double(all.count) * 100)
                    .frame(width: 40)
            }
        }
    }

    private var trackButton: some View {
        Button(action: trackSelected) {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.plus, size: MindMapTheme.Metrics.opticalIcon)
                Text(zh ? "追踪主题" : "Track topic").fixedSize()
            }
        }
        .buttonStyle(DetailActionStyle())
        .disabled(store.selectedTopic?.task != nil || store.selectedTopic == nil)
    }

    private var searchField: some View {
        HStack(spacing: MindMapTheme.Spacing.xs) {
            MindMapIcon(.search, size: MindMapTheme.Metrics.opticalIcon)
                .foregroundStyle(MindMapTheme.secondaryText)
            TextField(zh ? "搜索任务…" : "Search tasks", text: $search)
                .textFieldStyle(.plain)
                .font(MindMapTheme.Typography.control)
                .focused($searchFocused)
                .onSubmit { selectSearchResult() }
                .onExitCommand {
                    guard !hasMarkedInput else { return }
                    // Let native composition cancel first. Once search releases
                    // focus, the next Escape reaches the workspace's mode exit.
                    search = ""
                    searchFocused = false
                }
                .accessibilityLabel(zh ? "搜索任务" : "Search tasks")
                .accessibilityIdentifier("tasks.search.field")
            Button {
                guard !hasMarkedInput else { return }
                search = ""
                searchFocused = true
            } label: {
                MindMapIcon(.close, size: MindMapTheme.Metrics.opticalIcon)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                           height: MindMapTheme.Metrics.minimumHitTarget)
                    .modifier(BoardHoverHighlight())
            }
            .buttonStyle(MindMapPressStyle())
            .opacity(search.isEmpty ? 0 : 1)
            .disabled(search.isEmpty)
            .accessibilityHidden(search.isEmpty)
            .accessibilityLabel(zh ? "清空任务搜索" : "Clear task search")
            .accessibilityIdentifier("tasks.search.clear")
            .snapshotGeometry("tasks.search.clear")
        }
        // Keep the editor's width stable while typing, including marked text.
        .padding(.leading, MindMapTheme.Spacing.sm)
        .frame(minWidth: 120, idealWidth: 160, maxWidth: 180,
               minHeight: MindMapTheme.Metrics.minimumHitTarget)
        .background(MindMapTheme.controlFill,
                    in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                .strokeBorder(searchFocused ? MindMapTheme.controlAccent : MindMapTheme.border,
                              lineWidth: searchFocused ? MindMapTheme.Stroke.border : MindMapTheme.hairline(for: displayScale))
                .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: searchFocused)
                .allowsHitTesting(false)
        }
        .snapshotGeometry("tasks.search")
    }

    private func selectSearchResult() {
        guard !hasMarkedInput else { return }
        let visible = filtered(projection.tasks)
        guard let first = visible.first else { return }
        let target = visible.first(where: { store.selection.contains($0.id) }) ?? first
        guard taskIsCurrent(target) else { return }
        store.select(target.id)
        searchFocused = false
    }

    private var emptyState: some View {
        VStack(spacing: MindMapTheme.Spacing.lg) {
            MindMapIcon(.calendarAdd, size: 28)
                .foregroundStyle(MindMapTheme.secondaryText)
                .frame(width: 56, height: 56)
                .background(MindMapTheme.controlFill,
                            in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.preview, style: .continuous))
            VStack(spacing: MindMapTheme.Spacing.sm) {
                Text(zh ? "当前画布暂无任务" : "No tasks in this sheet")
                    .font(MindMapTheme.Typography.heading)
                Text(zh ? "追踪主题即可为其设置负责人、起止日期和进度。\n排期将与思维导图保持实时联动。" : "Track a topic to give it an owner, dates and progress.\nYour schedule stays connected to the mind map.")
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(MindMapTheme.Spacing.xxs)
            }
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Button(zh ? "追踪所选主题" : "Track selected topic", action: trackSelected)
                    .buttonStyle(DetailActionStyle(prominent: true))
                    .disabled(store.selectedTopic == nil)
                Button(zh ? "返回思维导图" : "Back to mind map", action: onClose)
                    .buttonStyle(DetailActionStyle())
            }
        }
        .padding(MindMapTheme.Spacing.xxxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func timeline(all: [BoardTask], tasks: [BoardTask]) -> some View {
        GeometryReader { viewport in
            let fixedWidth = labelWidth + infoWidth
            let range = timelineRange(all, minimumWidth: viewport.size.width - fixedWidth)
            let boundaries = ticks(range)
            let labels = timelineLabels(range, boundaries: boundaries)
            let weekends: [Int] = scale == "Month" ? [] : (0..<range.1).filter {
                calendar.isDateInWeekend(day($0, range))
            }
            let contentWidth = fixedWidth + width(range)
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 0) {
                            Color.clear.frame(width: fixedWidth)
                            timelineHeader(range, labels: labels)
                        }
                        .frame(width: contentWidth, height: 44)
                        .background(MindMapTheme.chrome)
                        .overlay {
                            BoardPinnedColumns(width: fixedWidth, background: MindMapTheme.chrome) {
                                HStack(spacing: 0) {
                                    Text(zh ? "主题 / 分支" : "Topic / branch")
                                        .frame(width: labelWidth - 16, alignment: .leading)
                                        .padding(.horizontal, MindMapTheme.Spacing.sm)
                                    Text(zh ? "负责人 · 进度" : "Owner · Progress")
                                        .frame(width: infoWidth, alignment: .leading)
                                }
                                .font(MindMapTheme.Typography.section)
                                .foregroundStyle(MindMapTheme.secondaryText)
                            }
                            .frame(width: contentWidth, height: 44)
                        }
                        DetailHairline()
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(tasks) { item in
                                VStack(spacing: 0) {
                                    taskRow(item, range: range, boundaries: boundaries, weekends: weekends)
                                    DetailHairline()
                                }
                                .transition(motionDisabled ? .identity : .opacity)
                            }
                        }
                        // Reflow only membership/order changes, not each progress tick.
                        .animation(MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: motionDisabled),
                                   value: tasks.map(\.id))
                    }
                    .frame(width: contentWidth)
                    .frame(minHeight: viewport.size.height, alignment: .topLeading)
                }
                .defaultScrollAnchor(.topLeading)
                .coordinateSpace(name: BoardScrollSpace.viewport)
                .onChange(of: scrollToTodayToken) { _, _ in
                    withAnimation(MindMapMotion.animation(MindMapMotion.camera, reduceMotion: motionDisabled)) {
                        proxy.scrollTo("tasks.today.anchor", anchor: .center)
                    }
                }
            }
            .overlay(alignment: .top) {
                if tasks.isEmpty {
                    filteredEmptyState
                        .frame(width: viewport.size.width)
                        .padding(.top, 44)
                }
            }
            .snapshotGeometry("tasks.list")
        }
    }

    private var filteredEmptyState: some View {
        VStack(spacing: MindMapTheme.Spacing.sm) {
            MindMapIcon(.search)
                .foregroundStyle(MindMapTheme.secondaryText)
            Text(zh ? "未找到匹配的任务" : "No matching tasks").font(MindMapTheme.Typography.heading)
            Text(zh ? "请尝试其他关键词或筛选条件。" : "Try another keyword or filter.")
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(MindMapTheme.secondaryText)
            Button(zh ? "清除筛选" : "Clear filters") {
                guard !hasMarkedInput else { return }
                search = ""
                filter = "All"
            }
            .buttonStyle(DetailActionStyle())
        }
        .padding(MindMapTheme.Spacing.xxxl)
    }

    private var footer: some View {
        HStack(spacing: MindMapTheme.Spacing.md) {
            Text(zh ? "双击任务即可编辑；拖拽排期条可移动时间，拖拽两端可调整时长。" : "Double-click a task to edit. Drag a scheduled bar to move, or drag its edges to resize.")
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(MindMapTheme.secondaryText)
            Spacer()
            Button(zh ? "在导图中显示" : "Show selected topic", action: onReveal)
                .buttonStyle(DetailActionStyle())
                .disabled(store.selectedID == nil)
        }
        .padding(.horizontal, MindMapTheme.Spacing.lg)
        .padding(.vertical, MindMapTheme.Spacing.sm)
        .background(MindMapTheme.panel)
    }

    // Month and week dividers align to real calendar boundaries rather than
    // arbitrary 28-day intervals, so dates remain exact across leap years.
    private func ticks(_ range:(Date,Int))->[Int] {
        if scale=="Day" { return Array(0..<range.1) }
        return (0..<range.1).filter { i in
            if i==0 { return true }
            let d=day(i,range)
            return scale=="Week" ? calendar.component(.weekday,from:d)==calendar.firstWeekday
                : calendar.component(.day,from:d)==1
        }
    }
    private func timelineLabels(_ range:(Date,Int),boundaries:[Int])->[BoardTimelineLabel] {
        let font = NSFont.systemFont(ofSize:11)
        return boundaries.enumerated().compactMap { offset, index in
            let value = day(index,range)
            let end = offset + 1 < boundaries.count ? boundaries[offset + 1] : range.1
            let available = CGFloat(end - index) * pointsPerDay - 8
            let label = scale == "Month" ? value.formatted(.dateTime.month(.abbreviated).year())
                : scale == "Day" ? value.formatted(.dateTime.day())
                : value.formatted(.dateTime.month(.abbreviated).day())
            let required = (label as NSString).size(withAttributes:[.font:font]).width
            // Short first/last calendar segments still get grid lines, but no
            // one-letter date fragments or labels overlapping the next segment.
            guard available >= ceil(required) + 1 else { return nil }
            return BoardTimelineLabel(id:index,title:label,x:CGFloat(index)*pointsPerDay+4,width:available)
        }
    }
    private func timelineHeader(_ range: (Date, Int), labels: [BoardTimelineLabel]) -> some View {
        let current = index(today, range)
        let clampedToday = max(0, min(range.1, current))
        return ZStack(alignment: .topLeading) {
            MindMapTheme.chrome
            // Layout-positioned anchor so ScrollViewReader.scrollTo("tasks.today.anchor") centers on Today.
            HStack(spacing: 0) {
                Color.clear.frame(width: max(0, CGFloat(clampedToday) * pointsPerDay), height: 1)
                Color.clear.frame(width: 2, height: 1).id("tasks.today.anchor")
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            ForEach(labels) { label in
                Text(label.title)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: label.width, alignment: .leading)
                    .offset(x: label.x, y: 14)
            }
            if (0..<range.1).contains(current) {
                let x = CGFloat(current) * pointsPerDay
                VStack(spacing: 0) {
                    Circle()
                        .fill(MindMapTheme.selection)
                        .frame(width: 6, height: 6)
                    Rectangle()
                        .fill(MindMapTheme.selection)
                        .frame(width: 1.5, height: 12)
                }
                .offset(x: x - 3, y: 44 - 18)
                .accessibilityHidden(true)
            }
        }
        .frame(width: width(range), height: 44)
        .clipped()
    }

    private func formattedDateRange(_ item: BoardTask) -> String? {
        let fmt: (Date) -> String = { $0.formatted(.dateTime.month(.abbreviated).day()) }
        switch (item.startDate, item.dueDate) {
        case let (s?, d?):
            return calendar.isDate(s, inSameDayAs: d) ? fmt(s) : "\(fmt(s)) – \(fmt(d))"
        case let (s?, nil):
            return "From \(fmt(s))"
        case let (nil, d?):
            return "Due \(fmt(d))"
        case (nil, nil):
            return nil
        }
    }

    private func taskColumns(_ item: BoardTask, selected: Bool) -> some View {
        let dateRange = formattedDateRange(item)
        return HStack(spacing: 0) {
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Button {
                    guard taskIsCurrent(item) else { return }
                    toggleCompletion(item.id)
                } label: {
                    BoardTaskProgressIcon(progress: item.progress)
                        .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                               height: MindMapTheme.Metrics.minimumHitTarget)
                        .modifier(BoardHoverHighlight())
                }
                .buttonStyle(MindMapPressStyle())
                .help(item.calculatedProgress != nil
                      ? (item.progress >= 100
                         ? (zh ? "将全部子任务标记为未完成" : "Mark all subtasks incomplete")
                         : (zh ? "将全部子任务标记为已完成" : "Complete all subtasks"))
                      : (item.progress >= 100
                         ? (zh ? "标记为未完成" : "Mark incomplete")
                         : (zh ? "标记为已完成" : "Mark complete")))
                .accessibilityLabel(item.progress >= 100 ? (zh ? "将任务标记为未完成" : "Mark task incomplete") : (zh ? "完成任务" : "Complete task"))
                .accessibilityIdentifier("tasks.complete." + item.id.uuidString)
                .snapshotGeometry("tasks.complete." + item.id.uuidString)
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(item.topic.displayTitle)
                        .font(MindMapTheme.Typography.control)
                        .foregroundStyle(MindMapTheme.primaryText)
                        .lineLimit(1)
                        .help(item.topic.displayTitle)
                    HStack(spacing: 4) {
                        Text(item.breadcrumb.isEmpty ? "Central topic" : item.breadcrumb)
                            .lineLimit(1)
                        if let dateRange {
                            Text("·")
                            Text(dateRange)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(width: labelWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                Text(item.task.assignee.isEmpty ? "Unassigned" : item.task.assignee)
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(item.task.assignee.isEmpty ? MindMapTheme.secondaryText : MindMapTheme.primaryText)
                    .lineLimit(1)
                HStack(spacing: MindMapTheme.Spacing.xs) {
                    BoardProgressMeter(progress: Double(item.progress),
                                       tint: item.progress >= 100 ? MindMapTheme.secondaryText : MindMapTheme.controlAccent)
                        .frame(width: 60)
                    Text("\(item.progress)%")
                        .font(MindMapTheme.Typography.caption)
                        .monospacedDigit()
                        .foregroundStyle(MindMapTheme.secondaryText)
                    if item.calculatedProgress != nil {
                        MindMapIcon(.equation, size: 14)
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .help(zh ? "进度由子任务自动汇总计算。" : "Progress is calculated from subtasks.")
                            .accessibilityHidden(false)
                            .accessibilityLabel(zh ? "由子任务汇总计算" : "Calculated from subtasks")
                    }
                }
            }
            .frame(width: infoWidth, alignment: .leading)
        }
        .frame(width: labelWidth + infoWidth, height: rowHeight)
        .background {
            Rectangle()
                .fill(selected ? MindMapTheme.controlSelectionFill : Color.clear)
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: selected)
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(selected ? MindMapTheme.controlAccent : Color.clear)
                .frame(width: MindMapTheme.Stroke.selection)
                .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: selected)
                .allowsHitTesting(false)
        }
    }

    private func scheduleAction(_ title: String, for item: BoardTask) -> some View {
        Button {
            guard taskIsCurrent(item) else { return }
            editTask(item.id)
        } label: {
            HStack(spacing: MindMapTheme.Spacing.xs) {
                MindMapIcon(.calendarAdd, size: MindMapTheme.Metrics.opticalIcon)
                Text(title).font(MindMapTheme.Typography.caption)
            }
            .foregroundStyle(MindMapTheme.secondaryText)
            .padding(.horizontal, MindMapTheme.Spacing.sm)
            .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
            .modifier(BoardHoverHighlight())
        }
        .buttonStyle(MindMapPressStyle())
    }

    private func taskRow(_ item:BoardTask,range:(Date,Int),boundaries:[Int],weekends:[Int])->some View {
        let chosen=store.selection.contains(item.id)
        let contentWidth=labelWidth+infoWidth+width(range)
        return HStack(spacing:0) {
            Color.clear.frame(width:labelWidth+infoWidth)
            ZStack(alignment:.leading) {
                Canvas {ctx,size in
                    if scale=="Day" || scale=="Week" {
                        for i in weekends {
                            let rect=CGRect(x:CGFloat(i)*pointsPerDay,y:0,width:pointsPerDay,height:size.height)
                            ctx.fill(Path(rect),with:.color(MindMapTheme.controlFill))
                        }
                    }
                    var path=Path()
                    for i in boundaries {
                        let x=CGFloat(i)*pointsPerDay
                        path.move(to:.init(x:x,y:0));path.addLine(to:.init(x:x,y:size.height))
                    }
                    ctx.stroke(path,with:.color(MindMapTheme.separator),lineWidth:MindMapTheme.hairline(for:displayScale))
                    let now=index(today,range)
                    if (0...range.1).contains(now) {
                        var current=Path();current.move(to:.init(x:CGFloat(now)*pointsPerDay,y:0));current.addLine(to:.init(x:CGFloat(now)*pointsPerDay,y:size.height))
                        ctx.stroke(current,with:.color(MindMapTheme.selection.opacity(0.85)),lineWidth:1.5)
                    }
                }
                if let start = item.startDate ?? item.dueDate, let end = item.dueDate ?? item.startDate {
                    let first = index(min(start, end), range)
                    let last = index(max(start, end), range) + 1
                    if first >= range.1 || last <= 0 {
                        scheduleAction("Outside timeline…", for: item)
                            .padding(.leading, MindMapTheme.Spacing.sm)
                            .help(zh ? "此任务超出当前显示的十年时间范围，请编辑其日期。" : "This task is outside the displayed ten-year range. Edit its dates.")
                    } else {
                        let left = max(0, first)
                        let right = min(range.1, last)
                        ScheduleBar(title: item.topic.displayTitle,
                                    dateSummary: formattedDateRange(item),
                                    progress: item.progress,
                                    width: CGFloat(right - left) * pointsPerDay - 2,
                                    leading: CGFloat(left) * pointsPerDay + 1,
                                    dayWidth: pointsPerDay, done: item.progress >= 100,
                                    schedule: BoardScheduleDates(start: item.task.start, due: item.task.due),
                                    onMove: { delta in
                                        guard taskIsCurrent(item), let current = store.sheet.find(item.id)?.task else { return false }
                                        guard current.start == item.task.start, current.due == item.task.due else {
                                            refreshProjection()
                                            return false
                                        }
                                        return shift(item.id, by: delta)
                                    },
                                    onResizeStart: { delta in
                                        guard taskIsCurrent(item), let current = store.sheet.find(item.id)?.task else { return false }
                                        guard current.start == item.task.start, current.due == item.task.due else {
                                            refreshProjection()
                                            return false
                                        }
                                        return resize(item.id, startDelta: delta, dueDelta: 0)
                                    },
                                    onResizeDue: { delta in
                                        guard taskIsCurrent(item), let current = store.sheet.find(item.id)?.task else { return false }
                                        guard current.start == item.task.start, current.due == item.task.due else {
                                            refreshProjection()
                                            return false
                                        }
                                        return resize(item.id, startDelta: 0, dueDelta: delta)
                                    })
                    }
                } else {
                    scheduleAction("Set dates…", for: item)
                        .padding(.leading, MindMapTheme.Spacing.sm)
                }
            }
            .coordinateSpace(name: "ganttTimeline")
            .frame(width: width(range), height: rowHeight)
            .clipped()
        }.frame(width:contentWidth,height:rowHeight)
            .background {
                Rectangle()
                    .fill(chosen ? MindMapTheme.controlSelectionFill : Color.clear)
                    .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: chosen)
            }
            .overlay {
                BoardPinnedColumns(width:labelWidth+infoWidth,background:MindMapTheme.panel) {
                    taskColumns(item,selected:chosen)
                }.frame(width:contentWidth,height:rowHeight)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard taskIsCurrent(item) else { return }
                editTask(item.id)
            }
            .onTapGesture {
                guard taskIsCurrent(item) else { return }
                store.select(item.id)
            }
            .contextMenu {
                Button(zh ? "编辑任务…" : "Edit Task…") {
                    guard taskIsCurrent(item) else { return }
                    editTask(item.id)
                }
                Button(zh ? "在导图中定位" : "Reveal in Map") {
                    guard taskIsCurrent(item) else { return }
                    store.select(item.id)
                    onReveal()
                }
                Button(zh ? "移除任务" : "Remove Task", role: .destructive) {
                    guard taskIsCurrent(item) else { return }
                    store.modifyTopic(item.id) { $0.task = nil }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(item.topic.displayTitle)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("tasks.row." + item.id.uuidString)
            .accessibilityAction(named: Text(zh ? "编辑任务" : "Edit task")) {
                guard taskIsCurrent(item) else { return }
                editTask(item.id)
            }
            .accessibilityAction(named: Text("Reveal in mind map")) {
                guard taskIsCurrent(item) else { return }
                store.select(item.id)
                onReveal()
            }
            .snapshotGeometry("tasks.row." + item.id.uuidString)
    }

    private func taskIsCurrent(_ item: BoardTask) -> Bool {
        // Retiring rows retain presentation values, never authority over a new sheet.
        store.sheet.id == item.sheetID && store.sheet.find(item.id)?.task != nil
    }

    private func refreshProjection() {
        projection.refresh(sheet: store.sheet, revision: store.revision)
        if let target = editing,
           target.sheetID != store.sheet.id || store.sheet.find(target.topicID)?.task == nil {
            editing = nil
        }
    }
    private func editTask(_ id: UUID) {
        guard store.sheet.find(id)?.task != nil else { return }
        store.select(id)
        editing = BoardEditingTarget(sheetID: store.sheet.id, topicID: id)
    }

    private func toggleCompletion(_ id: UUID) {
        guard let topic = store.sheet.find(id), let task = topic.task else { return }
        let progress = topic.derivedTaskProgress ?? max(0, min(100, task.progress))
        // A checkbox is a native button and may consume its enclosing row tap.
        // Make the clicked task the explicit target for Reveal and later actions.
        store.select(id)
        store.setTaskProgress(progress >= 100 ? 0 : 100, for: id)
    }
    private func trackSelected(){
        guard let id=store.selectedID, store.sheet.find(id) != nil else{return}
        store.modifyTopic(id){if $0.task==nil{$0.task=TaskInfo()}}
        editTask(id)
    }
    private func shift(_ id: UUID, by delta: Int) -> Bool {
        guard delta != 0, let previous = store.sheet.find(id)?.task else { return false }
        let originalSheetID = store.sheet.id
        var shifted = previous
        if let start = BoardDates.date(previous.start) {
            guard let next = calendar.date(byAdding: .day, value: delta, to: start) else { return false }
            let encoded = BoardDates.string(next)
            guard BoardDates.date(encoded) == calendar.startOfDay(for: next) else { return false }
            shifted.start = encoded
        }
        if let due = BoardDates.date(previous.due) {
            guard let next = calendar.date(byAdding: .day, value: delta, to: due) else { return false }
            let encoded = BoardDates.string(next)
            guard BoardDates.date(encoded) == calendar.startOfDay(for: next) else { return false }
            shifted.due = encoded
        }
        guard shifted.start != previous.start || shifted.due != previous.due else { return false }
        store.select(id)
        store.modifyTopic(id) { topic in
            guard var task = topic.task else { return }
            task.start = shifted.start
            task.due = shifted.due
            topic.task = task
        }
        // Publish the new dates in the release turn, not a later revision observer.
        refreshProjection()
        guard store.sheet.id == originalSheetID, let saved = store.sheet.find(id)?.task else { return false }
        return saved.start != previous.start || saved.due != previous.due
    }

    private func resize(_ id: UUID, startDelta: Int, dueDelta: Int) -> Bool {
        guard (startDelta != 0 || dueDelta != 0),
              let previous = store.sheet.find(id)?.task else { return false }
        let existingStart = BoardDates.date(previous.start)
        let existingDue = BoardDates.date(previous.due)
        guard let baseStart = existingStart ?? existingDue,
              let baseDue = existingDue ?? existingStart else { return false }
        let orderedStart = min(baseStart, baseDue)
        let orderedDue = max(baseStart, baseDue)
        let originalSheetID = store.sheet.id

        var nextStart = orderedStart
        var nextDue = orderedDue
        if startDelta != 0 {
            guard let candidate = calendar.date(byAdding: .day, value: startDelta, to: orderedStart) else { return false }
            nextStart = min(candidate, orderedDue)
        }
        if dueDelta != 0 {
            guard let candidate = calendar.date(byAdding: .day, value: dueDelta, to: orderedDue) else { return false }
            nextDue = max(candidate, orderedStart)
        }

        let startEncoded = BoardDates.string(nextStart)
        let dueEncoded = BoardDates.string(nextDue)
        guard BoardDates.date(startEncoded) == calendar.startOfDay(for: nextStart),
              BoardDates.date(dueEncoded) == calendar.startOfDay(for: nextDue) else { return false }

        let finalStart = (startDelta != 0 || existingStart != nil) ? startEncoded : previous.start
        let finalDue = (dueDelta != 0 || existingDue != nil) ? dueEncoded : previous.due
        guard finalStart != previous.start || finalDue != previous.due else { return false }

        store.select(id)
        store.modifyTopic(id) { topic in
            guard var task = topic.task else { return }
            task.start = finalStart
            task.due = finalDue
            topic.task = task
        }
        refreshProjection()
        guard store.sheet.id == originalSheetID, let saved = store.sheet.find(id)?.task else { return false }
        return saved.start != previous.start || saved.due != previous.due
    }
}

private struct BoardScheduleDates: Equatable {
    let start: String?
    let due: String?
}

@MainActor private struct BoardTaskProgressIcon: View {
    let progress: Int

    var body: some View {
        let clamped = max(0, min(100, progress))
        ZStack {
            if clamped >= 100 {
                Circle()
                    .fill(Color(red: 0.16, green: 0.67, blue: 0.42))
                MindMapIcon(.check, size: 10)
                    .foregroundStyle(Color.white)
            } else {
                Circle()
                    .strokeBorder(
                        clamped > 0 ? MindMapTheme.controlAccent.opacity(0.32) : MindMapTheme.border,
                        lineWidth: 1.6
                    )
                if clamped > 0 {
                    Circle()
                        .trim(from: 0, to: CGFloat(clamped) / 100)
                        .stroke(
                            MindMapTheme.controlAccent,
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .padding(1)
                }
            }
        }
        .frame(width: 17, height: 17)
        .accessibilityHidden(true)
    }
}

@MainActor private struct ScheduleBar: View {
    let title: String
    let dateSummary: String?
    let progress: Int
    let width: CGFloat
    let leading: CGFloat
    let dayWidth: CGFloat
    let done: Bool
    let schedule: BoardScheduleDates
    let onMove: (Int) -> Bool
    let onResizeStart: (Int) -> Bool
    let onResizeDue: (Int) -> Bool

    @GestureState private var drag: CGFloat = 0
    @GestureState private var leftResizeDrag: CGFloat = 0
    @GestureState private var rightResizeDrag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    @State private var hovered = false
    @State private var hoveredHandle: ResizeEdge?
    @State private var pendingTransform: PendingTransform?

    private enum ResizeEdge { case leading, trailing }

    private struct PendingTransform {
        let source: BoardScheduleDates
        let absoluteLeading: CGFloat
        let width: CGFloat
    }

    private var minBarWidth: CGFloat { max(8, dayWidth - 2) }

    var body: some View {
        let color = done ? MindMapTheme.secondaryText : MindMapTheme.selection
        let baseLength = max(8, width)
        let motionDisabled = reduceMotion || snapshotRecorder != nil
        let releaseMotion = MindMapMotion.animation(MindMapMotion.reflow, reduceMotion: motionDisabled)
        let isDragging = drag != 0 || leftResizeDrag != 0 || rightResizeDrag != 0

        let clampedLeftDelta = min(leftResizeDrag, baseLength - minBarWidth)
        let liveWidth: CGFloat = {
            if let pendingTransform { return pendingTransform.width }
            if leftResizeDrag != 0 { return max(minBarWidth, baseLength - clampedLeftDelta) }
            if rightResizeDrag != 0 { return max(minBarWidth, baseLength + rightResizeDrag) }
            return baseLength
        }()
        let liveLeading: CGFloat = {
            if let pendingTransform { return pendingTransform.absoluteLeading }
            if leftResizeDrag != 0 { return leading + clampedLeftDelta }
            return leading + drag
        }()
        let canShowHandles = liveWidth >= 20
        let handlesEmphasized = hovered || hoveredHandle != nil || leftResizeDrag != 0 || rightResizeDrag != 0
        let showsInsideLabel = liveWidth > 80

        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(color.opacity(0.10))
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .fill(color.opacity(done ? 0.16 : 0.26))
                    .frame(width: liveWidth * CGFloat(max(0, min(100, progress))) / 100)
                    .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: motionDisabled), value: progress)
                if showsInsideLabel {
                    HStack(spacing: MindMapTheme.Spacing.xxs) {
                        if done {
                            BoardTaskProgressIcon(progress: 100)
                                .scaleEffect(0.8)
                        }
                        Text(title)
                            .font(MindMapTheme.Typography.toolbar)
                            .foregroundStyle(MindMapTheme.primaryText)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, MindMapTheme.Spacing.sm)
                }
            }
            .frame(width: liveWidth, height: 24)
            .clipShape(RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous)
                    .strokeBorder(color.opacity(hovered || isDragging ? 0.65 : 0.30), lineWidth: MindMapTheme.Stroke.border)
                    .animation(MindMapMotion.animation(MindMapMotion.hover, reduceMotion: motionDisabled), value: hovered)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                resizeHandle(edge: .leading, color: color, canShow: canShowHandles,
                             emphasized: handlesEmphasized,
                             baseLength: baseLength, releaseMotion: releaseMotion)
            }
            .overlay(alignment: .trailing) {
                resizeHandle(edge: .trailing, color: color, canShow: canShowHandles,
                             emphasized: handlesEmphasized,
                             baseLength: baseLength, releaseMotion: releaseMotion)
            }
            .padding(.vertical, MindMapTheme.Spacing.xxs)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("ganttTimeline"))
                .updating($drag) { value, state, transaction in
                    transaction.animation = nil
                    state = value.translation.width
                }
                .onEnded { value in
                    guard let delta = dayDelta(for: value.translation.width) else { return }
                    pendingTransform = PendingTransform(
                        source: schedule,
                        absoluteLeading: leading + value.translation.width,
                        width: baseLength
                    )
                    if !onMove(delta) {
                        withAnimation(releaseMotion) { pendingTransform = nil }
                    }
                })
            .onHover { hovered = $0 }

            if !showsInsideLabel {
                HStack(spacing: 5) {
                    Text(title)
                        .font(MindMapTheme.Typography.caption.weight(.medium))
                        .foregroundStyle(MindMapTheme.primaryText)
                        .lineLimit(1)
                    if let dateSummary {
                        Text(dateSummary)
                            .font(MindMapTheme.Typography.caption.monospacedDigit())
                            .foregroundStyle(MindMapTheme.secondaryText)
                            .lineLimit(1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .allowsHitTesting(false)
            }
        }
        // Hold the released timeline position while the model publishes its dates.
        .offset(x: liveLeading)
        .animation(isDragging ? nil : releaseMotion, value: drag)
        .animation(isDragging ? nil : releaseMotion, value: leftResizeDrag)
        .animation(isDragging ? nil : releaseMotion, value: rightResizeDrag)
        .onChange(of: schedule) { _, current in
            guard let pendingTransform, current != pendingTransform.source else { return }
            withAnimation(releaseMotion) { self.pendingTransform = nil }
        }
        .help("Drag to reschedule, or drag left/right edges to resize")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(max(0, min(100, progress)))% complete")
        .accessibilityHint("Drag to move the scheduled dates, or drag the edges to adjust duration.")
    }

    private func dayDelta(for translation: CGFloat) -> Int? {
        guard translation.isFinite, dayWidth.isFinite, dayWidth > 0 else { return nil }
        let days = (translation / dayWidth).rounded()
        guard days.isFinite, days >= CGFloat(Int.min), days < CGFloat(Int.max) else { return nil }
        let delta = Int(days)
        return delta == 0 ? nil : delta
    }

    @ViewBuilder
    private func resizeHandle(edge: ResizeEdge, color: Color, canShow: Bool,
                              emphasized: Bool, baseLength: CGFloat, releaseMotion: Animation?) -> some View {
        let isLeading = edge == .leading
        let active = hoveredHandle == edge
        let gripOpacity: Double = !canShow ? 0 : (active ? 0.98 : (emphasized ? 0.80 : 0.42))
        ZStack {
            Capsule()
                .fill(color.opacity(gripOpacity))
                .frame(width: 2.5, height: 10)
        }
        .frame(width: 9, height: 24)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredHandle = edge
                NSCursor.resizeLeftRight.push()
            } else if hoveredHandle == edge {
                hoveredHandle = nil
                NSCursor.pop()
            }
        }
        .onDisappear {
            if hoveredHandle == edge {
                hoveredHandle = nil
                NSCursor.pop()
            }
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("ganttTimeline"))
                .updating(isLeading ? $leftResizeDrag : $rightResizeDrag) { value, state, transaction in
                    transaction.animation = nil
                    state = value.translation.width
                }
                .onEnded { value in
                    guard let delta = dayDelta(for: value.translation.width) else { return }
                    let clampedLeft = min(value.translation.width, baseLength - minBarWidth)
                    let targetLeading = isLeading ? leading + clampedLeft : leading
                    let targetWidth = isLeading
                        ? max(minBarWidth, baseLength - clampedLeft)
                        : max(minBarWidth, baseLength + value.translation.width)
                    pendingTransform = PendingTransform(
                        source: schedule,
                        absoluteLeading: targetLeading,
                        width: targetWidth
                    )
                    let committed = isLeading ? onResizeStart(delta) : onResizeDue(delta)
                    if !committed {
                        withAnimation(releaseMotion) { pendingTransform = nil }
                    }
                }
        )
    }
}

@MainActor private struct TaskEditorView: View {
    @ObservedObject var store: MindStore
    @ObservedObject private var projection: BoardTaskProjection
    @StateObject private var hostWindow = DetailHostWindowReference()
    @State private var applying = false
    let sheetID: UUID
    let topic: Topic
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.snapshotGeometryRecorder) private var snapshotRecorder
    @Environment(\.mindMapLocalizedChinese) private var zh
    private var motionDisabled: Bool { reduceMotion || snapshotRecorder != nil }
    @State private var initialTask: TaskInfo
    @State private var assignee: String
    @State private var progress: Double
    @State private var progressChanged = false
    @State private var hasStart: Bool
    @State private var hasDue: Bool
    @State private var start: Date
    @State private var due: Date
    @State private var startChanged = false
    @State private var dueChanged = false

    init(store: MindStore, projection: BoardTaskProjection, sheetID: UUID, topic: Topic) {
        self.store = store
        self.projection = projection
        self.sheetID = sheetID
        self.topic = topic
        let task = topic.task ?? TaskInfo()
        _initialTask = State(initialValue: task)
        _assignee = State(initialValue: task.assignee)
        _progress = State(initialValue: Double(projection.calculatedProgress(for: topic.id)
            ?? max(0, min(100, task.progress))))
        _hasStart = State(initialValue: task.start != nil)
        _hasDue = State(initialValue: task.due != nil)
        _start = State(initialValue: BoardDates.date(task.start) ?? BoardDates.calendar.startOfDay(for: Date()))
        _due = State(initialValue: BoardDates.date(task.due) ?? BoardDates.calendar.startOfDay(for: Date()))
    }

    private var calculatedProgress: Int? { projection.calculatedProgress(for: topic.id) }
    private var displayedProgress: Double {
        if progressChanged { return progress }
        let latest = store.sheet.id == sheetID ? store.sheet.find(topic.id)?.task?.progress : nil
        return Double(calculatedProgress ?? max(0, min(100, latest ?? initialTask.progress)))
    }

    private var startIsEdited: Bool {
        startChanged && !sameCalendarDate(hasStart ? BoardDates.string(start) : nil, initialTask.start)
    }

    private var dueIsEdited: Bool {
        dueChanged && !sameCalendarDate(hasDue ? BoardDates.string(due) : nil, initialTask.due)
    }

    private var editedTask: TaskInfo? {
        guard store.sheet.id == sheetID, var task = store.sheet.find(topic.id)?.task else { return nil }
        // Merge only net edits. Returning a date to its original day must not
        // overwrite a newer saved date or rewrite an imported timestamp.
        if assignee != initialTask.assignee { task.assignee = assignee }
        if startIsEdited {
            let value = hasStart ? BoardDates.string(start) : nil
            if !sameCalendarDate(value, task.start) { task.start = value }
        }
        if dueIsEdited {
            let value = hasDue ? BoardDates.string(due) : nil
            if !sameCalendarDate(value, task.due) { task.due = value }
        }
        return task
    }

    private func sameCalendarDate(_ left: String?, _ right: String?) -> Bool {
        if left == right { return true }
        guard let first = BoardDates.date(left), let second = BoardDates.date(right) else { return false }
        return first == second
    }

    private func refreshUneditedFields() {
        guard store.sheet.id == sheetID, let task = store.sheet.find(topic.id)?.task else { return }
        var baseline = initialTask
        let editor = hostWindow.window?.firstResponder as? NSTextView
        let hasPendingText = editor.map { $0.hasMarkedText() || $0.string != assignee } ?? false
        // Update the draft and its merge baseline together. Native text can lead
        // its SwiftUI binding, and marked text must remain with its responder.
        // Edited fields retain their original baseline so reverting is a no-op.
        if assignee == initialTask.assignee, !hasPendingText {
            if assignee != task.assignee { assignee = task.assignee }
            baseline.assignee = task.assignee
        }
        if !startIsEdited {
            if task.start != initialTask.start {
                hasStart = task.start != nil
                start = BoardDates.date(task.start) ?? BoardDates.calendar.startOfDay(for: Date())
            }
            if startChanged { startChanged = false }
            baseline.start = task.start
        }
        if !dueIsEdited {
            if task.due != initialTask.due {
                hasDue = task.due != nil
                due = BoardDates.date(task.due) ?? BoardDates.calendar.startOfDay(for: Date())
            }
            if dueChanged { dueChanged = false }
            baseline.due = task.due
        }
        baseline.progress = task.progress
        if initialTask != baseline { initialTask = baseline }
    }

    private var invalidDates: Bool {
        guard let task = editedTask,
              let first = BoardDates.date(task.start),
              let last = BoardDates.date(task.due) else { return false }
        return last < first
    }

    private var canApply: Bool {
        guard let candidate = editedTask else { return false }
        guard invalidDates else { return true }
        guard let saved = store.sheet.find(topic.id)?.task else { return false }
        // Imported reversed dates must not lock owner / progress edits. Compare
        // against the live task, preserving raw timestamps for unchanged days.
        return candidate.start == saved.start && candidate.due == saved.due
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: MindMapTheme.Spacing.md) {
                MindMapIcon(.tasks, size: MindMapTheme.Metrics.opticalIcon)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(MindMapTheme.controlFill,
                                in: RoundedRectangle(cornerRadius: MindMapTheme.Radius.control, style: .continuous))
                VStack(alignment: .leading, spacing: MindMapTheme.Spacing.xxs) {
                    Text(zh ? "任务" : "Task").font(MindMapTheme.Typography.control.weight(.semibold))
                    Text(topic.displayTitle)
                        .font(MindMapTheme.Typography.control)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: MindMapTheme.Spacing.sm)
                Button { dismiss() } label: {
                    MindMapIcon(.close, size: MindMapTheme.Metrics.opticalIcon)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .frame(width: MindMapTheme.Metrics.minimumHitTarget,
                               height: MindMapTheme.Metrics.minimumHitTarget)
                        .modifier(BoardHoverHighlight())
                }
                .buttonStyle(MindMapPressStyle())
                .accessibilityLabel(zh ? "关闭任务编辑器" : "Close task editor")
            }
            .padding(.horizontal, MindMapTheme.Spacing.xl)
            .padding(.vertical, MindMapTheme.Spacing.lg)
            DetailHairline()

            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.lg) {
                assignmentSection
                scheduleSection
            }
            .padding(MindMapTheme.Spacing.xl)

            DetailHairline()
            HStack(spacing: MindMapTheme.Spacing.sm) {
                Spacer()
                Button(zh ? "取消" : "Cancel") { dismiss() }
                    .buttonStyle(DetailActionStyle())
                    .keyboardShortcut(.cancelAction)
                Button(zh ? "应用" : "Apply", action: apply)
                    .buttonStyle(DetailActionStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
            }
            .padding(.horizontal, MindMapTheme.Spacing.xl)
            .padding(.vertical, MindMapTheme.Spacing.md)
        }
        .font(MindMapTheme.Typography.control)
        .foregroundStyle(MindMapTheme.primaryText)
        .tint(MindMapTheme.controlAccent)
        .accentColor(MindMapTheme.controlAccent)
        .background(MindMapTheme.chrome)
        .background { DetailHostWindowReader(reference: hostWindow) }
        .frame(width: 460)
        .onAppear { refreshUneditedFields() }
        .onChange(of: store.revision) { _, _ in refreshUneditedFields() }
    }

    private var assignmentSection: some View {
        editorSection(zh ? "分配" : "Assignment") {
            HStack(spacing: MindMapTheme.Spacing.md) {
                Text(zh ? "负责人" : "Assignee")
                    .font(MindMapTheme.Typography.control)
                    .foregroundStyle(MindMapTheme.secondaryText)
                    .frame(width: 72, alignment: .leading)
                TextField(zh ? "添加负责人" : "Add an owner", text: $assignee)
                    .modifier(DetailFieldChrome())
                    .accessibilityLabel(zh ? "负责人" : "Assignee")
            }
            DetailHairline()
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                HStack(spacing: MindMapTheme.Spacing.md) {
                    Text(zh ? "进度" : "Progress")
                        .font(MindMapTheme.Typography.control)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .frame(width: 72, alignment: .leading)
                    Slider(value: Binding(get: { displayedProgress }, set: {
                        progress = $0.rounded()
                        progressChanged = true
                    }), in: 0...100)
                    .controlSize(.small)
                    .accessibilityLabel(zh ? "任务进度" : "Task progress")
                    Text("\(Int(displayedProgress))%")
                        .font(MindMapTheme.Typography.control.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(MindMapTheme.primaryText)
                        .frame(width: 38, alignment: .trailing)
                }
                if calculatedProgress != nil {
                    HStack(alignment: .top, spacing: MindMapTheme.Spacing.xs) {
                        MindMapIcon(.info, size: 16)
                        Text(zh ? "根据子任务自动计算，修改进度会同步更新所有子任务。" : "Calculated from subtasks. Changing progress updates every subtask.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(MindMapTheme.Typography.caption)
                    .foregroundStyle(MindMapTheme.secondaryText)
                }
            }
        }
    }

    private var scheduleSection: some View {
        editorSection(zh ? "排期" : "Schedule") {
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                HStack(spacing: MindMapTheme.Spacing.md) {
                    Toggle(zh ? "开始日期" : "Start date", isOn: Binding(get: { hasStart }, set: {
                        hasStart = $0
                        startChanged = true
                    }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    Spacer(minLength: MindMapTheme.Spacing.sm)
                    if hasStart {
                        DatePicker(zh ? "开始" : "Start", selection: Binding(get: { start }, set: {
                            start = $0
                            startChanged = true
                        }), displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel(zh ? "开始日期" : "Start date")
                        .transition(.opacity)
                    }
                }
                .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
                if hasStart, !startChanged, let raw = initialTask.start, BoardDates.date(raw) == nil {
                    Text(zh ? "已保存的开始日期：\(raw)。选择新日期以替换。" : "Saved start: \(raw). Choose a date to replace it.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DetailHairline()
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
                HStack(spacing: MindMapTheme.Spacing.md) {
                    Toggle(zh ? "截止日期" : "Due date", isOn: Binding(get: { hasDue }, set: {
                        hasDue = $0
                        dueChanged = true
                    }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    Spacer(minLength: MindMapTheme.Spacing.sm)
                    if hasDue {
                        DatePicker(zh ? "截止" : "Due", selection: Binding(get: { due }, set: {
                            due = $0
                            dueChanged = true
                        }), displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel(zh ? "截止日期" : "Due date")
                        .transition(.opacity)
                    }
                }
                .frame(minHeight: MindMapTheme.Metrics.minimumHitTarget)
                if hasDue, !dueChanged, let raw = initialTask.due, BoardDates.date(raw) == nil {
                    Text(zh ? "已保存的截止日期：\(raw)。选择新日期以替换。" : "Saved due: \(raw). Choose a date to replace it.")
                        .font(MindMapTheme.Typography.caption)
                        .foregroundStyle(MindMapTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if invalidDates {
                HStack(alignment: .top, spacing: MindMapTheme.Spacing.xs) {
                    MindMapIcon(.warning, size: 16)
                    Text(canApply
                         ? (zh ? "已保存的起止日期顺序异常，仍可更新其他任务属性。" : "Saved dates are out of order. Other task details can still be updated.")
                         : (zh ? "截止日期不能早于开始日期。" : "Due date must not precede the start date."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(MindMapTheme.Typography.caption)
                .foregroundStyle(MindMapTheme.accentText)
                .transition(.opacity)
            }
        }
        .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: motionDisabled), value: hasStart)
        .animation(MindMapMotion.animation(MindMapMotion.panel, reduceMotion: motionDisabled), value: hasDue)
        .animation(MindMapMotion.animation(MindMapMotion.fade, reduceMotion: motionDisabled), value: invalidDates)
    }

    private func editorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: MindMapTheme.Spacing.sm) {
            Text(title)
                .font(MindMapTheme.Typography.section)
                .foregroundStyle(MindMapTheme.secondaryText)
            VStack(alignment: .leading, spacing: MindMapTheme.Spacing.md, content: content)
                .padding(MindMapTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(DetailCardChrome())
        }
    }

    private func apply() {
        guard !applying, let window = hostWindow.window else { return }
        applying = true
        defer { applying = false }
        do {
            // Commit only this sheet's editor. An unfinished IME composition
            // keeps its text and responder; no underlying topic relay is posted.
            try WorkspaceInputCommit.commit(in: window, store: nil)
        } catch { return }
        guard hostWindow.window === window else { return }
        refreshUneditedFields()
        guard canApply, let task = editedTask else { return }
        let requestedProgress: Int? = progressChanged ? max(0, min(100, Int(progress.rounded()))) : nil
        // Task fields and any explicit cascade share one undoable transaction.
        store.modifySheet { sheet in
            guard sheet.id == sheetID, sheet.find(topic.id)?.task != nil else { return }
            sheet.update(topic.id) { $0.task = task }
            if let requestedProgress {
                sheet.setTaskProgress(requestedProgress, for: topic.id)
            }
        }
        dismiss()
    }
}
