import Foundation

/// One client Beeline can recognize. `abbr` is the post-naming prefix ("AD" in "AD: Post 1").
/// `keywords` are plain words or phrases that show up in window titles, URLs or file paths.
struct ClientDef: Codable {
    var name: String
    var abbr: String?
    var keywords: [String]
    /// Optional: the QuickBooks Time job name to clock into, if it differs from `name`.
    var qbName: String?

    init(name: String, abbr: String?, keywords: [String], qbName: String? = nil) {
        self.name = name
        self.abbr = abbr
        self.keywords = keywords
        self.qbName = qbName
    }
}

struct BeelineConfig: Codable {
    /// How long a new client must stay on screen before Beeline asks (seconds).
    var sensitivitySeconds: Double
    /// Minutes without mouse/keyboard before time is marked as away.
    var idleMinutes: Double
    /// "panel" = large floating card at the top of the screen. "fullscreen" = dims the whole screen.
    var promptStyle: String
    /// Apps that never count as client work (exact app names as shown in the Dock).
    var ignoreApps: [String]
    var clients: [ClientDef]
    /// Task types offered in the widget's Task menu (saved to the timesheet notes as "[Task]").
    var tasks: [String]?

    static let defaultTasks = ["Graphics", "Video editing", "Captions & copy", "Scheduling",
                               "Photo/video shoot", "Client meeting", "Strategy & planning", "Admin"]
    var taskTypes: [String] { (tasks?.isEmpty == false ? tasks : nil) ?? BeelineConfig.defaultTasks }

    static let starter = BeelineConfig(
        sensitivitySeconds: 120,
        idleMinutes: 5,
        promptStyle: "panel",
        ignoreApps: ["Spotify", "Music", "System Settings", "Activity Monitor", "loginwindow", "ScreenSaverEngine"],
        // No client names ship in the code. Each Mac builds its list from its own QuickBooks Time jobs,
        // and anyone can add nicknames or folder keywords in clients.json.
        clients: [
        ],
        tasks: BeelineConfig.defaultTasks
    )
}

enum Paths {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beeline", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    static let config = dir.appendingPathComponent("clients.json")
    static let activity = dir.appendingPathComponent("activity.csv")
    static let prompts = dir.appendingPathComponent("prompts.csv")
}

/// Loads clients.json, writing the starter file on first run.
/// Returns an error message instead of failing silently when the file can't be read.
func loadConfig() -> (BeelineConfig, String?) {
    let fm = FileManager.default
    if !fm.fileExists(atPath: Paths.config.path) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        do {
            try enc.encode(BeelineConfig.starter).write(to: Paths.config)
        } catch {
            return (.starter, "couldn't write clients.json: \(error.localizedDescription)")
        }
        return (.starter, nil)
    }
    do {
        let data = try Data(contentsOf: Paths.config)
        return (try JSONDecoder().decode(BeelineConfig.self, from: data), nil)
    } catch {
        return (.starter, "clients.json has a typo, using starter list (\(error.localizedDescription))")
    }
}
