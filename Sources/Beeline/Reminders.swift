import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Settings

/// Each person's reminder choices (Preferences > Reminders). Stored on this Mac.
@MainActor
final class ReminderSettings: ObservableObject {
    static let shared = ReminderSettings()

    @Published var morningEnabled: Bool { didSet { save("morningEnabled", morningEnabled) } }
    /// Minutes after midnight, e.g. 525 = 8:45 AM.
    @Published var morningMinutes: Int { didSet { save("morningMinutes", morningMinutes) } }
    @Published var weekdaysOnly: Bool { didSet { save("weekdaysOnly", weekdaysOnly) } }
    @Published var wakeEnabled: Bool { didSet { save("wakeEnabled", wakeEnabled) } }
    @Published var checkInEnabled: Bool { didSet { save("checkInEnabled", checkInEnabled) } }
    @Published var checkInMinutes: Int { didSet { save("checkInMinutes", checkInMinutes) } }
    @Published var endEnabled: Bool { didSet { save("endEnabled", endEnabled) } }
    @Published var endMinutes: Int { didSet { save("endMinutes", endMinutes) } }
    @Published var awayEnabled: Bool { didSet { save("awayEnabled", awayEnabled) } }
    @Published var awayMinutes: Int { didSet { save("awayMinutes", awayMinutes) } }
    @Published var activeEnabled: Bool { didSet { save("activeEnabled", activeEnabled) } }
    @Published var activeMinutes: Int { didSet { save("activeMinutes", activeMinutes) } }

    private init() {
        let d = UserDefaults.standard
        func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: "rem." + k) == nil ? def : d.bool(forKey: "rem." + k) }
        func int(_ k: String, _ def: Int) -> Int { d.object(forKey: "rem." + k) == nil ? def : d.integer(forKey: "rem." + k) }
        morningEnabled = bool("morningEnabled", true)
        morningMinutes = int("morningMinutes", 8 * 60 + 45)
        weekdaysOnly = bool("weekdaysOnly", true)
        wakeEnabled = bool("wakeEnabled", true)
        checkInEnabled = bool("checkInEnabled", false)
        checkInMinutes = int("checkInMinutes", 60)
        endEnabled = bool("endEnabled", true)
        endMinutes = int("endMinutes", 17 * 60 + 30)
        awayEnabled = bool("awayEnabled", true)
        awayMinutes = int("awayMinutes", 10)
        activeEnabled = bool("activeEnabled", true)
        activeMinutes = int("activeMinutes", 5)
    }

    private func save(_ key: String, _ value: Any) {
        UserDefaults.standard.set(value, forKey: "rem." + key)
    }

    /// A Date for today at the given minutes, for the Preferences time pickers.
    static func date(fromMinutes m: Int) -> Date {
        Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
    }

    static func minutes(from date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }
}

// MARK: - Reminder card

struct NoticeButton {
    let title: String
    let action: () -> Void
}

