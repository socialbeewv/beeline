import AppKit
import SwiftUI

/// One person's live status, as their widget would show it.
struct TeamRow: Identifiable {
    let id: Int
    let name: String
    let clockedIn: Bool
    let client: String?
    let subJob: String?
    let serviceItem: String?
    let since: Date?
    let notes: String
}

/// One past (or current) timesheet in a person's history.
struct HistoryRow: Identifiable {
    let id: Int
    let day: Date
    let start: Date?
    let end: Date?
    let seconds: Int
    let client: String
    let subJob: String?
    let serviceItem: String?
    let notes: String
    let manual: Bool
}

enum HistoryRange: String, CaseIterable, Identifiable {
    case today = "Today", yesterday = "Yesterday", thisWeek = "This week", lastWeek = "Last week", last30 = "Last 30 days"
    var id: String { rawValue }

    var dates: (from: Date, to: Date) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        switch self {
        case .today: return (today, today)
        case .yesterday:
            let y = cal.date(byAdding: .day, value: -1, to: today) ?? today
            return (y, y)
        case .thisWeek:
            let start = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
            return (start, today)
        case .lastWeek:
            let thisStart = cal.dateInterval(of: .weekOfYear, for: today)?.start ?? today
            let start = cal.date(byAdding: .day, value: -7, to: thisStart) ?? thisStart
            let end = cal.date(byAdding: .day, value: -1, to: thisStart) ?? thisStart
            return (start, end)
        case .last30: return (cal.date(byAdding: .day, value: -29, to: today) ?? today, today)
        }
    }
}

func hoursText(_ seconds: Int) -> String {
    let m = seconds / 60
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

/// One person's history: totals by client and service item, then every timesheet by day.
struct HistoryView: View {
    let name: String
    let load: (Date, Date) async throws -> [HistoryRow]
    var save: ((HistoryRow, Date?, Date?) async throws -> Void)? = nil
    let onClose: () -> Void

    @State private var editing: HistoryRow?

    @State private var range: HistoryRange = .thisWeek
    @State private var rows: [HistoryRow] = []
    @State private var loading = false
    @State private var error: String?

    private var total: Int { rows.reduce(0) { $0 + $1.seconds } }

    private func totals(_ key: (HistoryRow) -> String) -> [(String, Int)] {
        var map: [String: Int] = [:]
        for r in rows { map[key(r), default: 0] += r.seconds }
        return map.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    private struct DayGroup: Identifiable {
        let day: Date
        let entries: [HistoryRow]
        var id: Date { day }
    }

    private var days: [DayGroup] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: rows) { cal.startOfDay(for: $0.day) }
        return groups.keys.sorted(by: >).map { DayGroup(day: $0, entries: groups[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 18, weight: .bold))
                    Text(loading ? "Loading\u{2026}" : "\(hoursText(total)) total \u{00B7} \(rows.count) timesheets")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $range) {
                    ForEach(HistoryRange.allCases) { r in Text(r.rawValue).tag(r) }
                }
                .pickerStyle(.segmented)
                .frame(width: 430)
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(.red)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !rows.isEmpty {
                        HStack(alignment: .top, spacing: 14) {
                            totalsBox(title: "By client", items: totals { $0.client })
                            totalsBox(title: "By service item", items: totals { $0.serviceItem ?? "No service item" })
                        }
                    } else if !loading {
                        Text("No time recorded \(range.rawValue.lowercased()).")
                            .foregroundStyle(.secondary).padding(.vertical, 30).frame(maxWidth: .infinity)
                    }
                    ForEach(days) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(dayText(group.day)).font(.system(size: 13, weight: .semibold))
                                Spacer()
                                Text(hoursText(group.entries.reduce(0) { $0 + $1.seconds }))
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(beeGold)
                            }
                            ForEach(group.entries) { e in entryRow(e) }
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 760, height: 560)
        .tint(beeGold)
        .task(id: range) { await reload() }
        .sheet(item: $editing) { entry in
            TimesheetEditor(entry: entry, onCancel: { editing = nil }) { start, end in
                try await save?(entry, start, end)
                editing = nil
                await reload()
            }
        }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        let d = range.dates
        do {
            rows = try await load(d.from, d.to)
            error = nil
        } catch {
            rows = []
            self.error = "Couldn't load history: \(error.localizedDescription)"
        }
    }

    private func totalsBox(title: String, items: [(String, Int)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(Array(items.prefix(8).enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(item.0).font(.system(size: 12)).lineLimit(1)
                        Spacer()
                        Text(hoursText(item.1)).font(.system(size: 12, weight: .semibold))
                    }
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 2).fill(beeGold.opacity(0.7))
                            .frame(width: total > 0 ? geo.size.width * CGFloat(item.1) / CGFloat(total) : 0, height: 4)
                    }
                    .frame(height: 4)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private func entryRow(_ e: HistoryRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(timeRange(e)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text([e.client, e.subJob].compactMap { $0 }.joined(separator: " \u{203A} "))
                    .font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let s = e.serviceItem {
                    Text(s).font(.system(size: 11)).foregroundStyle(beeGold)
                }
                if !e.notes.isEmpty {
                    Text(e.notes).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            Spacer()
            Text(hoursText(e.seconds)).font(.system(size: 12, weight: .semibold))
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
        .contentShape(Rectangle())
        .onTapGesture { if save != nil && !e.manual { editing = e } }
        .help(save != nil && !e.manual ? "Click to change the clock-in or clock-out time" : "")
    }

    private func timeRange(_ e: HistoryRow) -> String {
        if e.manual { return "Manual entry" }
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        let s = e.start.map { f.string(from: $0) } ?? "?"
        let en = e.end.map { f.string(from: $0) } ?? "now"
        return "\(s) \u{2013} \(en)"
    }

    private func dayText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMM d"
        return f.string(from: d)
    }
}

/// Loads and refreshes the Team view (managers and admins only, as set in QuickBooks Time).
@MainActor
final class TeamController: ObservableObject {
    @Published private(set) var rows: [TeamRow] = []
    @Published private(set) var updated: Date?
    @Published private(set) var loading = false
    @Published var error: String?

    private let clock: ClockController
    private var timer: Timer?

    init(clock: ClockController) { self.clock = clock }

    func history(userId: Int, from: Date, to: Date) async throws -> [HistoryRow] {
        try await clock.history(userId: userId, from: from, to: to)
    }

    func edit(_ row: HistoryRow, start: Date?, end: Date?) async throws {
        try await clock.editTimesheet(row, start: start, end: end)
        await refresh()
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            rows = try await clock.teamSnapshot()
            updated = Date()
            error = nil
        } catch {
            self.error = "Couldn't load the team: \(error.localizedDescription)"
        }
    }

    /// Refreshes every 60 seconds while the Team window is open.
    func startAutoRefresh() {
        stopAutoRefresh()
        Task { await refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    func stopAutoRefresh() {
        timer?.invalidate()
        timer = nil
    }
}

struct TeamCard: View {
    let row: TeamRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    if let icon = Bundle.main.image(forResource: "MenuIcon") {
                        Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                    }
                    Circle().fill(row.clockedIn ? Color.green : Color.gray).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
                        .offset(x: 3, y: 2)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let client = row.client {
                        Text(client).font(.system(size: 12)).lineLimit(1)
                    } else {
                        Text("Not clocked in").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if let since = row.since {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(elapsed(since)).font(.system(size: 13, weight: .semibold)).foregroundStyle(beeGold)
                            Text("since \(timeText(since))").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if row.clockedIn {
                HStack(spacing: 6) {
                    Image(systemName: "tag").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text([row.subJob, row.serviceItem].compactMap { $0 }.joined(separator: " \u{00B7} ").isEmpty
                         ? "No service item"
                         : [row.subJob, row.serviceItem].compactMap { $0 }.joined(separator: " \u{00B7} "))
                        .font(.system(size: 11.5)).lineLimit(1)
                }
                if !row.notes.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(.secondary)
                        Text(row.notes).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke(row.clockedIn ? beeGold.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: 1))
        .opacity(row.clockedIn ? 1 : 0.7)
    }

    private func elapsed(_ s: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(s) / 60))
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private func timeText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: d)
    }
}

