import AppKit
import ApplicationServices
import Combine
import ServiceManagement

/// Beeline: menu-bar icon + always-on-top clock widget + client-switch detection.
/// When QuickBooks Time is connected, every clock action is written to QB Time.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var config = BeelineConfig.starter
    private var configError: String?
    private var matcher = Matcher(clients: [])
    private let prompt = PromptController()
    private let clock = ClockController()
    private let widget = WidgetController()
    private let updater = Updater()
    private let auth = AuthController()
    private let preferences = PreferencesController()
    private let notice = NoticeController()
    private var clientWatch: AnyCancellable?
    private lazy var team = TeamController(clock: clock)
    private lazy var teamWindow = TeamWindowController(team: team)
    private var reminderTimer: Timer?
    private lazy var reminders = Reminders(
        clock: clock, notice: notice,
        openPicker: { [weak self] in
            guard let self else { return }
            if !self.widget.isShowing { self.toggleWidget() }
            self.clock.pickerRequest += 1
        },
        isBusyElsewhere: { [weak self] in self?.prompt.isShowing ?? false })
    private var updateTimer: Timer?
    private var axWatch: Timer?
    private var detectTimer: Timer?
    private var syncTimer: Timer?

    // What's on screen
    private var last: Snapshot?
    private var lastMatch: Match?

    // Detection state
    private var candidate: ClientDef?
    private var candidateSince: Date?
    private var candidateLastSeen: Date?
    private var candidateEvidence = ""
    private var suppressed: String?          // answered "Not a switch" while on the current client
    private var lastCurrentKey: String?
    private var pausedUntil: Date?
    private var idleStart: Date?
    private var counts: [String: Int] = [:]
    private var detectionClients: [ClientDef] = []
    private var lastOptionCount = -1

    /// A sighting gap longer than this restarts the wait, so a quick glance doesn't trigger a prompt later.
    private let candidateGap: TimeInterval = 45

    private lazy var activityLog = CSVLog(
        url: Paths.activity,
        header: "time,app,window_title,url,document,detected_client,score,confident")
    private lazy var promptLog = CSVLog(
        url: Paths.prompts,
        header: "answered_at,switch_detected_at,detected_client,evidence,answer,chosen_client,previous_client")

    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }()
    private let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()

    // MARK: - Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A reminder is about your clock, so once you switch clients, clock in or clock out, it goes away.
        clientWatch = clock.$current
            .map { $0?.key }
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor in self?.notice.close() } }
        // Close any older copy still running (for example, right after an update).
        if let id = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            others.forEach { $0.terminate() }
            if !others.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
                }
            }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        reloadConfig()
        clock.onChange = { [weak self] in self?.clockChanged() }

        // Accessibility (needed to read window titles): check quietly first. macOS's own prompt only
        // shows when permission is actually missing, and at most once per version of Beeline.
        if !AXIsProcessTrusted() {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            if UserDefaults.standard.string(forKey: "axPromptedForBuild") != version {
                UserDefaults.standard.set(version, forKey: "axPromptedForBuild")
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
            // Notice the moment it's switched on, without needing a restart.
            axWatch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                Task { @MainActor in
                    self?.axWatch = nil
                    self?.rebuildMatcher()
                    self?.clock.objectWillChange.send()
                }
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)

        detectTimer = Timer.scheduledTimer(timeInterval: 2, target: self, selector: #selector(detectFired),
                                           userInfo: nil, repeats: true)
        syncTimer = Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(syncFired),
                                         userInfo: nil, repeats: true)

        reminderTimer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(reminderFired),
                                             userInfo: nil, repeats: true)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(macWentAway(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(macWentAway(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(self, selector: #selector(macWentAway(_:)), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        dnc.addObserver(self, selector: #selector(macCameBack(_:)), name: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil)

        updateTimer = Timer.scheduledTimer(timeInterval: 6 * 3600, target: self, selector: #selector(updateCheckFired),
                                           userInfo: nil, repeats: true)

        if !UserDefaults.standard.bool(forKey: "widgetHidden") { showWidget() }
        Task {
            await clock.connectFromKeychain()
            await updater.check(userInitiated: false)
        }
        updateTitle()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self else { return }
            self.offerStartAtLogin()
            // Every Mac connects its own QuickBooks Time account: ask whenever this one isn't connected.
            if !self.clock.isConnected { self.openPreferences() }
        }
    }

    @objc private func reminderFired() { reminders.tick() }
    @objc private func macWentAway(_ n: Notification) { reminders.awayBegan(at: Date()) }
    @objc private func macCameBack(_ n: Notification) { reminders.awayEnded() }

    @objc private func updateCheckFired() { Task { await updater.check(userInitiated: false) } }

    /// Asks once whether Beeline should open by itself every time the Mac starts or restarts.
    private func offerStartAtLogin() {
        let service = SMAppService.mainApp
        guard service.status != .enabled, !UserDefaults.standard.bool(forKey: "askedStartAtLogin") else { return }
        UserDefaults.standard.set(true, forKey: "askedStartAtLogin")
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Start Beeline automatically?"
        alert.informativeText = "Beeline will open on its own whenever your Mac starts or restarts, so the clock widget is always there. You can change this anytime in Beeline Preferences."
        alert.addButton(withTitle: "Yes, start automatically")
        alert.addButton(withTitle: "Not now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try service.register()
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    @objc private func appChanged(_ notification: Notification) { tick() }
    @objc private func detectFired() { tick() }
    @objc private func syncFired() { Task { await clock.refresh() } }

    private func reloadConfig() {
        let (c, error) = loadConfig()
        config = c
        configError = error
        clock.configure(localClients: c.clients, taskTypes: c.taskTypes)
        rebuildMatcher()
    }

    /// Clients to detect: the ones in clients.json, plus every QuickBooks Time client not already listed.
    private func rebuildMatcher() {
        // Signed out: detect nothing and show no client names.
        guard clock.isConnected else {
            matcher = Matcher(clients: [])
            detectionClients = []
            candidate = nil
            lastMatch = nil
            return
        }
        // Only keep clients.json entries that match a job in this person's QuickBooks Time.
        var defs = config.clients.filter { clock.option(for: $0) != nil }
        let listed = Set(defs.map { $0.name.lowercased() })
        var seen = Set<String>()
        for o in clock.options where !listed.contains(o.client.lowercased()) && !seen.contains(o.client) {
            seen.insert(o.client)
            defs.append(ClientDef(name: o.client, abbr: o.shortCode.isEmpty ? nil : o.shortCode, keywords: []))
        }
        matcher = Matcher(clients: defs)
        detectionClients = defs
    }

    private func clockChanged() {
        if clock.options.count != lastOptionCount {
            lastOptionCount = clock.options.count
            rebuildMatcher()
        }
        if clock.current?.key != lastCurrentKey {
            lastCurrentKey = clock.current?.key
            reminders.noteSwitch()
            suppressed = nil
            candidate = nil
        }
        updateTitle()
    }

    private func showWidget() {
        widget.show(
            clock: clock,
            updater: updater,
            onPick: { [weak self] option in
                guard let self else { return }
                self.promptLog.append([self.iso.string(from: Date()), "", "", "widget", "manual", option.name, self.clock.current?.name ?? ""])
                // A task picked before clocking in carries into the clock-in.
                let carry = self.clock.current == nil ? self.clock.task : nil
                let at = self.clock.takeClockInStart()
                Task { await self.clock.switchTo(option, task: carry, at: at) }
            },
            onClockOut: { [weak self] in
                guard let self else { return }
                Task { await self.clock.clockOut() }
            },
            onRetry: { [weak self] in
                guard let self else { return }
                Task { await self.clock.retry() }
            },
            onOpenAccessibility: { [weak self] in self?.openAccessibility() })
    }

    // MARK: - Detection loop

    private func tick() {
        if let p = pausedUntil {
            if p > Date() { return }
            pausedUntil = nil
        }

        // Away from the Mac?
        let idleSeconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        if idleSeconds > config.idleMinutes * 60 {
            if idleStart == nil {
                let start = Date().addingTimeInterval(-idleSeconds)
                idleStart = start
                reminders.awayBegan(at: start)
                activityLog.append([iso.string(from: start), "AWAY START", "", "", "", "", "", ""])
            }
            updateTitle()
            return
        }
        if let start = idleStart {
            let minutes = Int(Date().timeIntervalSince(start) / 60)
            activityLog.append([iso.string(from: Date()), "AWAY END", "away \(minutes) min", "", "", "", "", ""])
            idleStart = nil
            reminders.awayEnded()
            updateTitle()
        }

        guard var snap = Probe.current() else { return }
        if config.ignoreApps.contains(snap.app) || snap.bundleID == Bundle.main.bundleIdentifier { return }

        var isPrivate = false
        if snap.url == "PRIVATE" {
            isPrivate = true
            snap.title = "(private window)"
            snap.url = ""
        }
        let m = isPrivate ? nil : matcher.match(snap.text)

        if snap != last {
            last = snap
            activityLog.append([
                iso.string(from: Date()), snap.app, snap.title, snap.url, snap.document,
                m?.client.name ?? "", m.map { String($0.score) } ?? "", m.map { $0.confident ? "yes" : "no" } ?? ""
            ])
        }
        lastMatch = m
        evaluate(m, snap)
    }

    private func isCurrent(_ def: ClientDef) -> Bool {
        guard let cur = clock.current else { return false }
        if let opt = clock.option(for: def) { return opt.key == cur.key }
        return cur.name.localizedCaseInsensitiveContains(def.name)
    }

    private func evaluate(_ m: Match?, _ snap: Snapshot) {
        guard let m, m.confident, !prompt.isShowing, !clock.busy else { return }
        let now = Date()

        if isCurrent(m.client) { candidate = nil; return }
        if m.client.name == suppressed { return }
        if let opt = clock.option(for: m.client), clock.hiddenClients.contains(opt.client) { return }

        let gapTooLong = candidateLastSeen.map { now.timeIntervalSince($0) > candidateGap } ?? true
        if candidate?.name != m.client.name || gapTooLong {
            candidate = m.client
            candidateSince = now
            let shortTitle = String(snap.title.prefix(60))
            candidateEvidence = shortTitle.isEmpty ? "\(snap.app) (\(m.evidence))" : "\(snap.app): \u{201C}\(shortTitle)\u{201D}"
        }
        candidateLastSeen = now

        guard let since = candidateSince, now.timeIntervalSince(since) >= config.sensitivitySeconds else { return }
        showPrompt(for: m.client, since: since, isTest: false)
    }

    // MARK: - Prompt

    private func showPrompt(for client: ClientDef, since: Date, isTest: Bool) {
        let target = clock.option(for: client)
        let others = clock.visibleOptions.map(\.name).filter { $0 != target?.name }
        let detail = "Since \(clockFormat.string(from: since)) \u{00B7} \(candidateEvidence)"
        let footnote: String
        if isTest {
            footnote = "Test prompt: answers here don't change your clock."
        } else if clock.isConnected {
            footnote = "Yes switches you in QuickBooks Time, starting \(clockFormat.string(from: since))."
        } else {
            footnote = "Local only: connect QuickBooks Time from the menu bar to save switches."
        }
        let previous = clock.current?.name ?? ""
        prompt.show(
            clientName: target?.name ?? client.name, detail: detail, others: others,
            fullscreen: config.promptStyle == "fullscreen", footnote: footnote,
            onYes: { [weak self] in
                self?.answer("yes", detected: client, chosen: target?.name ?? client.name, since: since, previous: previous, isTest: isTest)
            },
            onPick: { [weak self] name in
                self?.answer("different", detected: client, chosen: name, since: since, previous: previous, isTest: isTest)
            },
            onNo: { [weak self] in
                self?.answer("not_a_switch", detected: client, chosen: previous, since: since, previous: previous, isTest: isTest)
            })
    }

    private func answer(_ answer: String, detected: ClientDef, chosen: String, since: Date, previous: String, isTest: Bool) {
        promptLog.append([
            iso.string(from: Date()), iso.string(from: since), detected.name, candidateEvidence,
            isTest ? "test_" + answer : answer, chosen, previous
        ])
        candidate = nil
        candidateLastSeen = nil
        if isTest { return }

        counts[answer, default: 0] += 1
        switch answer {
        case "yes":
            if let option = clock.option(for: detected) {
                Task { await clock.switchTo(option, at: since) }
            } else {
                clock.error = "No QuickBooks Time job matches \(detected.name). Add \"qbName\" for it in clients.json."
            }
        case "different":
            if let option = clock.options.first(where: { $0.name == chosen }) {
                Task { await clock.switchTo(option, at: since) }
            }
        default:
            suppressed = detected.name
        }
    }

    // MARK: - Menu bar

    private func shortName(_ o: ClientOption) -> String {
        if !o.shortCode.isEmpty { return o.shortCode }
        if let def = config.clients.first(where: { clock.option(for: $0)?.key == o.key }), let a = def.abbr { return a }
        let leaf = o.name.components(separatedBy: " \u{203A} ").last ?? o.name
        return String(leaf.prefix(14))
    }

    private func updateTitle() {
        guard let button = statusItem.button else { return }
        if let gold = Bundle.main.image(forResource: "MenuIcon") {
            gold.isTemplate = false
            gold.size = NSSize(width: 18, height: 18)
            button.image = gold
        } else {
            let image = NSImage(systemSymbolName: "hexagon.fill", accessibilityDescription: "Beeline")
            image?.isTemplate = true
            button.image = image
        }
        button.imagePosition = .imageLeading
        if clock.error != nil {
            button.title = " !"
        } else if pausedUntil != nil {
            button.title = " paused"
        } else if idleStart != nil {
            button.title = " away"
        } else if let c = clock.current {
            button.title = " " + shortName(c)
        } else {
            button.title = " \u{2014}"
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        if let user = clock.connectedUser {
            info(menu, "QuickBooks Time: connected as \(user)")
        } else {
            info(menu, "QuickBooks Time: not connected (local tracking only)")
        }
        if let e = clock.error { info(menu, "\u{26A0}\u{FE0E} \(e)") }
        if let e = configError { info(menu, "\u{26A0}\u{FE0E} \(e)") }
        if !AXIsProcessTrusted() {
            add(menu, "Turn on Accessibility for Beeline\u{2026}", #selector(openAccessibility))
        }
        menu.addItem(.separator())

        let sinceText = clock.since.map { " since \(clockFormat.string(from: $0))" } ?? ""
        info(menu, "On: \(clock.current?.name ?? "not clocked in")\(sinceText)")

        let switchItem = NSMenuItem(title: clock.current == nil ? "Clock in to" : "Switch to", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for o in clock.visibleOptions {
            let item = NSMenuItem(title: o.name, action: #selector(pickClient(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = o.key
            item.state = (o.key == clock.current?.key) ? .on : .off
            sub.addItem(item)
        }
        switchItem.submenu = sub
        menu.addItem(switchItem)
        if clock.current != nil { add(menu, "Clock out", #selector(clockOutNow)) }
        add(menu, widget.isShowing ? "Hide desktop widget" : "Show desktop widget", #selector(toggleWidget))
        if clock.isManager {
            add(menu, "Team view\u{2026}", #selector(openTeam))
            add(menu, "Manage service items\u{2026}", #selector(openServiceItems))
        }
        add(menu, "Time report\u{2026}", #selector(openReport))
        menu.addItem(.separator())

        if let s = last {
            let title = s.title.isEmpty ? "" : " \u{2014} \(s.title.prefix(50))"
            info(menu, "Seeing: \(s.app)\(title)")
        }
        if let m = lastMatch {
            info(menu, "Detected: \(m.client.name) (\(m.confident ? "confident" : "unsure"), matched \u{201C}\(m.evidence)\u{201D})")
        } else {
            info(menu, "Detected: no client")
        }
        if let c = candidate, let s = candidateSince {
            info(menu, "Will ask about \(c.name) (seen since \(clockFormat.string(from: s)))")
        }
        info(menu, "Answers since launch: \(counts["yes", default: 0]) yes \u{00B7} \(counts["different", default: 0]) different \u{00B7} \(counts["not_a_switch", default: 0]) not a switch")
        add(menu, "Show a test prompt", #selector(testPrompt))
        menu.addItem(.separator())

        if clock.isConnected {
            add(menu, "Refresh from QuickBooks Time", #selector(refreshNow))
        }
        add(menu, pausedUntil == nil ? "Pause detection for 1 hour" : "Resume detection", #selector(togglePause))
        add(menu, "Preferences\u{2026}", #selector(openPreferences), key: ",")
        if let r = updater.available {
            add(menu, "Update to Beeline \(r.version)\u{2026}", #selector(updateNow))
        }
        menu.addItem(.separator())
        add(menu, "Quit Beeline", #selector(quit), key: "q")
    }

    private func info(_ menu: NSMenu, _ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    // MARK: - Menu actions

    @objc private func pickClient(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String,
              let option = clock.options.first(where: { $0.key == key }) else { return }
        promptLog.append([iso.string(from: Date()), "", "", "menu", "manual", option.name, clock.current?.name ?? ""])
        if clock.overnightNeedsFix, !widget.isShowing { toggleWidget() }
        Task { await clock.switchTo(option) }
    }

    @objc private func clockOutNow() {
        // Left on overnight: the widget asks when they actually stopped instead of using "now".
        if clock.overnightNeedsFix {
            if !widget.isShowing { toggleWidget() }
            return
        }
        Task { await clock.clockOut() }
    }

    @objc private func openTeam() { teamWindow.show() }

    /// Opens the admin service item manager (in the Beeline web app, connected to QuickBooks Online).
    @objc private func openServiceItems() { openWebApp("items") }

    private func openWebApp(_ screen: String) {
        guard let base = AuthRelay.baseURL,
              let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/app/#" + screen) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Opens the printable time report (the Beeline web app) in the default browser.
    @objc private func openReport() {
        guard let base = AuthRelay.baseURL,
              let url = URL(string: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/app/#report") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func checkUpdates() { Task { await updater.check(userInitiated: true) } }

    @objc private func updateNow() { updater.promptInstall() }

    @objc func toggleWidget() {
        if widget.isShowing {
            widget.hide()
            UserDefaults.standard.set(true, forKey: "widgetHidden")
        } else {
            showWidget()
            UserDefaults.standard.set(false, forKey: "widgetHidden")
        }
    }

    @objc func openPreferences() {
        let view = PreferencesView(
            clock: clock, auth: auth, updater: updater,
            onSignIn: { [weak self] in
                guard let self else { return }
                Task {
                    if !self.auth.relayReady { await self.updater.check(userInitiated: false) }
                    if let c = await self.auth.signIn() { await self.clock.connect(credentials: c, save: true) }
                }
            },
            onUseToken: { [weak self] token in
                guard let self else { return }
                Task { await self.clock.connect(token: token, save: true) }
            },
            onDisconnect: { [weak self] in self?.clock.disconnect() },
            isWidgetShown: { [weak self] in self?.widget.isShowing ?? false },
            onSetWidget: { [weak self] show in
                guard let self, show != self.widget.isShowing else { return }
                self.toggleWidget()
            },
            onEditClients: { [weak self] in self?.openConfig() },
            onReloadClients: { [weak self] in self?.reload() },
            onOpenLogs: { [weak self] in self?.openFolder() },
            onOpenAccessibility: { [weak self] in self?.openAccessibility() },
            onResetWidgetPosition: { [weak self] in
                guard let self else { return }
                if !self.widget.isShowing { self.toggleWidget() }
                self.widget.resetPosition()
            })
        preferences.show(view)
    }

    @objc private func disconnectQB() { clock.disconnect() }

    @objc private func refreshNow() { Task { await clock.refresh() } }

    @objc private func testPrompt() {
        guard let client = detectionClients.first(where: { !isCurrent($0) }) ?? detectionClients.first else { return }
        candidateEvidence = "test prompt from the menu"
        showPrompt(for: client, since: Date(), isTest: true)
    }

    @objc func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func openConfig() {
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([Paths.config], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func reload() { reloadConfig(); updateTitle() }

    @objc func openFolder() { NSWorkspace.shared.open(Paths.dir) }

    @objc private func togglePause() {
        pausedUntil = pausedUntil == nil ? Date().addingTimeInterval(3600) : nil
        if pausedUntil != nil { prompt.close() }
        updateTitle()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
