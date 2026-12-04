import Foundation

/// A job you can clock into: a QuickBooks Time job when connected, or a local client when not.
/// `client` is the top-level name ("Acme Dental"); `subtask` is any QB sub-job under it ("Social Media").
struct ClientOption: Identifiable, Hashable {
    let key: String
    let name: String
    let jobcodeId: Int?
    let shortCode: String
    var id: String { key }

    var client: String { name.components(separatedBy: " \u{203A} ").first ?? name }
    var subtask: String? {
        let parts = name.components(separatedBy: " \u{203A} ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: " \u{203A} ") : nil
    }
}

/// Owns the clock: who you're on, the task, the notes, and every write to QuickBooks Time.
@MainActor
final class ClockController: ObservableObject {
    @Published private(set) var options: [ClientOption] = []
    @Published private(set) var current: ClientOption?
    @Published private(set) var since: Date?
    @Published private(set) var connectedUser: String?
    @Published var error: String?
    @Published private(set) var busy = false

    /// Task type for the current stretch of time (saved into the timesheet notes as "[Task] ...").
    @Published private(set) var task: String?
    /// What the user is typing in the widget's notes box.
    @Published var notesDraft = ""
    @Published private(set) var notesSaved = true
    @Published private(set) var hiddenClients: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "hiddenClients") ?? [])

    var onChange: (() -> Void)?
    var taskTypes: [String] = BeelineConfig.defaultTasks

    private var qb: QBTime?
    private var creds: Credentials?
    private var userId: Int?
    private var openTimesheetId: Int?
    private var savedNotes = ""
    private var localClients: [ClientDef] = []
    private var retryAction: (() async -> Void)?

    /// Changing the task this soon after clocking in just relabels the timesheet instead of splitting it.
    private let relabelWindow: TimeInterval = 120

    private lazy var log = CSVLog(url: Paths.dir.appendingPathComponent("qbtime.csv"),
                                  header: "time,action,client,effective_time,result")

    var isConnected: Bool { qb != nil }

    var visibleOptions: [ClientOption] { options.filter { !hiddenClients.contains($0.client) } }
    var hiddenOptions: [ClientOption] { options.filter { hiddenClients.contains($0.client) } }

    var recentOptions: [ClientOption] {
        let keys = UserDefaults.standard.stringArray(forKey: "recentClients") ?? []
        return keys.compactMap { k in visibleOptions.first { $0.key == k } }.filter { $0.key != current?.key }
    }

    /// Other QB jobs under the same client, offered in the Task menu.
    var siblingOptions: [ClientOption] {
        guard let c = current else { return [] }
        return options.filter { $0.client == c.client && $0.key != c.key }
    }

    // MARK: Notes format

    static func compose(task: String?, text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let task, !task.isEmpty else { return t }
        return t.isEmpty ? "[\(task)]" : "[\(task)] \(t)"
    }

    static func parse(_ notes: String) -> (task: String?, text: String) {
        let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.hasPrefix("["), let close = n.firstIndex(of: "]") {
            let task = String(n[n.index(after: n.startIndex)..<close])
            let text = String(n[n.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            return (task.isEmpty ? nil : task, text)
        }
        return (nil, n)
    }

    private var composedNotes: String { ClockController.compose(task: task, text: notesDraft) }

    func notesEdited() { notesSaved = composedNotes == savedNotes }

    // MARK: Setup

    func configure(localClients: [ClientDef], taskTypes: [String]) {
        self.localClients = localClients
        self.taskTypes = taskTypes
        if qb == nil { options = localOptions() }
    }

    private func localOptions() -> [ClientOption] {
        localClients.map { ClientOption(key: "local:" + $0.name, name: $0.name, jobcodeId: nil, shortCode: $0.abbr ?? "") }
    }

    func connectFromKeychain() async {
        if let c = Keychain.loadCredentials() { await connect(credentials: c, save: false) }
    }

    func connect(token: String, save: Bool) async {
        await connect(credentials: Credentials(kind: "token", access: token, refresh: nil, expires: nil), save: save)
    }

    func connect(credentials: Credentials, save: Bool) async {
        busy = true
        defer { busy = false }
        do {
            var c = credentials
            var shouldSave = save
            if c.needsRefresh {
                c = try await AuthRelay.refresh(c)
                shouldSave = true
            }
            let client = QBTime(token: c.access)
            let user = try await client.currentUser()
            let jobs = try await client.jobcodes()
            qb = client
            creds = c
            userId = user.id
            connectedUser = user.name
            options = jobs.map { ClientOption(key: "job:\($0.id)", name: $0.path, jobcodeId: $0.id, shortCode: $0.shortCode) }
            if shouldSave { Keychain.saveCredentials(c) }
            error = nil
            log.append([QBTime.iso(Date()), "connect", user.name, "", "ok, \(jobs.count) jobs"])
            await refresh()
        } catch {
            self.error = "Couldn't connect to QuickBooks Time: \(error.localizedDescription)"
            log.append([QBTime.iso(Date()), "connect", "", "", "failed: \(error.localizedDescription)"])
        }
        onChange?()
    }

    func disconnect() {
        Keychain.delete()
        qb = nil
        creds = nil
        userId = nil
        connectedUser = nil
        openTimesheetId = nil
        current = nil
        since = nil
        error = nil
        options = localOptions()
        onChange?()
    }

    /// Renews a QuickBooks sign-in before it runs out (they last 10 days).
    private func ensureFresh() async {
        guard var c = creds, c.needsRefresh else { return }
        do {
            c = try await AuthRelay.refresh(c)
            creds = c
            qb = QBTime(token: c.access)
            Keychain.saveCredentials(c)
            log.append([QBTime.iso(Date()), "renew_sign_in", connectedUser ?? "", "", "ok"])
        } catch {
            self.error = "QuickBooks sign-in needs renewing: open Preferences and sign in again."
            log.append([QBTime.iso(Date()), "renew_sign_in", connectedUser ?? "", "", "failed: \(error.localizedDescription)"])
        }
    }

    /// Pulls the live clock from QuickBooks Time, so a clock-in from the phone app shows here too.
    func refresh() async {
        await ensureFresh()
        guard let qb, let userId else { return }
        do {
            if let open = try await qb.openTimesheet(userId: userId) {
                openTimesheetId = open.id
                current = options.first { $0.jobcodeId == open.jobcodeId }
                    ?? ClientOption(key: "job:\(open.jobcodeId)", name: "Job \(open.jobcodeId)", jobcodeId: open.jobcodeId, shortCode: "")
                since = open.start
                // Take the server's notes unless the user has unsaved typing.
                if notesSaved && open.notes != savedNotes {
                    let parsed = ClockController.parse(open.notes)
                    task = parsed.task
                    notesDraft = parsed.text
                    savedNotes = open.notes
                }
            } else {
                openTimesheetId = nil
                current = nil
                since = nil
            }
            if retryAction == nil { error = nil }
        } catch {
            self.error = "Can't reach QuickBooks Time: \(error.localizedDescription)"
        }
        onChange?()
    }

    // MARK: Matching detected clients to jobs

    /// Maps a client from clients.json to a QuickBooks Time job: `qbName` first, then name, short code, keywords.
    func option(for def: ClientDef) -> ClientOption? {
        guard isConnected else { return options.first { $0.key == "local:" + def.name } }
        let lowered = options.map { ($0, $0.name.lowercased()) }
        if let q = def.qbName?.lowercased(), !q.isEmpty,
           let hit = lowered.first(where: { $0.1.contains(q) }) { return hit.0 }
        if let hit = lowered.first(where: { $0.1.contains(def.name.lowercased()) }) { return hit.0 }
        if let a = def.abbr, !a.isEmpty, let hit = options.first(where: { $0.shortCode.caseInsensitiveCompare(a) == .orderedSame }) {
            return hit
        }
        for k in def.keywords where k.count >= 4 {
            if let hit = lowered.first(where: { $0.1.contains(k.lowercased()) }) { return hit.0 }
        }
        return nil
    }

    // MARK: Hide / unhide

    func hide(client: String) {
        hiddenClients.insert(client)
        UserDefaults.standard.set(Array(hiddenClients), forKey: "hiddenClients")
        onChange?()
    }

    func unhide(client: String) {
        hiddenClients.remove(client)
        UserDefaults.standard.set(Array(hiddenClients), forKey: "hiddenClients")
        onChange?()
    }

    // MARK: Clock actions

    /// Switches job and/or task. Closes the open timesheet (saving its notes) and opens a new one at `requested`.
    func switchTo(_ option: ClientOption, task newTask: String? = nil, at requested: Date = Date()) async {
        guard !(option.key == current?.key && newTask == task) else { return }
        var at = min(requested, Date())
        if let s = since, at <= s { at = Date() }
        await ensureFresh()
        let closingNotes = composedNotes
        let openingNotes = ClockController.compose(task: newTask, text: "")

        guard let qb, let userId, let jobId = option.jobcodeId else {
            // Local-only mode: track on this Mac.
            log.append([QBTime.iso(Date()), "local_switch", option.name, QBTime.iso(at), closingNotes])
            current = option
            since = at
            task = newTask
            notesDraft = ""
            savedNotes = openingNotes
            notesSaved = true
            remember(option)
            onChange?()
            return
        }

        busy = true
        defer { busy = false }
        do {
            if let open = openTimesheetId {
                try await qb.clockOut(timesheetId: open, at: at, notes: closingNotes)
                openTimesheetId = nil
                log.append([QBTime.iso(Date()), "clock_out", current?.name ?? "", QBTime.iso(at), "ok"])
            }
            let newId = try await qb.clockIn(userId: userId, jobcodeId: jobId, at: at, notes: openingNotes)
            openTimesheetId = newId
            current = option
            since = at
            task = newTask
            notesDraft = ""
            savedNotes = openingNotes
            notesSaved = true
            remember(option)
            retryAction = nil
            error = nil
            log.append([QBTime.iso(Date()), "clock_in", option.name + (newTask.map { " [\($0)]" } ?? ""), QBTime.iso(at), "ok, timesheet \(newId)"])
        } catch {
            self.error = "Not saved to QB Time: \(error.localizedDescription)"
            log.append([QBTime.iso(Date()), "switch", option.name, QBTime.iso(at), "failed: \(error.localizedDescription)"])
            retryAction = { [weak self] in await self?.switchTo(option, task: newTask, at: at) }
            await refresh()
        }
        onChange?()
    }

    /// Picks a task type. Within 2 minutes of clocking in it relabels; after that it starts a new timesheet
    /// so QuickBooks Time shows how long each task took.
    func setTask(_ newTask: String?) async {
        guard newTask != task else { return }
        guard let cur = current else { task = newTask; return }
        if let s = since, Date().timeIntervalSince(s) < relabelWindow {
            task = newTask
            await saveNotes()
        } else {
            await switchTo(cur, task: newTask)
        }
    }

    func saveNotes() async {
        await ensureFresh()
        let notes = composedNotes
        guard notes != savedNotes else { notesSaved = true; return }
        guard let qb, let open = openTimesheetId else {
            log.append([QBTime.iso(Date()), "local_notes", current?.name ?? "", "", notes])
            savedNotes = notes
            notesSaved = true
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await qb.updateNotes(timesheetId: open, notes: notes)
            savedNotes = notes
            notesSaved = true
            log.append([QBTime.iso(Date()), "notes", current?.name ?? "", "", "ok"])
        } catch {
            notesSaved = false
            self.error = "Notes not saved: \(error.localizedDescription)"
            retryAction = { [weak self] in await self?.saveNotes() }
        }
        onChange?()
    }

    func clockOut(at requested: Date = Date()) async {
        await ensureFresh()
        let at = min(requested, Date())
        let closingNotes = composedNotes
        guard let qb, let open = openTimesheetId else {
            log.append([QBTime.iso(Date()), "local_clock_out", current?.name ?? "", QBTime.iso(at), closingNotes])
            current = nil
            since = nil
            task = nil
            notesDraft = ""
            savedNotes = ""
            notesSaved = true
            onChange?()
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await qb.clockOut(timesheetId: open, at: at, notes: closingNotes)
            log.append([QBTime.iso(Date()), "clock_out", current?.name ?? "", QBTime.iso(at), "ok"])
            openTimesheetId = nil
            current = nil
            since = nil
            task = nil
            notesDraft = ""
            savedNotes = ""
            notesSaved = true
            retryAction = nil
            error = nil
        } catch {
            self.error = "Clock-out not saved: \(error.localizedDescription)"
            log.append([QBTime.iso(Date()), "clock_out", current?.name ?? "", QBTime.iso(at), "failed: \(error.localizedDescription)"])
            retryAction = { [weak self] in await self?.clockOut(at: at) }
        }
        onChange?()
    }

    func retry() async {
        if let action = retryAction {
            retryAction = nil
            await action()
        } else {
            error = nil
            await refresh()
        }
    }

    private func remember(_ option: ClientOption) {
        var keys = UserDefaults.standard.stringArray(forKey: "recentClients") ?? []
        keys.removeAll { $0 == option.key }
        keys.insert(option.key, at: 0)
        UserDefaults.standard.set(Array(keys.prefix(5)), forKey: "recentClients")
    }
}