struct TeamView: View {
    @ObservedObject var team: TeamController
    @State private var query = ""
    @State private var selected: TeamRow?

    private var shown: [TeamRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return team.rows }
        return team.rows.filter {
            $0.name.lowercased().contains(q) || ($0.client ?? "").lowercased().contains(q)
                || ($0.serviceItem ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Team").font(.system(size: 20, weight: .bold))
                    Text(summary).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                    TextField("Search people or clients", text: $query).textFieldStyle(.plain).frame(width: 200)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
                Button {
                    Task { await team.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(team.loading)
                .help("Refresh now")
            }
            if let e = team.error {
                Text(e).font(.system(size: 12)).foregroundStyle(.red)
            }
            ScrollView {
                if team.rows.isEmpty && team.loading {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                } else if shown.isEmpty {
                    Text(query.isEmpty ? "No one to show yet." : "No one matches \u{201C}\(query)\u{201D}.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(40)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                        ForEach(shown) { row in
                            TeamCard(row: row)
                                .contentShape(Rectangle())
                                .onTapGesture { selected = row }
                                .help("Click to see \(row.name)'s history")
                        }
                    }
                }
            }
            Text("Click a person to see their history. Shows what each person is clocked into in QuickBooks Time, never their screen or window titles.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(18)
        .frame(minWidth: 680, minHeight: 480)
        .tint(beeGold)
        .sheet(item: $selected) { row in
            HistoryView(name: row.name,
                        load: { from, to in try await team.history(userId: row.id, from: from, to: to) },
                        save: { entry, start, end in try await team.edit(entry, start: start, end: end) },
                        onClose: { selected = nil })
        }
    }

    private var summary: String {
        let on = team.rows.filter(\.clockedIn).count
        let updated = team.updated.map { d -> String in
            let f = DateFormatter()
            f.dateFormat = "h:mm a"
            return " \u{00B7} updated \(f.string(from: d))"
        } ?? ""
        return "\(on) of \(team.rows.count) clocked in\(updated)"
    }
}

/// The Team window. Refreshes while open, stops when closed.
@MainActor
final class TeamWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let team: TeamController

    init(team: TeamController) {
        self.team = team
        super.init()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            team.startAutoRefresh()
            return
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: TeamView(team: team)))
        w.title = "Beeline Team"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        w.setContentSize(NSSize(width: 760, height: 560))
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        w.setFrameAutosaveName("BeelineTeam")
        w.makeKeyAndOrderFront(nil)
        window = w
        team.startAutoRefresh()
    }

    func windowWillClose(_ notification: Notification) {
        team.stopAutoRefresh()
    }
}


