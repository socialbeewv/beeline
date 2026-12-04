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
                        ForEach(shown) { row in TeamCard(row: row) }
                    }
                }
            }
            Text("Shows what each person is clocked into in QuickBooks Time. Beeline never shows anyone's screen or window titles.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(18)
        .frame(minWidth: 680, minHeight: 480)
        .tint(beeGold)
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
