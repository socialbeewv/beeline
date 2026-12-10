import Foundation
import Security

// MARK: - QuickBooks Time REST client
// Docs: https://tsheetsteam.github.io/api_docs
// Clock in  = POST /timesheets with end ""  (empty end = on the clock)
// Clock out = PUT  /timesheets setting end
// Timesheets are never deleted by Beeline.

struct Jobcode {
    let id: Int
    let name: String
    let path: String        // "Parent › Child" for nested jobs
    let shortCode: String
}

struct OpenTimesheet {
    let id: Int
    let jobcodeId: Int
    let start: Date
    let notes: String
    let customfields: [String: String]
}

/// A QuickBooks Time custom field on timesheets, e.g. "Service Item".
struct CustomField {
    let id: Int
    let name: String
    let required: Bool
}

struct CustomFieldItem {
    let id: Int
    let name: String
}

enum QBError: LocalizedError {
    case http(Int, String)
    case item(String)
    case unexpected(String)

    var errorDescription: String? {
        switch self {
        case .http(401, _): return "token expired or revoked (reconnect in the menu)"
        case .http(429, _): return "QuickBooks Time is rate-limiting, try again in a minute"
        case .http(let code, let msg): return "error \(code): \(msg)"
        case .item(let msg): return msg
        case .unexpected(let msg): return msg
        }
    }
}