/// Change one timesheet's clock-in and clock-out (Team view → person → click a timesheet).
struct TimesheetEditor: View {
    let entry: HistoryRow
    let onCancel: () -> Void
    let onSave: (Date?, Date?) async throws -> Void

    @State private var startText = ""
    @State private var endText = ""
    @State private var problem: String?
    @State private var saving = false

    private var live: Bool { entry.end == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit timesheet").font(.system(size: 16, weight: .bold))
            VStack(alignment: .leading, spacing: 2) {
                Text([entry.client, entry.subJob].compactMap { $0 }.joined(separator: " \u{203A} "))
                    .font(.system(size: 13, weight: .semibold))
                Text(dayText + (entry.serviceItem.map { " \u{00B7} \($0)" } ?? ""))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text("Clocked in").frame(width: 90, alignment: .leading)
                TextField("8:00 AM", text: $startText).textFieldStyle(.roundedBorder).frame(width: 110)
            }
            HStack(spacing: 10) {
                Text("Clocked out").frame(width: 90, alignment: .leading)
                TextField(live ? "Still clocked in" : "5:00 PM", text: $endText).textFieldStyle(.roundedBorder).frame(width: 130)
                if let preview = endPreview {
                    Text(preview).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Text(live ? "Type a time like 8:15, 815a or 5:30pm. To clock them out, type when they stopped; leave it blank to keep them on the clock."
                      : "Type a time like 8:15, 815a or 5:30pm. The clock-out goes on the day you clocked in, or after midnight if it's earlier than the clock-in.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let p = problem {
                Text(p).font(.system(size: 11.5)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(saving ? "Saving\u{2026}" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(saving)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            startText = entry.start.map(ClockController.clockText) ?? ""
            endText = entry.end.map(ClockController.clockText) ?? ""
        }
    }

    private var dayText: String {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMM d"
        return f.string(from: entry.start ?? entry.day)
    }

    private var originalEnd: String { entry.end.map(ClockController.clockText) ?? "" }

    /// The typed clock-out, on the day the timesheet started (or after midnight if that's the only fit).
    private func readEnd(after start: Date) -> Date? {
        let sameDayEnd = entry.end.flatMap { Calendar.current.isDate($0, inSameDayAs: start) ? $0 : nil }
        return ClockController.parseEnd(endText, after: start, near: sameDayEnd ?? start.addingTimeInterval(8 * 3600))
    }

    /// Spells out the day the clock-out lands on, so there's no guessing.
    private var endPreview: String? {
        guard let oldStart = entry.start else { return nil }
        let typed = endText.trimmingCharacters(in: .whitespaces)
        if typed == originalEnd { return entry.end.map(dayTime) }
        let start = ClockController.parseTime(startText, on: oldStart, near: oldStart) ?? oldStart
        return readEnd(after: start).map(dayTime)
    }

    private func dayTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE, MMM d, h:mm a"
        return f.string(from: d)
    }

    private func save() {
        guard let oldStart = entry.start else { return }
        guard let newStart = ClockController.parseTime(startText, on: oldStart, near: oldStart) else {
            problem = "Couldn't read the clock-in time."
            return
        }
        if newStart > Date() { problem = "Clock-in can't be in the future."; return }
        var newEnd: Date? = entry.end
        let typedEnd = endText.trimmingCharacters(in: .whitespaces)
        if typedEnd != originalEnd {
            guard let e = readEnd(after: newStart) else {
                problem = "The clock-out has to be a time after \(dayTime(newStart)) and before now."
                return
            }
            newEnd = e
        }
        if let e = newEnd {
            if e <= newStart { problem = "Clock-out has to be after clock-in."; return }
            if e > Date() { problem = "Clock-out can't be in the future."; return }
        }
        let startChanged = abs(newStart.timeIntervalSince(oldStart)) >= 30
        let endChanged = newEnd.map { e in entry.end.map { abs(e.timeIntervalSince($0)) >= 30 } ?? true } ?? false
        guard startChanged || endChanged else { onCancel(); return }
        problem = nil
        saving = true
        Task {
            do {
                try await onSave(startChanged ? newStart : nil, endChanged ? newEnd : nil)
            } catch {
                let msg = error.localizedDescription
                problem = msg.lowercased().contains("overlap")
                    ? "QuickBooks didn't accept that: it overlaps another of their timesheets. Fix that one first, then try again."
                    : "QuickBooks didn't accept that: \(msg)"
                saving = false
            }
        }
    }
}