struct NoticeView: View {
    let title: String
    let message: String
    let buttons: [NoticeButton]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("BEELINE")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(beeGold)
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
            }
            Text(title).font(.system(size: 18, weight: .bold))
            if !message.isEmpty {
                Text(message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if buttons.count > 2, let first = buttons.first {
                Button(first.title, action: first.action).buttonStyle(.borderedProminent).controlSize(.large)
                HStack(spacing: 8) {
                    ForEach(Array(buttons.dropFirst().enumerated()), id: \.offset) { _, b in
                        Button(b.title, action: b.action).controlSize(.large)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(Array(buttons.enumerated()), id: \.offset) { index, b in
                        if index == 0 {
                            Button(b.title, action: b.action).buttonStyle(.borderedProminent).controlSize(.large)
                        } else {
                            Button(b.title, action: b.action).controlSize(.large)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(beeGold.opacity(0.45), lineWidth: 1))
        .tint(beeGold)
        // Clicking anywhere on the card (outside its buttons) dismisses it.
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture { onClose() }
    }
}

/// Shows one reminder card at a time near the top of the screen, above every app.
@MainActor
final class NoticeController {
    private var panel: KeyPanel?
    private var dismissTask: Task<Void, Never>?

    var isShowing: Bool { panel != nil }

    func show(title: String, message: String, buttons: [NoticeButton], autoDismissAfter seconds: Double? = nil) {
        close()
        // Every button also closes the card.
        let wrapped = buttons.map { b in
            NoticeButton(title: b.title) { [weak self] in
                b.action()
                Task { @MainActor in self?.close() }
            }
        }
        let view = NoticeView(title: title, message: message, buttons: wrapped,
                              onClose: { [weak self] in Task { @MainActor in self?.close() } })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let p = KeyPanel(contentRect: NSRect(x: vf.midX - size.width / 2, y: vf.maxY - size.height - 20,
                                             width: size.width, height: size.height),
                         styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.contentView = host
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.orderFrontRegardless()
        panel = p
        if let seconds {
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !Task.isCancelled { self?.close() }
            }
        }
    }

    func close() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

// MARK: - Reminder logic

/// Morning clock-in, wake-up check, "still on this client?" check-ins, end-of-day catch, and the away-time fix.
@MainActor
final class Reminders {
    private let clock: ClockController
    private let settings = ReminderSettings.shared
    private let notice: NoticeController
    private let openPicker: () -> Void
    private let isBusyElsewhere: () -> Bool

    private var lastMorningDay = ""
    private var morningSnoozeUntil: Date?
    private var dayOff = ""
    /// The day the "still clocked in since yesterday" card was last handled.
    private var overnightHandledDay = ""
    private var lastCheckIn = Date()
    private var lastEndDay = ""
    private var endSnoozeUntil: Date?
    private var awayStart: Date?
    /// When the person started using the Mac without being clocked in (reset by a break or a clock-in).
    private var activeSince: Date?
    private var activeSnoozeUntil: Date?

    private let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private let clockFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()

    init(clock: ClockController, notice: NoticeController,
         openPicker: @escaping () -> Void, isBusyElsewhere: @escaping () -> Bool) {
        self.clock = clock
        self.notice = notice
        self.openPicker = openPicker
        self.isBusyElsewhere = isBusyElsewhere
    }

    private var idleSeconds: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
    }

    private func isWorkday(_ date: Date) -> Bool {
        guard settings.weekdaysOnly else { return true }
        let weekday = Calendar.current.component(.weekday, from: date)   // 1 = Sunday, 7 = Saturday
        return weekday != 1 && weekday != 7
    }

    /// Clock-switching resets the check-in timer.
    func noteSwitch() { lastCheckIn = Date() }

    /// Called every 30 seconds.
    func tick(_ now: Date = Date()) {
        guard clock.isConnected else { activeSince = nil; return }
        let idle = idleSeconds
        // Track steady use of the Mac while not clocked in. A 5-minute break starts the count over.
        if clock.current != nil || clock.pendingSwitch != nil || idle >= 300 {
            activeSince = nil
        } else if activeSince == nil, idle < 60 {
            activeSince = now.addingTimeInterval(-idle)
        }
        guard !notice.isShowing, !isBusyElsewhere(), idle < 120 else { return }
        let today = dayFormat.string(from: now)
        let minutes = ReminderSettings.minutes(from: now)

        // Left on the clock since an earlier day (forgot to clock out): offer to end it when they stopped.
        if let since = clock.since, clock.current != nil, since < Calendar.current.startOfDay(for: now),
           overnightHandledDay != today {
            showOvernight(since: since, today: today)
            return
        }

        // "Are you clocked in?" after a few minutes of use without being clocked in.
        if settings.activeEnabled, clock.current == nil, clock.pendingSwitch == nil, let start = activeSince,
           isWorkday(now), dayOff != today, minutes >= 5 * 60,
           !(settings.endEnabled && minutes >= settings.endMinutes),
           now.timeIntervalSince(start) >= Double(settings.activeMinutes * 60),
           activeSnoozeUntil.map({ now >= $0 }) ?? true {
            showAreYouClockedIn(since: start, today: today, now: now)
            return
        }

        // Morning clock-in nudge.
        if settings.morningEnabled, clock.current == nil, isWorkday(now), dayOff != today,
           minutes >= settings.morningMinutes, minutes < 14 * 60, lastMorningDay != today,
           morningSnoozeUntil.map({ now >= $0 }) ?? true {
            showMorning(today: today, reason: nil)
            return
        }

        // End-of-day catch.
        if settings.endEnabled, let cur = clock.current, minutes >= settings.endMinutes,
           lastEndDay != today || (endSnoozeUntil.map { now >= $0 } ?? false) {
            showEndOfDay(client: cur.client, today: today, now: now)
            return
        }

        // "Still on this client?" check-ins.
        if settings.checkInEnabled, let cur = clock.current {
            let since = max(lastCheckIn, clock.since ?? lastCheckIn)
            if now.timeIntervalSince(since) >= Double(settings.checkInMinutes * 60) {
                lastCheckIn = now
                showCheckIn(client: cur.client, now: now)
            }
        }
    }

    // MARK: Away and back

    /// The Mac went idle, to sleep, or was locked.
    func awayBegan(at date: Date) {
        if awayStart == nil { awayStart = date }
    }

    /// The person is back (unlocked or used the mouse/keyboard after being idle).
    func awayEnded(_ now: Date = Date()) {
        guard let start = awayStart else { return }
        awayStart = nil
        guard clock.isConnected else { return }

        if let cur = clock.current, let since = clock.since, settings.awayEnabled {
            let from = max(start, since)
            let gap = now.timeIntervalSince(from)
            guard gap >= Double(settings.awayMinutes * 60) else { return }
            let mins = Int(gap / 60)
            if gap >= 3 * 3600 {
                notice.show(
                    title: "Welcome back. Clock out at \(clockFormat.string(from: from))?",
                    message: "You've been away since \(clockFormat.string(from: from)) and are still clocked in to \(cur.client).",
                    buttons: [
                        NoticeButton(title: "Clock out at \(clockFormat.string(from: from))") { [weak self] in
                            Task { await self?.clock.clockOut(at: from) }
                        },
                        NoticeButton(title: "Keep it on \(cur.client)") {}
                    ])
            } else {
                notice.show(
                    title: "You were away \(mins) min",
                    message: "\(clockFormat.string(from: from)) to \(clockFormat.string(from: now)), while clocked in to \(cur.client).",
                    buttons: [
                        NoticeButton(title: "Keep it on \(cur.client)") {},
                        NoticeButton(title: "Take it off the clock") { [weak self] in
                            Task { await self?.clock.removeGap(from: from, to: now) }
                        }
                    ])
            }
            return
        }

        // Back at the Mac in the morning and not clocked in yet.
        let today = dayFormat.string(from: now)
        let minutes = ReminderSettings.minutes(from: now)
        if settings.wakeEnabled, clock.current == nil, isWorkday(now), dayOff != today,
           minutes >= 5 * 60, minutes < 12 * 60, lastMorningDay != today, !notice.isShowing {
            showMorning(today: today, reason: "wake")
        }
    }

    // MARK: Cards

    private func showMorning(today: String, reason: String?) {
        lastMorningDay = today
        morningSnoozeUntil = nil
        activeSnoozeUntil = Date().addingTimeInterval(Double(settings.activeMinutes * 60))
        var buttons: [NoticeButton] = []
        if let recent = clock.recentOptions.first {
            buttons.append(NoticeButton(title: "Clock in: \(recent.client)") { [weak self] in
                Task { await self?.clock.switchTo(recent) }
            })
        }
        buttons.append(NoticeButton(title: "Pick a client") { [weak self] in self?.openPicker() })
        buttons.append(NoticeButton(title: "Snooze 15 min") { [weak self] in
            self?.lastMorningDay = ""
            self?.morningSnoozeUntil = Date().addingTimeInterval(15 * 60)
        })
        buttons.append(NoticeButton(title: "Off today") { [weak self] in self?.dayOff = today })
        notice.show(title: reason == "wake" ? "Welcome back! Ready to clock in?" : "Good morning! Time to clock in.",
                    message: "You're not clocked in to QuickBooks Time yet.",
                    buttons: buttons)
    }

    private func showOvernight(since: Date, today: String) {
        overnightHandledDay = today
        // Suggest the usual end-of-day time on the day they started (or an hour after they started).
        var stop = Calendar.current.date(bySettingHour: settings.endMinutes / 60, minute: settings.endMinutes % 60,
                                         second: 0, of: since) ?? since.addingTimeInterval(3600)
        if stop <= since { stop = since.addingTimeInterval(3600) }
        let day = DateFormatter()
        day.dateFormat = "EEE h:mm a"
        let client = clock.current?.client ?? "your client"
        notice.show(
            title: "Still clocked in since \(day.string(from: since))",
            message: "Looks like \(client) stayed on the clock overnight. Pick when you actually stopped, then clock in fresh for today.",
            buttons: [
                NoticeButton(title: "I stopped at \(day.string(from: stop))") { [weak self] in
                    Task { await self?.clock.clockOut(at: stop) }
                },
                NoticeButton(title: "Clock out now") { [weak self] in
                    Task { await self?.clock.clockOut(at: Date()) }
                },
                NoticeButton(title: "I really worked overnight") { },
            ])
    }

    private func showAreYouClockedIn(since start: Date, today: String, now: Date) {
        lastMorningDay = today                     // replaces the morning nudge for today
        activeSnoozeUntil = now.addingTimeInterval(Double(settings.activeMinutes * 60))   // ask again if ignored
        let from = clockFormat.string(from: start)
        var buttons: [NoticeButton] = []
        if let recent = clock.recentOptions.first {
            buttons.append(NoticeButton(title: "Clock in: \(recent.client), from \(from)") { [weak self] in
                Task { await self?.clock.switchTo(recent, at: start) }
            })
        }
        buttons.append(NoticeButton(title: "Pick a client (from \(from))") { [weak self] in
            self?.clock.clockInStart = start
            self?.openPicker()
        })
        buttons.append(NoticeButton(title: "Not working (1 hr)") { [weak self] in
            self?.activeSince = nil
            self?.activeSnoozeUntil = Date().addingTimeInterval(3600)
        })
        buttons.append(NoticeButton(title: "Done for today") { [weak self] in self?.dayOff = today })
        notice.show(title: "Are you clocked in?",
                    message: "You've been on your Mac since \(from) and aren't clocked in to QuickBooks Time.",
                    buttons: buttons)
    }

    private func showCheckIn(client: String, now: Date) {
        let item = clock.serviceItem.map { " \u{00B7} \($0)" } ?? ""
        let elapsed = clock.since.map { Int(now.timeIntervalSince($0) / 60) } ?? 0
        let elapsedText = elapsed >= 60 ? "\(elapsed / 60)h \(elapsed % 60)m" : "\(elapsed)m"
        notice.show(title: "Still on \(client)?",
                    message: "\(client)\(item), \(elapsedText) so far.",
                    buttons: [
                        NoticeButton(title: "Yes, still on it") {},
                        NoticeButton(title: "Switch client") { [weak self] in self?.openPicker() }
                    ],
                    autoDismissAfter: 60)
    }

    private func showEndOfDay(client: String, today: String, now: Date) {
        lastEndDay = today
        endSnoozeUntil = nil
        let lastActive = now.addingTimeInterval(-idleSeconds)
        var buttons = [NoticeButton(title: "Clock out now") { [weak self] in
            Task { await self?.clock.clockOut() }
        }]
        if now.timeIntervalSince(lastActive) > 10 * 60 {
            buttons.append(NoticeButton(title: "Clock out at \(clockFormat.string(from: lastActive))") { [weak self] in
                Task { await self?.clock.clockOut(at: lastActive) }
            })
        }
        buttons.append(NoticeButton(title: "Keep working (1 hr)") { [weak self] in
            self?.endSnoozeUntil = Date().addingTimeInterval(3600)
        })
        notice.show(title: "It's \(clockFormat.string(from: now)). Still working?",
                    message: "You're still clocked in to \(client).",
                    buttons: buttons)
    }
}
