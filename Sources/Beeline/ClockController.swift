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
    /// True when this person is an admin or manager in QuickBooks Time (unlocks the Team view).
    @Published private(set) var isManager = false
    @Published var error: String?
    @Published private(set) var busy = false

    /// Task type for the current stretch of time (saved into the timesheet notes as "[Task] ...").
    @Published private(set) var task: String?
    /// What the user is typing in the widget's notes box.
    @Published var notesDraft = ""
    @Published private(set) var notesSaved = true
    /// QuickBooks service item: the account's field, the items allowed for the current client, and the chosen one.
    @Published private(set) var serviceField: CustomField?
    @Published private(set) var serviceItems: [String] = []
    @Published private(set) var serviceItem: String?
    /// A client switch waiting for a service item to be picked (when QuickBooks requires one).
    @Published private(set) var pendingSwitch: ClientOption?
    private var pendingAt: Date?
    private var allServiceItems: [CustomFieldItem] = []
    private var serviceItemsByJob: [Int: [String]] = [:]

    @Published private(set) var hiddenClients: Set<String> =
        Set(UserDefaults.standard.stringArray(forKey: "hiddenClients") ?? [])

    var onChange: (() -> Void)?
    /// Bumped to ask the widget to open its client picker (from a reminder card).
    @Published var pickerRequest = 0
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

    /// No client names are shown until this Mac signs in; the list comes only from QuickBooks Time.
    func configure(localClients: [ClientDef], taskTypes: [String]) {
        self.localClients = localClients
        self.taskTypes = taskTypes
        if qb == nil { options = [] }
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
            isManager = user.isManager
            options = jobs.map { ClientOption(key: "job:\($0.id)", name: $0.path, jobcodeId: $0.id, shortCode: $0.shortCode) }
            if shouldSave { Keychain.saveCredentials(c) }
            serviceItemsByJob = [:]
            if let field = try? await client.serviceItemField() {
                serviceField = field
                allServiceItems = (try? await client.customFieldItems(fieldId: field.id)) ?? []
            } else {
                serviceField = nil
                allServiceItems = []
            }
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
        isManager = false
        serviceField = nil
        serviceItems = []
        serviceItem = nil
        pendingSwitch = nil
        allServiceItems = []
        serviceItemsByJob = [:]
        userId = nil
        connectedUser = nil
        openTimesheetId = nil
        current = nil
        since = nil
        error = nil
        options = []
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
                if let field = serviceField {
                    serviceItem = open.customfields[String(field.id)]
                    serviceItems = await allowedItems(for: open.jobcodeId)
                }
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
        guard isConnected else { return nil }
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
    func switchTo(_ option: ClientOption, task newTask: String? = nil, at requested: Date = Date(),
                  serviceItem explicitItem: String? = nil) async {
        var item: String? = explicitItem
        if item == nil, let jobId = option.jobcodeId, serviceField != nil {
            item = await rememberedItem(for: option, jobId: jobId)
        }
        // QuickBooks requires a service item and we don't know one for this client yet: ask first.
        if serviceField != nil, item == nil, let jobId = option.jobcodeId {
            pendingSwitch = option
            pendingAt = min(requested, Date())
            serviceItems = await allowedItems(for: jobId)
            error = nil
            onChange?()
            return
        }
        guard !(option.key == current?.key && newTask == task && item == serviceItem) else { return }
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
                var closingCF: [String: String] = [:]
                if let field = serviceField, let closingItem = serviceItem ?? item { closingCF[String(field.id)] = closingItem }
                try await qb.clockOut(timesheetId: open, at: at, notes: closingNotes, customfields: closingCF)
                openTimesheetId = nil
                log.append([QBTime.iso(Date()), "clock_out", current?.name ?? "", QBTime.iso(at), "ok"])
            }
            var cf: [String: String] = [:]
            if let field = serviceField, let item { cf[String(field.id)] = item }
            let newId = try await qb.clockIn(userId: userId, jobcodeId: jobId, at: at, notes: openingNotes, customfields: cf)
            openTimesheetId = newId
            current = option
            since = at
            task = newTask
            serviceItem = item
            pendingSwitch = nil
            pendingAt = nil
            if let item { rememberItem(item, jobId: jobId) }
            serviceItems = await allowedItems(for: jobId)
            notesDraft = ""
            savedNotes = openingNotes
            notesSaved = true
            remember(option)
            retryAction = nil
            error = nil
            log.append([QBTime.iso(Date()), "clock_in", option.name + (item.map { " / \($0)" } ?? ""), QBTime.iso(at), "ok, timesheet \(newId)"])
        } catch {
            self.error = error.localizedDescription.lowercased().contains("overlap")
                ? "That start time overlaps an earlier timesheet. Pick a later time."
                : "Not saved to QB Time: \(error.localizedDescription)"
            log.append([QBTime.iso(Date()), "switch", option.name, QBTime.iso(at), "failed: \(error.localizedDescription)"])
            retryAction = { [weak self] in await self?.switchTo(option, task: newTask, at: at, serviceItem: item) }
            await refresh()
        }
        onChange?()
    }

    // MARK: Service item

    /// Picks the service item. Finishes a pending clock-in; within 2 minutes of clocking in it relabels the
    /// timesheet; after that it starts a new timesheet so QuickBooks shows time per service item.
    func setServiceItem(_ name: String) async {
        if let pending = pendingSwitch {
            await switchTo(pending, at: pendingAt ?? Date(), serviceItem: name)
            return
        }
        guard let cur = current else { serviceItem = name; return }
        guard name != serviceItem else { return }
        let missing = serviceItem == nil
        let recent = since.map { Date().timeIntervalSince($0) < relabelWindow } ?? false
        if missing || recent, let qb, let open = openTimesheetId, let field = serviceField {
            busy = true
            defer { busy = false }
            do {
                try await qb.updateCustomFields(timesheetId: open, customfields: [String(field.id): name])
                serviceItem = name
                if let jobId = cur.jobcodeId { rememberItem(name, jobId: jobId) }
                error = nil
                log.append([QBTime.iso(Date()), "service_item", cur.name + " / " + name, "", "ok"])
            } catch {
                self.error = "Service item not saved: \(error.localizedDescription)"
            }
            onChange?()
        } else {
            await switchTo(cur, task: task, serviceItem: name)
        }
    }

    func cancelPendingSwitch() {
        pendingSwitch = nil
        pendingAt = nil
        onChange?()
    }

    /// Items allowed for a job: the job's own list if QuickBooks limits it, otherwise every active item.
    private func allowedItems(for jobId: Int) async -> [String] {
        if let cached = serviceItemsByJob[jobId] { return cached }
        var names = allServiceItems.map(\.name)
        if let qb, let field = serviceField,
           let ids = try? await qb.allowedItemIds(fieldId: field.id, jobcodeId: jobId) {
            names = allServiceItems.filter { ids.contains($0.id) }.map(\.name)
        }
        serviceItemsByJob[jobId] = names
        return names
    }

    /// The service item to use for a client: last one used for that client, else the current one,
    /// as long as QuickBooks allows it for this client.
    private func rememberedItem(for option: ClientOption, jobId: Int) async -> String? {
        let byJob = UserDefaults.standard.dictionary(forKey: "serviceItemByJob") as? [String: String] ?? [:]
        let allowed = await allowedItems(for: jobId)
        for candidate in [byJob[String(jobId)], serviceItem, UserDefaults.standard.string(forKey: "lastServiceItem")] {
            if let c = candidate, allowed.isEmpty || allowed.contains(c) { return c }
        }
        return nil
    }

    private func rememberItem(_ item: String, jobId: Int) {
        var byJob = UserDefaults.standard.dictionary(forKey: "serviceItemByJob") as? [String: String] ?? [:]
        byJob[String(jobId)] = item
        UserDefaults.standard.set(byJob, forKey: "serviceItemByJob")
        UserDefaults.standard.set(item, forKey: "lastServiceItem")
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
            var closingCF: [String: String] = [:]
            if let field = serviceField, let item = serviceItem { closingCF[String(field.id)] = item }
            try await qb.clockOut(timesheetId: open, at: at, notes: closingNotes, customfields: closingCF)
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
            let msg = error.localizedDescription
            self.error = (serviceField != nil && serviceItem == nil && msg.lowercased().contains("service"))
                ? "Pick a service item for this timesheet first, then clock out."
                : "Clock-out not saved: \(msg)"
            log.append([QBTime.iso(Date()), "clock_out", current?.name ?? "", QBTime.iso(at), "failed: \(error.localizedDescription)"])
            retryAction = { [weak self] in await self?.clockOut(at: at) }
        }
        onChange?()
    }

    /// Takes a stretch of time off the clock: clocks out at `from`, then back in to the same client and
    /// service item at `to`.
    func removeGap(from: Date, to: Date) async {
        guard let cur = current else { return }
        let item = serviceItem
        let keepTask = task
        await clockOut(at: from)
        guard current == nil, error == nil else { return }
        await switchTo(cur, task: keepTask, at: to, serviceItem: item)
        log.append([QBTime.iso(Date()), "away_removed", cur.name, QBTime.iso(from) + " to " + QBTime.iso(to), error == nil ? "ok" : "failed"])
    }

    // MARK: Fixing times

    /// The start time to use for the next clock-in from the picker (nil = now). Set by the picker's
    /// "Started at" control or by the "Are you clocked in?" card.
    @Published var clockInStart: Date?

    /// Returns the picker's start time and resets it to "now" for next time.
    func takeClockInStart() -> Date {
        defer { clockInStart = nil }
        guard let s = clockInStart, s < Date() else { return Date() }
        return s
    }

    /// Moves the start of the current timesheet, e.g. you arrived at 7:30 but clocked in at 7:47.
    /// If the timesheet began with a switch, the previous timesheet's end moves with it, so the
    /// two never overlap and no gap opens up.
    func adjustStart(to requested: Date) async {
        guard let old = since else { return }
        let start = min(requested, Date().addingTimeInterval(-60))
        guard abs(start.timeIntervalSince(old)) >= 30 else { return }
        await ensureFresh()
        guard let qb, let userId, let open = openTimesheetId else {
            since = start
            log.append([QBTime.iso(Date()), "local_adjust_start", current?.name ?? "", QBTime.iso(start), "ok"])
            onChange?()
            return
        }
        busy = true
        defer { busy = false }
        var cf: [String: String] = [:]
        if let field = serviceField, let item = serviceItem { cf[String(field.id)] = item }

        // The timesheet that ended right when this one started (the client you switched from).
        let earlier = (try? await qb.timesheets(userId: userId,
                                                from: Calendar.current.date(byAdding: .day, value: -1, to: old) ?? old,
                                                to: old)) ?? []
        let previous = earlier.first { e in
            e.id != open && e.end.map { abs($0.timeIntervalSince(old)) <= 90 } == true
        }
        if let previous, let prevStart = previous.start, start <= prevStart.addingTimeInterval(60) {
            error = "That's before your previous timesheet started at \(ClockController.clockText(prevStart)). Pick a later time."
            onChange?()
            return
        }
        let prevCF: [String: String] = previous.map { p -> [String: String] in
            guard let field = serviceField, let item = p.customfields[String(field.id)] else { return [:] }
            return [String(field.id): item]
        } ?? [:]

        do {
            if let previous, start < old {
                // Earlier: shorten the previous timesheet first so the two don't overlap.
                try await qb.updateEnd(timesheetId: previous.id, end: start, customfields: prevCF)
                do {
                    try await moveOpenStart(qb: qb, userId: userId, open: open, from: old, to: start, customfields: cf)
                } catch {
                    try? await qb.updateEnd(timesheetId: previous.id, end: old, customfields: prevCF)   // put it back
                    throw error
                }
            } else {
                try await moveOpenStart(qb: qb, userId: userId, open: open, from: old, to: start, customfields: cf)
                if let previous {
                    // Later: stretch the previous timesheet up to the new switch time.
                    try? await qb.updateEnd(timesheetId: previous.id, end: start, customfields: prevCF)
                }
            }
            since = start
            error = nil
            retryAction = nil
            log.append([QBTime.iso(Date()), "adjust_start", current?.name ?? "",
                         QBTime.iso(old) + " -> " + QBTime.iso(start) + (previous != nil ? " (previous moved too)" : ""), "ok"])
        } catch {
            let msg = error.localizedDescription
            self.error = "QuickBooks didn't accept \(ClockController.clockText(start)) (\(msg)). Try a later time."
            log.append([QBTime.iso(Date()), "adjust_start", current?.name ?? "", QBTime.iso(start), "failed: \(msg)"])
        }
        onChange?()
    }

    /// Changes the start of the open timesheet and checks QuickBooks really saved it. If QuickBooks
    /// won't edit an on-the-clock timesheet, re-creates it at the new start with the same client,
    /// service item and notes (and puts the original back if that fails).
    private func moveOpenStart(qb: QBTime, userId: Int, open: Int, from old: Date, to start: Date,
                               customfields cf: [String: String]) async throws {
        var firstError: Error?
        do {
            try await qb.updateStart(timesheetId: open, start: start, customfields: cf)
            if let check = try await qb.openTimesheet(userId: userId),
               check.id == open, abs(check.start.timeIntervalSince(start)) < 90 {
                return
            }
            log.append([QBTime.iso(Date()), "adjust_start", current?.name ?? "", QBTime.iso(start), "edit not kept by QuickBooks, re-creating"])
        } catch {
            firstError = error
            log.append([QBTime.iso(Date()), "adjust_start", current?.name ?? "", QBTime.iso(start), "edit refused (\(error.localizedDescription)), re-creating"])
        }
        guard let jobId = current?.jobcodeId else { throw firstError ?? QBError.unexpected("no client") }
        let notes = composedNotes
        try await qb.deleteTimesheet(id: open)
        do {
            openTimesheetId = try await qb.clockIn(userId: userId, jobcodeId: jobId, at: start, notes: notes, customfields: cf)
            savedNotes = notes
        } catch {
            // Put the original back so nobody is left clocked out.
            openTimesheetId = try? await qb.clockIn(userId: userId, jobcodeId: jobId, at: old, notes: notes, customfields: cf)
            throw firstError ?? error
        }
    }

    /// Reads a typed time like "11:50", "1150", "11:50a", "2pm" or "14:05" as today's time. Without AM/PM it
    /// picks the most recent matching time that has already passed. Returns nil if it can't be read or
    /// falls outside earliest...now.
    static func parseTime(_ raw: String, earliest: Date, now: Date = Date()) -> Date? {
        var t = raw.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        var meridiem: String?
        for suffix in ["am", "pm", "a", "p"] where t.hasSuffix(suffix) {
            meridiem = String(suffix.prefix(1))
            t = String(t.dropLast(suffix.count))
            break
        }
        var hour = 0, minute = 0
        if t.contains(":") {
            let parts = t.split(separator: ":")
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            hour = h; minute = m
        } else {
            guard let n = Int(t) else { return nil }
            if t.count <= 2 { hour = n } else { hour = n / 100; minute = n % 100 }
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var hours: [Int] = []
        switch meridiem {
        case "a": guard hour <= 12 else { return nil }; hours = [hour % 12]
        case "p": guard hour <= 12 else { return nil }; hours = [hour == 12 ? 12 : hour + 12]
        default: hours = hour > 12 || hour == 0 ? [hour] : [hour % 12 + 12, hour % 12]
        }
        let day = Calendar.current.startOfDay(for: now)
        let candidates = hours.compactMap { Calendar.current.date(bySettingHour: $0, minute: minute, second: 0, of: day) }
            .filter { $0 <= now && $0 >= earliest }
        return candidates.max()
    }

    static func clockText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: d)
    }

    /// One person's timesheet history (managers and admins only), with the service item filled in.
    func history(userId: Int, from: Date, to: Date) async throws -> [HistoryRow] {
        await ensureFresh()
        guard let qb, isManager || userId == self.userId else { return [] }
        let fieldKey = serviceField.map { String($0.id) }
        return try await qb.timesheets(userId: userId, from: from, to: to).map { e -> HistoryRow in
            let parts = e.jobPath.components(separatedBy: " \u{203A} ")
            return HistoryRow(id: e.id, day: e.day, start: e.start, end: e.end, seconds: e.seconds,
                              client: parts.first ?? e.jobPath,
                              subJob: parts.count > 1 ? parts.dropFirst().joined(separator: " \u{203A} ") : nil,
                              serviceItem: fieldKey.flatMap { e.customfields[$0] },
                              notes: ClockController.parse(e.notes).text,
                              manual: e.manual)
        }
    }

    /// Live status for everyone this manager can see in QuickBooks Time.
    func teamSnapshot() async throws -> [TeamRow] {
        await ensureFresh()
        guard let qb, isManager else { return [] }
        async let membersCall = qb.activeUsers()
        async let clocksCall = qb.teamOpenTimesheets()
        let (members, clocks) = try await (membersCall, clocksCall)
        let byUser = Dictionary(clocks.map { ($0.userId, $0) }, uniquingKeysWith: { a, b in a.start > b.start ? a : b })
        let fieldKey = serviceField.map { String($0.id) }
        var rows = members.map { m -> TeamRow in
            if let c = byUser[m.id] {
                let parts = c.jobPath.components(separatedBy: " \u{203A} ")
                return TeamRow(id: m.id, name: m.name, clockedIn: true,
                               client: parts.first ?? c.jobPath,
                               subJob: parts.count > 1 ? parts.dropFirst().joined(separator: " \u{203A} ") : nil,
                               serviceItem: fieldKey.flatMap { c.customfields[$0] },
                               since: c.start,
                               notes: ClockController.parse(c.notes).text)
            }
            return TeamRow(id: m.id, name: m.name, clockedIn: false, client: nil, subJob: nil,
                           serviceItem: nil, since: nil, notes: "")
        }
        // Someone clocked in who isn't in the user list (rare): still show them.
        let known = Set(members.map(\.id))
        for c in clocks where !known.contains(c.userId) {
            rows.append(TeamRow(id: c.userId, name: "User \(c.userId)", clockedIn: true, client: c.jobPath,
                                subJob: nil, serviceItem: fieldKey.flatMap { c.customfields[$0] },
                                since: c.start, notes: ClockController.parse(c.notes).text))
        }
        return rows.sorted {
            if $0.clockedIn != $1.clockedIn { return $0.clockedIn }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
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