struct QBTime {
    let token: String
    private static let base = URL(string: "https://rest.tsheets.com/api/v1/")!

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: date)   // e.g. 2026-12-04T10:23:00-05:00
    }

    static func parseISO(_ s: String) -> Date? {
        ISO8601DateFormatter().date(from: s)
    }

    private func call(_ method: String, _ path: String,
                      query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> [String: Any] {
        var comps = URLComponents(url: QBTime.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        guard (200..<300).contains(code) else {
            let msg = ((json["error"] as? [String: Any])?["message"] as? String)
                ?? HTTPURLResponse.localizedString(forStatusCode: code)
            throw QBError.http(code, msg)
        }
        return json
    }

    private func results(_ json: [String: Any], _ key: String) -> [[String: Any]] {
        let bucket = (json["results"] as? [String: Any])?[key] as? [String: Any] ?? [:]
        return bucket.values.compactMap { $0 as? [String: Any] }
    }

    private func int(_ v: Any?) -> Int? {
        if let n = v as? NSNumber { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    /// Each POST/PUT item carries its own status code; a 200 HTTP response can still hold a failed item.
    private func checkItem(_ item: [String: Any]?) throws -> [String: Any] {
        guard let item else { throw QBError.unexpected("QuickBooks Time returned no result") }
        let code = int(item["_status_code"]) ?? 200
        if !(200..<300).contains(code) {
            let msg = item["_status_message"] as? String ?? "error \(code)"
            let extra = item["_status_extra"] as? String ?? ""
            throw QBError.item(extra.isEmpty ? msg : "\(msg): \(extra)")
        }
        return item
    }

    /// The signed-in user. `isManager` comes from QuickBooks Time's own permissions (only shown to
    /// managers and admins), so nobody can make themselves an admin inside Beeline.
    func currentUser() async throws -> (id: Int, name: String, isManager: Bool) {
        let json = try await call("GET", "current_user")
        guard let u = results(json, "users").first, let id = int(u["id"]) else {
            throw QBError.unexpected("couldn't read the signed-in user")
        }
        let name = [u["first_name"] as? String, u["last_name"] as? String]
            .compactMap { $0 }.joined(separator: " ")
        let perms = u["permissions"] as? [String: Any] ?? [:]
        let isManager = ["admin", "status_box", "manage_timesheets", "approve_timesheets"]
            .contains { (perms[$0] as? Bool) == true }
        return (id, name.isEmpty ? "User \(id)" : name, isManager)
    }

    struct TeamMember {
        let id: Int
        let name: String
    }

    struct TeamClock {
        let userId: Int
        let jobPath: String
        let start: Date
        let notes: String
        let customfields: [String: String]
    }

    struct HistoryEntry: Identifiable {
        let id: Int
        let day: Date
        let start: Date?
        let end: Date?          // nil while still on the clock, or for manual entries
        let seconds: Int
        let jobPath: String
        let notes: String
        let customfields: [String: String]
        let manual: Bool
        var jobcodeId: Int = 0
    }

    /// One person's timesheets between two dates (inclusive), newest first.
    func timesheets(userId: Int, from: Date, to: Date) async throws -> [HistoryEntry] {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var jobs: [Int: (name: String, parent: Int)] = [:]
        var sheets: [[String: Any]] = []
        var page = 1
        var more = true
        while more && page <= 30 {
            let json = try await call("GET", "timesheets", query: [
                URLQueryItem(name: "user_ids", value: String(userId)),
                URLQueryItem(name: "start_date", value: df.string(from: from)),
                URLQueryItem(name: "end_date", value: df.string(from: to)),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "page", value: String(page))
            ])
            sheets += results(json, "timesheets")
            let supplemental = (json["supplemental_data"] as? [String: Any])?["jobcodes"] as? [String: Any] ?? [:]
            for value in supplemental.values {
                if let j = value as? [String: Any], let id = int(j["id"]) {
                    jobs[id] = (j["name"] as? String ?? "Job \(id)", int(j["parent_id"]) ?? 0)
                }
            }
            more = json["more"] as? Bool ?? false
            page += 1
        }
        func path(_ id: Int) -> String {
            var parts: [String] = []
            var cursor = id
            var steps = 0
            while let node = jobs[cursor], steps < 6 {
                parts.insert(node.name, at: 0)
                cursor = node.parent
                steps += 1
            }
            return parts.isEmpty ? "Job \(id)" : parts.joined(separator: " \u{203A} ")
        }
        var entries: [HistoryEntry] = []
        for t in sheets {
            guard let id = int(t["id"]) else { continue }
            let start = (t["start"] as? String).flatMap(QBTime.parseISO)
            let end = (t["end"] as? String).flatMap(QBTime.parseISO)
            let day = (t["date"] as? String).flatMap { df.date(from: $0) } ?? start ?? Date()
            var seconds = int(t["duration"]) ?? 0
            if end == nil, let start { seconds = max(seconds, Int(Date().timeIntervalSince(start))) }
            var cf: [String: String] = [:]
            for (k, v) in (t["customfields"] as? [String: Any]) ?? [:] {
                if let s = v as? String, !s.isEmpty { cf[k] = s } else if let n = v as? NSNumber { cf[k] = n.stringValue }
            }
            entries.append(HistoryEntry(id: id, day: day, start: start, end: end, seconds: seconds,
                                        jobPath: path(int(t["jobcode_id"]) ?? 0),
                                        notes: t["notes"] as? String ?? "", customfields: cf,
                                        manual: (t["type"] as? String) == "manual",
                                        jobcodeId: int(t["jobcode_id"]) ?? 0))
        }
        return entries.sorted { ($0.start ?? $0.day) > ($1.start ?? $1.day) }
    }

    /// Everyone active on the account that this signed-in manager can see.
    func activeUsers() async throws -> [TeamMember] {
        var members: [TeamMember] = []
        var page = 1
        var more = true
        while more && page <= 20 {
            let json = try await call("GET", "users", query: [
                URLQueryItem(name: "active", value: "yes"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "page", value: String(page))
            ])
            members += results(json, "users").compactMap { u in
                guard let id = int(u["id"]) else { return nil }
                let name = [u["first_name"] as? String, u["last_name"] as? String]
                    .compactMap { $0 }.joined(separator: " ")
                return TeamMember(id: id, name: name.isEmpty ? "User \(id)" : name)
            }
            more = json["more"] as? Bool ?? false
            page += 1
        }
        return members
    }

    /// Every open timesheet this manager can see, with job names from QuickBooks' supplemental data.
    func teamOpenTimesheets() async throws -> [TeamClock] {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var clocks: [TeamClock] = []
        var jobs: [Int: (name: String, parent: Int)] = [:]
        var page = 1
        var more = true
        var sheets: [[String: Any]] = []
        while more && page <= 20 {
            let json = try await call("GET", "timesheets", query: [
                URLQueryItem(name: "on_the_clock", value: "yes"),
                URLQueryItem(name: "start_date", value: df.string(from: Date().addingTimeInterval(-7 * 86400))),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "page", value: String(page))
            ])
            sheets += results(json, "timesheets")
            let supplemental = (json["supplemental_data"] as? [String: Any])?["jobcodes"] as? [String: Any] ?? [:]
            for value in supplemental.values {
                if let j = value as? [String: Any], let id = int(j["id"]) {
                    jobs[id] = (j["name"] as? String ?? "Job \(id)", int(j["parent_id"]) ?? 0)
                }
            }
            more = json["more"] as? Bool ?? false
            page += 1
        }
        func path(_ id: Int) -> String {
            var parts: [String] = []
            var cursor = id
            var steps = 0
            while let node = jobs[cursor], steps < 6 {
                parts.insert(node.name, at: 0)
                cursor = node.parent
                steps += 1
            }
            return parts.isEmpty ? "Job \(id)" : parts.joined(separator: " \u{203A} ")
        }
        for t in sheets where (t["end"] as? String ?? "").isEmpty {
            guard let uid = int(t["user_id"]), let job = int(t["jobcode_id"]),
                  let start = (t["start"] as? String).flatMap(QBTime.parseISO) else { continue }
            var cf: [String: String] = [:]
            for (k, v) in (t["customfields"] as? [String: Any]) ?? [:] {
                if let s = v as? String, !s.isEmpty { cf[k] = s } else if let n = v as? NSNumber { cf[k] = n.stringValue }
            }
            clocks.append(TeamClock(userId: uid, jobPath: path(job), start: start,
                                    notes: t["notes"] as? String ?? "", customfields: cf))
        }
        return clocks
    }

    /// Active regular jobcodes you can track time to (no sub-jobs underneath), with readable paths.
    func jobcodes() async throws -> [Jobcode] {
        var all: [[String: Any]] = []
        var page = 1
        var more = true
        while more && page <= 50 {
            let json = try await call("GET", "jobcodes", query: [
                URLQueryItem(name: "active", value: "yes"),
                URLQueryItem(name: "type", value: "regular"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "page", value: String(page))
            ])
            all += results(json, "jobcodes")
            more = json["more"] as? Bool ?? false
            page += 1
        }

        var byId: [Int: (name: String, parent: Int)] = [:]
        for j in all {
            if let id = int(j["id"]) {
                byId[id] = (j["name"] as? String ?? "Job \(id)", int(j["parent_id"]) ?? 0)
            }
        }
        func path(_ id: Int) -> String {
            var parts: [String] = []
            var cursor = id
            var guardCount = 0
            while let node = byId[cursor], guardCount < 6 {
                parts.insert(node.name, at: 0)
                cursor = node.parent
                guardCount += 1
            }
            return parts.joined(separator: " \u{203A} ")
        }

        return all.compactMap { j -> Jobcode? in
            guard let id = int(j["id"]), (j["has_children"] as? Bool) != true else { return nil }
            return Jobcode(id: id, name: j["name"] as? String ?? "Job \(id)", path: path(id),
                           shortCode: j["short_code"] as? String ?? "")
        }
        .sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
    }

    func openTimesheet(userId: Int) async throws -> OpenTimesheet? {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let startDate = df.string(from: Date().addingTimeInterval(-7 * 86400))
        let json = try await call("GET", "timesheets", query: [
            URLQueryItem(name: "user_ids", value: String(userId)),
            URLQueryItem(name: "on_the_clock", value: "yes"),
            URLQueryItem(name: "start_date", value: startDate)
        ])
        for t in results(json, "timesheets") where (t["end"] as? String ?? "").isEmpty {
            if let id = int(t["id"]), let job = int(t["jobcode_id"]),
               let start = (t["start"] as? String).flatMap(QBTime.parseISO) {
                var cf: [String: String] = [:]
                for (k, v) in (t["customfields"] as? [String: Any]) ?? [:] {
                    if let s = v as? String, !s.isEmpty { cf[k] = s } else if let n = v as? NSNumber { cf[k] = n.stringValue }
                }
                return OpenTimesheet(id: id, jobcodeId: job, start: start, notes: t["notes"] as? String ?? "", customfields: cf)
            }
        }
        return nil
    }

    func clockIn(userId: Int, jobcodeId: Int, at: Date, notes: String, customfields: [String: String] = [:]) async throws -> Int {
        var payload: [String: Any] = [
            "user_id": userId, "jobcode_id": jobcodeId, "type": "regular",
            "start": QBTime.iso(at), "end": "", "notes": notes
        ]
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("POST", "timesheets", body: ["data": [payload]])
        let item = try checkItem(results(json, "timesheets").first)
        guard let id = int(item["id"]) else { throw QBError.unexpected("clock-in saved without an id") }
        return id
    }

    func clockOut(timesheetId: Int, at: Date, notes: String, customfields: [String: String] = [:]) async throws {
        var payload: [String: Any] = ["id": timesheetId, "end": QBTime.iso(at), "notes": notes]
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("PUT", "timesheets", body: ["data": [payload]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    func updateCustomFields(timesheetId: Int, customfields: [String: String]) async throws {
        let json = try await call("PUT", "timesheets", body: ["data": [[
            "id": timesheetId, "customfields": customfields
        ]]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    /// The timesheet custom field that holds the QuickBooks service item, if this account has one.
    func serviceItemField() async throws -> CustomField? {
        let json = try await call("GET", "customfields", query: [
            URLQueryItem(name: "active", value: "yes"),
            URLQueryItem(name: "applies_to", value: "timesheet"),
            URLQueryItem(name: "limit", value: "200")
        ])
        let fields = results(json, "customfields").compactMap { f -> CustomField? in
            guard let id = int(f["id"]), (f["type"] as? String ?? "managed-list") == "managed-list" else { return nil }
            return CustomField(id: id, name: f["name"] as? String ?? "Service Item", required: (f["required"] as? Bool) ?? false)
        }
        return fields.first { $0.name.lowercased().contains("service item") }
            ?? fields.first { $0.name.lowercased().contains("service") }
    }

    func customFieldItems(fieldId: Int) async throws -> [CustomFieldItem] {
        var items: [CustomFieldItem] = []
        var page = 1
        var more = true
        while more && page <= 20 {
            let json = try await call("GET", "customfielditems", query: [
                URLQueryItem(name: "customfield_id", value: String(fieldId)),
                URLQueryItem(name: "active", value: "yes"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "page", value: String(page))
            ])
            items += results(json, "customfielditems").compactMap { i in
                guard let id = int(i["id"]), let name = i["name"] as? String, !name.isEmpty else { return nil }
                return CustomFieldItem(id: id, name: name)
            }
            more = json["more"] as? Bool ?? false
            page += 1
        }
        return items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Item ids allowed for one job, if the account limits items per job; nil means no limit.
    func allowedItemIds(fieldId: Int, jobcodeId: Int) async throws -> Set<Int>? {
        let json = try await call("GET", "customfielditem_jobcode_filters", query: [
            URLQueryItem(name: "jobcode_ids", value: String(jobcodeId))
        ])
        for f in results(json, "customfielditem_jobcode_filters") where int(f["id"]) == jobcodeId {
            let map = f["filtered_customfielditems"] as? [String: Any] ?? [:]
            if let ids = map[String(fieldId)] as? [Any] {
                let set = Set(ids.compactMap { int($0) })
                return set.isEmpty ? nil : set
            }
        }
        return nil
    }

    /// Moves the start time of a timesheet (for example, you arrived at 7:30 but clocked in at 7:47).
    func updateStart(timesheetId: Int, start: Date, customfields: [String: String] = [:]) async throws {
        var payload: [String: Any] = ["id": timesheetId, "start": QBTime.iso(start), "end": ""]
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("PUT", "timesheets", body: ["data": [payload]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    /// Adds a finished timesheet (used only to put back one Beeline removed, if a time fix fails).
    func createTimesheet(userId: Int, jobcodeId: Int, start: Date, end: Date, notes: String,
                         customfields: [String: String] = [:]) async throws {
        var payload: [String: Any] = [
            "user_id": userId, "jobcode_id": jobcodeId, "type": "regular",
            "start": QBTime.iso(start), "end": QBTime.iso(end), "notes": notes
        ]
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("POST", "timesheets", body: ["data": [payload]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    /// Deletes one timesheet (used only to re-create the current one at a corrected start time).
    func deleteTimesheet(id: Int) async throws {
        let json = try await call("DELETE", "timesheets", query: [URLQueryItem(name: "ids", value: String(id))])
        if let first = results(json, "timesheets").first { _ = try checkItem(first) }
    }

    /// Changes a timesheet's clock-in and/or clock-out time (admins editing a timesheet from the Team view).
    func updateTimes(timesheetId: Int, start: Date?, end: Date?, customfields: [String: String] = [:]) async throws {
        var payload: [String: Any] = ["id": timesheetId]
        if let start { payload["start"] = QBTime.iso(start) }
        if let end { payload["end"] = QBTime.iso(end) }
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("PUT", "timesheets", body: ["data": [payload]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    /// Moves the end time of a finished timesheet (the other side of a switch).
    func updateEnd(timesheetId: Int, end: Date, customfields: [String: String] = [:]) async throws {
        var payload: [String: Any] = ["id": timesheetId, "end": QBTime.iso(end)]
        if !customfields.isEmpty { payload["customfields"] = customfields }
        let json = try await call("PUT", "timesheets", body: ["data": [payload]])
        _ = try checkItem(results(json, "timesheets").first)
    }

    func updateNotes(timesheetId: Int, notes: String) async throws {
        let json = try await call("PUT", "timesheets", body: ["data": [[
            "id": timesheetId, "notes": notes
        ]]])
        _ = try checkItem(results(json, "timesheets").first)
    }
}

// MARK: - Keychain (token never written to a file)

enum Keychain {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.socialbeewv.beeline",
        kSecAttrAccount as String: "qbtime-token"
    ]

    static func save(_ token: String) {
        delete()
        var q = base
        q[kSecValueData as String] = Data(token.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read() -> String? {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
    }

    static func saveCredentials(_ c: Credentials) {
        if let data = try? JSONEncoder().encode(c), let s = String(data: data, encoding: .utf8) { save(s) }
    }

    /// Reads saved credentials; a plain token from Beeline 0.2-0.4 is treated as an API token.
    static func loadCredentials() -> Credentials? {
        guard let s = read(), !s.isEmpty else { return nil }
        if let data = s.data(using: .utf8), let c = try? JSONDecoder().decode(Credentials.self, from: data) { return c }
        return Credentials(kind: "token", access: s, refresh: nil, expires: nil)
    }
}
