import AppKit
import ApplicationServices
import Combine
import SwiftUI

let beeGold = Color(red: 0.95, green: 0.73, blue: 0.18)

/// Widget look-and-feel the user controls: width (resize grip or Preferences) and transparency.
@MainActor
final class WidgetSettings: ObservableObject {
    static let shared = WidgetSettings()
    static let minWidth: Double = 300, maxWidth: Double = 720

    @Published var width: Double {
        didSet { UserDefaults.standard.set(width, forKey: "widgetWidth") }
    }
    /// 0.3 to 1.0. The widget is always fully solid while the mouse is over it.
    @Published var opacity: Double {
        didSet { UserDefaults.standard.set(opacity, forKey: "widgetOpacity") }
    }

    /// Where the widget sits among other windows.
    enum Layer: String, CaseIterable, Identifiable {
        case onTop, normal, desktop
        var id: String { rawValue }
        var label: String {
            switch self {
            case .onTop: return "Always on top"
            case .normal: return "Like a normal window"
            case .desktop: return "On the desktop, behind other windows"
            }
        }
        var level: NSWindow.Level {
            switch self {
            case .onTop: return .floating
            case .normal: return .normal
            case .desktop: return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            }
        }
    }

    @Published var layer: Layer {
        didSet { UserDefaults.standard.set(layer.rawValue, forKey: "widgetLayer") }
    }

    /// Every widget color someone can change. Missing = Beeline's default.
    enum ThemeKey: String, CaseIterable, Identifiable {
        case allText, clientName, time, serviceItem, notes, clientList
        case switchText, switchButton, stopButton, updateButton
        case accent, background, rows

        var id: String { rawValue }
        var label: String {
            switch self {
            case .allText: return "All text"
            case .clientName: return "Client name"
            case .time: return "Timer and start time"
            case .serviceItem: return "Service item"
            case .notes: return "Notes"
            case .clientList: return "Client list"
            case .switchText: return "Switch button text"
            case .switchButton: return "Switch button color"
            case .stopButton: return "Clock-out button"
            case .updateButton: return "Update button"
            case .accent: return "Highlights and border"
            case .background: return "Widget background"
            case .rows: return "Service item and notes boxes"
            }
        }
        var group: String {
            switch self {
            case .allText, .clientName, .time, .serviceItem, .notes, .clientList: return "Text"
            case .switchText, .switchButton, .stopButton, .updateButton: return "Buttons"
            case .accent, .background, .rows: return "Background and highlights"
            }
        }
    }

    /// Chosen colors as "#RRGGBB" by ThemeKey.
    @Published var theme: [String: String] {
        didSet { UserDefaults.standard.set(theme, forKey: "widgetTheme") }
    }

    func color(_ key: ThemeKey) -> Color? { theme[key.rawValue].flatMap { Color(hex: $0) } }
    func setColor(_ key: ThemeKey, _ color: Color?) { theme[key.rawValue] = color?.hexString }

    /// A text color, falling back to "All text" and then to Beeline's default.
    func textStyle(_ key: ThemeKey, secondary: Bool = false) -> AnyShapeStyle {
        if let c = color(key) { return AnyShapeStyle(c) }
        if key != .allText, let c = color(.allText) { return AnyShapeStyle(secondary ? c.opacity(0.7) : c) }
        return secondary ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(HierarchicalShapeStyle.primary)
    }

    var accent: Color { color(.accent) ?? beeGold }
    var rowFill: Color { color(.rows) ?? Color.primary.opacity(0.06) }

    struct ThemePreset: Identifiable {
        let name: String
        let colors: [ThemeKey: String]
        var id: String { name }
    }

    static let themePresets: [ThemePreset] = [
        ThemePreset(name: "Beeline (default)", colors: [:]),
        ThemePreset(name: "Midnight", colors: [.allText: "#F4ECD8", .background: "#16140F", .rows: "#2A261D",
                                               .accent: "#F2B92E", .switchButton: "#F2B92E", .switchText: "#1B1608"]),
        ThemePreset(name: "Paper", colors: [.allText: "#1B1B1B", .background: "#FAF7EF", .rows: "#EFE9DA",
                                            .accent: "#C8901A", .switchButton: "#1B1B1B", .switchText: "#FFFFFF"]),
        ThemePreset(name: "Ocean", colors: [.allText: "#EAF6FF", .background: "#0F2233", .rows: "#183449",
                                            .accent: "#5AB2FF", .switchButton: "#5AB2FF", .switchText: "#0F2233",
                                            .serviceItem: "#9AD3FF", .stopButton: "#FF6B5B"]),
        ThemePreset(name: "Forest", colors: [.allText: "#ECF7EE", .background: "#132219", .rows: "#1D3325",
                                             .accent: "#5FD38A", .switchButton: "#5FD38A", .switchText: "#132219"]),
        ThemePreset(name: "Blossom", colors: [.allText: "#3A1630", .background: "#FFF0F6", .rows: "#FFE0EC",
                                              .accent: "#E2558F", .switchButton: "#E2558F", .switchText: "#FFFFFF"]),
        ThemePreset(name: "High contrast", colors: [.allText: "#FFFFFF", .background: "#000000", .rows: "#222222",
                                                    .accent: "#FFD400", .switchButton: "#FFD400", .switchText: "#000000",
                                                    .time: "#FFFFFF", .stopButton: "#FF4040"]),
    ]

    func apply(_ preset: ThemePreset) {
        theme = Dictionary(uniqueKeysWithValues: preset.colors.map { ($0.key.rawValue, $0.value) })
    }

    private init() {
        layer = Layer(rawValue: UserDefaults.standard.string(forKey: "widgetLayer") ?? "") ?? .onTop
        var saved = UserDefaults.standard.dictionary(forKey: "widgetTheme") as? [String: String] ?? [:]
        if saved.isEmpty, let old = UserDefaults.standard.string(forKey: "widgetTextColor"), !old.isEmpty {
            saved[ThemeKey.allText.rawValue] = old   // carry over the 0.10.6 text color
        }
        theme = saved
        let w = UserDefaults.standard.double(forKey: "widgetWidth")
        width = w == 0 ? 360 : min(max(w, WidgetSettings.minWidth), WidgetSettings.maxWidth)
        let o = UserDefaults.standard.double(forKey: "widgetOpacity")
        opacity = o == 0 ? 1.0 : min(max(o, 0.3), 1.0)
    }
}

extension Color {
    /// "#RRGGBB" to a color; nil for anything else (including empty = automatic).
    init?(hex: String) {
        var t = hex.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { t.removeFirst() }
        guard t.count == 6, let v = UInt32(t, radix: 16) else { return nil }
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: 1)
    }

    /// This color as "#RRGGBB" (sRGB).
    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "" }
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()),
            b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

/// A filled, rounded button whose colors come from the widget theme.
struct ThemedButtonStyle: ButtonStyle {
    let fill: Color
    let text: AnyShapeStyle
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(text)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(fill.opacity(configuration.isPressed ? 0.75 : 1)))
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// An empty area that moves the window when dragged (placed behind the widget's controls).
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Bottom-right corner grip: drag left or right to change the widget's width.
struct ResizeGrip: NSViewRepresentable {
    let onResize: (CGFloat) -> Void   // horizontal change since the drag started
    let onEnd: () -> Void

    final class GripView: NSView {
        var onResize: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        private var startX: CGFloat = 0
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDown(with event: NSEvent) { startX = NSEvent.mouseLocation.x }
        override func mouseDragged(with event: NSEvent) { onResize?(NSEvent.mouseLocation.x - startX) }
        override func mouseUp(with event: NSEvent) { onEnd?() }
        override func draw(_ dirtyRect: NSRect) {
            NSColor(calibratedRed: 0.95, green: 0.73, blue: 0.18, alpha: 0.8).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.2
            for i in 0..<3 {
                let o = CGFloat(i) * 4 + 3
                path.move(to: NSPoint(x: bounds.maxX - o, y: bounds.minY + 2))
                path.line(to: NSPoint(x: bounds.maxX - 2, y: bounds.minY + o))
            }
            path.stroke()
        }
    }
    func makeNSView(context: Context) -> NSView {
        let v = GripView()
        v.onResize = onResize
        v.onEnd = onEnd
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? GripView)?.onResize = onResize
        (nsView as? GripView)?.onEnd = onEnd
    }
}

/// Lets the widget be dragged anywhere by its background, and reports when its content size changes.
final class DragHostingView<Content: View>: NSHostingView<Content> {
    var onSizeChange: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { true }
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onSizeChange?()
    }
}

struct ClientRow: View {
    let option: ClientOption
    let isCurrent: Bool
    let hidden: Bool
    let onPick: () -> Void
    let onToggleHidden: () -> Void
    @State private var hovering = false
    @ObservedObject private var settings = WidgetSettings.shared

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(option.client).font(.system(size: 12, weight: isCurrent ? .bold : .medium)).lineLimit(1)
                    .foregroundStyle(settings.textStyle(.clientList))
                if let sub = option.subtask {
                    Text(sub).font(.system(size: 10.5)).foregroundStyle(settings.textStyle(.clientList, secondary: true)).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if isCurrent { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(WidgetSettings.shared.accent) }
            if hovering || hidden {
                Button(action: onToggleHidden) {
                    Image(systemName: hidden ? "eye" : "eye.slash").font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help(hidden ? "Show \(option.client) again" : "Hide \(option.client)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? WidgetSettings.shared.accent.opacity(0.18) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if !hidden { onPick() } }
    }
}

struct WidgetView: View {
    @ObservedObject var clock: ClockController
    @ObservedObject var updater: Updater
    @ObservedObject var settings = WidgetSettings.shared
    let onPick: (ClientOption) -> Void
    let onClockOut: () -> Void
    let onRetry: () -> Void
    let onOpenAccessibility: () -> Void
    let onHover: (Bool) -> Void

    @State private var picking = false
    @State private var resizeStartWidth: Double?
    @State private var query = ""
    @State private var showHidden = false
    @State private var editingStart = false
    @State private var startText = ""
    @State private var startProblem: String?
    @State private var pickerText = ""
    @State private var pickerProblem: String?
    @State private var stopText = ""
    @State private var stopProblem: String?
    @FocusState private var searchFocused: Bool
    @FocusState private var notesFocused: Bool

    private var dotColor: Color {
        if clock.error != nil { return .red }
        if clock.busy { return .orange }
        return clock.current == nil ? .gray : .green
    }

    private var listed: [ClientOption] {
        let base = showHidden ? clock.hiddenOptions : clock.visibleOptions
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else {
            // Recent first, then everything else.
            let recent = showHidden ? [] : clock.recentOptions
            return recent + base.filter { o in !recent.contains(o) }
        }
        return base.filter { $0.name.lowercased().contains(q) || $0.shortCode.lowercased() == q }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if clock.overnightNeedsFix { overnightRow }
            if editingStart && clock.since != nil { startRow }
            if let fix = clock.startFixToConfirm { confirmFixRow(fix) }
            if clock.pendingSwitch != nil
                || (clock.current != nil && (clock.serviceField != nil || !clock.siblingOptions.isEmpty)) {
                serviceRow
            }
            if clock.current != nil {
                notesRow
            }
            if let s = updater.status {
                Text(s).font(.system(size: 11)).foregroundStyle(WidgetSettings.shared.accent)
            }
            if picking && !clock.overnightNeedsFix { picker }
        }
        .foregroundStyle(settings.textStyle(.allText))
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: settings.width)
        .background(
            ZStack {
                if let bg = settings.color(.background) {
                    RoundedRectangle(cornerRadius: 14).fill(bg)
                } else {
                    RoundedRectangle(cornerRadius: 14).fill(.regularMaterial)
                }
                WindowDragArea()
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(WidgetSettings.shared.accent.opacity(0.45), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            ResizeGrip(
                onResize: { dx in
                    let start = resizeStartWidth ?? settings.width
                    if resizeStartWidth == nil { resizeStartWidth = start }
                    settings.width = min(max(start + Double(dx), WidgetSettings.minWidth), WidgetSettings.maxWidth)
                },
                onEnd: { resizeStartWidth = nil })
            .frame(width: 16, height: 16)
            .padding(3)
            .help("Drag to resize")
        }
        .onHover { onHover($0) }
        .onChange(of: clock.pickerRequest) { _ in
            picking = true
            query = ""
            showHidden = false
            Task { @MainActor in try? await Task.sleep(nanoseconds: 80_000_000); searchFocused = true }
        }
        .tint(WidgetSettings.shared.accent)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                WindowDragArea().frame(width: 24, height: 24)
                if let icon = Bundle.main.image(forResource: "MenuIcon") {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22).allowsHitTesting(false)
                }
                Circle().fill(dotColor).frame(width: 9, height: 9).allowsHitTesting(false)
                    .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
                    .offset(x: 3, y: 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(clock.current?.client ?? "Not clocked in")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(settings.textStyle(.clientName))
                    .lineLimit(1)
                if let e = clock.error {
                    Text(e).font(.system(size: 11)).foregroundStyle(.red).lineLimit(2)
                } else if let s = clock.since {
                    Button {
                        startText = timeText(s)
                        startProblem = nil
                        editingStart.toggle()
                    } label: {
                        TimelineView(.periodic(from: .now, by: 15)) { _ in
                            HStack(spacing: 3) {
                                Text("\(elapsed(s)) \u{00B7} since \(timeText(s))")
                                Image(systemName: "pencil").font(.system(size: 9))
                            }
                            .font(.system(size: 11)).foregroundStyle(settings.textStyle(.time, secondary: true))
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Change when you started")
                } else {
                    Text(clock.isConnected ? "Pick a client to clock in" : "Sign in under Preferences to see your clients")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if updater.available != nil && updater.status == nil {
                Button("Update") { updater.promptInstall() }
                    .font(.system(size: 11, weight: .bold))
                    .buttonStyle(ThemedButtonStyle(fill: settings.color(.updateButton) ?? settings.accent,
                                                   text: AnyShapeStyle(Color.black.opacity(0.85))))
                    .help("A new version of Beeline is ready")
            }

            if clock.error != nil {
                Button(action: onRetry) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Retry")
            }

            Button {
                picking.toggle()
                query = ""
                showHidden = false
                clock.clockInStart = nil
                if picking { Task { @MainActor in try? await Task.sleep(nanoseconds: 80_000_000); searchFocused = true } }
            } label: {
                Text(picking && !clock.overnightNeedsFix ? "Done" : (clock.current == nil ? "Clock in" : "Switch"))
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(ThemedButtonStyle(fill: settings.color(.switchButton) ?? Color.primary.opacity(0.12),
                                           text: settings.color(.switchText).map { AnyShapeStyle($0) } ?? settings.textStyle(.allText)))
            .disabled(clock.busy || clock.overnightNeedsFix)

            if clock.current != nil {
                Button(action: onClockOut) {
                    Image(systemName: "stop.circle.fill").font(.system(size: 18))
                        .foregroundStyle(settings.color(.stopButton) ?? settings.accent)
                }
                .buttonStyle(.borderless)
                .help(clock.overnightNeedsFix ? "Set when you stopped, below" : "Clock out")
                .disabled(clock.busy || clock.overnightNeedsFix)
            }
        }
    }

    // MARK: Left on the clock overnight

    /// Shows by itself when the timesheet began on an earlier day: type when you stopped, then clock in fresh.
    private var overnightRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Still on the clock from \(dayTimeText(clock.since ?? Date())). When did you stop?")
                .font(.system(size: 12, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("5:30 PM", text: $stopText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 80)
                    .onSubmit { saveStop() }
                Button("Clock out then") { saveStop() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(clock.busy)
                Spacer(minLength: 4)
                Button("I worked overnight") { clock.keepOvernight() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            if let p = stopProblem {
                Text(p).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(WidgetSettings.shared.accent.opacity(0.18)))
        .onAppear {
            stopText = timeText(clock.suggestedStop)
            stopProblem = nil
        }
    }

    private func saveStop() {
        guard let since = clock.since else { return }
        guard var stop = ClockController.parseTime(stopText, on: since, near: clock.suggestedStop) else {
            stopProblem = "Type a time like 5:30 or 6:15pm."
            return
        }
        // A time before they started means after midnight, so it's on the next day.
        if stop <= since, let next = Calendar.current.date(byAdding: .day, value: 1, to: stop) { stop = next }
        guard stop > since, stop <= Date() else {
            stopProblem = "That has to be after \(dayTimeText(since)) and before now."
            return
        }
        stopProblem = nil
        Task {
            await clock.clockOut(at: stop)
            // Straight into clocking in for today.
            if clock.current == nil { clock.pickerRequest += 1 }
        }
    }

    private func dayTimeText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEE h:mm a"
        return f.string(from: d)
    }

    // MARK: Start time fix (e.g. you got in at 7:30 but clocked in at 7:47)

    private var startRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                Text("Started at").font(.system(size: 12))
                TextField("11:50 AM", text: $startText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: 80)
                    .onSubmit { saveStart() }
                ForEach([5, 15, 30], id: \.self) { m in
                    Button("\u{2212}\(m)m") { startText = nudged(startText, minutes: m, earliest: earliestStart) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
                Spacer(minLength: 4)
                Button("Save") { saveStart() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(clock.busy)
                Button("Cancel") { editingStart = false }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            if let p = startProblem {
                Text(p).font(.system(size: 11)).foregroundStyle(.red).padding(.leading, 22)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(WidgetSettings.shared.accent.opacity(0.18)))
    }

    /// "Here's what will change" before Beeline shortens or removes earlier timesheets.
    private func confirmFixRow(_ fix: ClockController.StartFix) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Check this change").font(.system(size: 12, weight: .semibold))
            Text(fix.summary).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Save changes") { Task { await clock.confirmStartFix() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(clock.busy)
                Button("Cancel") { clock.cancelStartFix() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(WidgetSettings.shared.accent.opacity(0.18)))
    }

    private func saveStart() {
        guard let d = ClockController.parseTime(startText, earliest: earliestStart) else {
            startProblem = "Type a time that's already passed today, like 11:50 or 7:30a."
            return
        }
        startProblem = nil
        editingStart = false
        Task { await clock.adjustStart(to: d) }
    }

    /// Moves a typed time back by some minutes (starting from now if the box can't be read).
    private func nudged(_ text: String, minutes: Int, earliest: Date) -> String {
        let base = ClockController.parseTime(text, earliest: .distantPast) ?? Date()
        return timeText(max(earliest, base.addingTimeInterval(Double(-minutes * 60))))
    }

    /// The earliest time someone can move a start to: the start of the day the timesheet began.
    private var earliestStart: Date {
        let base = clock.since ?? Date()
        return min(Calendar.current.startOfDay(for: base), Date().addingTimeInterval(-60))
    }

    // MARK: Service item row (QuickBooks "Service Item", plus other jobs under the same client)

    private var serviceRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let pending = clock.pendingSwitch {
                Text("Pick a service item to clock in to \(pending.client)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WidgetSettings.shared.accent)
            }
            HStack(spacing: 8) {
                Image(systemName: "tag").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                Menu {
                    let siblings = clock.siblingOptions
                    if !siblings.isEmpty && clock.pendingSwitch == nil {
                        Section("QuickBooks jobs for \(clock.current?.client ?? "this client")") {
                            ForEach(siblings) { o in
                                Button(o.subtask ?? o.name) { Task { await clock.switchTo(o, serviceItem: clock.serviceItem) } }
                            }
                        }
                    }
                    if let field = clock.serviceField {
                        Section(field.name) {
                            if clock.serviceItems.isEmpty {
                                Text("No service items found in QuickBooks Time")
                            }
                            ForEach(clock.serviceItems, id: \.self) { item in
                                Button(item) { Task { await clock.setServiceItem(item) } }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(serviceLabel).font(.system(size: 12))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(settings.color(.serviceItem).map { AnyShapeStyle($0) } ?? AnyShapeStyle(settings.accent))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(clock.busy)
                Spacer()
                if clock.pendingSwitch != nil {
                    Button("Cancel") { clock.cancelPendingSwitch() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7)
                .fill(clock.pendingSwitch != nil ? WidgetSettings.shared.accent.opacity(0.18) : WidgetSettings.shared.rowFill))
        }
    }

    private var serviceLabel: String {
        let fieldName = clock.serviceField?.name ?? "Service Item"
        let job = clock.pendingSwitch == nil ? clock.current?.subtask : nil
        switch (job, clock.serviceItem) {
        case let (j?, s?) where clock.pendingSwitch == nil: return "\(j) \u{00B7} \(s)"
        case let (nil, s?) where clock.pendingSwitch == nil: return s
        case let (j?, _): return "\(j) \u{00B7} pick a \(fieldName.lowercased())"
        default: return "Pick a \(fieldName.lowercased())"
        }
    }

    // MARK: Notes row

    private var notesRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "note.text").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            TextField("What are you working on? (Return saves)", text: $clock.notesDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(settings.textStyle(.notes))
                .focused($notesFocused)
                .onSubmit { Task { await clock.saveNotes() } }
                .onChange(of: clock.notesDraft) { _ in clock.notesEdited() }
                .onChange(of: notesFocused) { focused in
                    if !focused { Task { await clock.saveNotes() } }
                }
            Image(systemName: clock.notesSaved ? "checkmark.circle.fill" : "pencil.circle")
                .font(.system(size: 12))
                .foregroundStyle(clock.notesSaved ? WidgetSettings.shared.accent : Color.secondary)
                .help(clock.notesSaved ? "Saved to the timesheet" : "Press Return to save")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(WidgetSettings.shared.rowFill))
    }

    // MARK: Client picker (search + hide/unhide)

    private var picker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            if !showHidden { pickerStartRow }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField(showHidden ? "Search hidden clients" : "Search clients", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onSubmit {
                        if !showHidden, let first = listed.first { choose(first) }
                    }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(WidgetSettings.shared.rowFill))

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if listed.isEmpty {
                        Text(showHidden ? "No hidden clients" : "No clients match \u{201C}\(query)\u{201D}")
                            .font(.system(size: 11)).foregroundStyle(.secondary).padding(8)
                    }
                    ForEach(listed) { o in
                        ClientRow(option: o, isCurrent: o.key == clock.current?.key, hidden: showHidden,
                                  onPick: { choose(o) },
                                  onToggleHidden: {
                                      if showHidden { clock.unhide(client: o.client) } else { clock.hide(client: o.client) }
                                  })
                    }
                }
            }
            .frame(height: min(240, CGFloat(max(listed.count, 1)) * 34))

            HStack {
                Button(showHidden ? "\u{2190} Back to clients" : "Hidden clients (\(Set(clock.hiddenOptions.map(\.client)).count))") {
                    showHidden.toggle()
                    query = ""
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                Spacer()
                Text("Hover a client to hide it").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
        }
    }

    /// Earliest allowed time in the picker: after the current timesheet began (for a switch), else today.
    private var pickerEarliest: Date {
        min(clock.since.map { $0.addingTimeInterval(60) } ?? Calendar.current.startOfDay(for: Date()),
            Date().addingTimeInterval(-60))
    }

    /// "Clock in from: Now / 7:30 AM", so a late clock-in can start at the real time.
    private var pickerStartRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "clock").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(clock.current == nil ? "Clock in from" : "Switched at").font(.system(size: 12))
                if clock.clockInStart == nil {
                    Text("Now").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button("Earlier\u{2026}") {
                        let d = max(pickerEarliest, Date().addingTimeInterval(-15 * 60))
                        clock.clockInStart = d
                        pickerText = timeText(d)
                        pickerProblem = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                } else {
                    TextField("11:50 AM", text: $pickerText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))
                        .frame(width: 80)
                        .onSubmit { _ = commitPickerTime() }
                    ForEach([5, 15, 30], id: \.self) { m in
                        Button("\u{2212}\(m)m") {
                            pickerText = nudged(pickerText, minutes: m, earliest: pickerEarliest)
                            _ = commitPickerTime()
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                    }
                    Spacer()
                    Button("Now") { clock.clockInStart = nil; pickerProblem = nil }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                }
            }
            if let p = pickerProblem {
                Text(p).font(.system(size: 11)).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(clock.clockInStart == nil ? WidgetSettings.shared.rowFill : WidgetSettings.shared.accent.opacity(0.18)))
        .onAppear { if let d = clock.clockInStart { pickerText = timeText(d) } }
        .onChange(of: clock.clockInStart) { d in if let d { pickerText = timeText(d) } }
    }

    /// Reads the typed picker time into the clock-in start. False if it can't be used.
    private func commitPickerTime() -> Bool {
        guard clock.clockInStart != nil else { return true }
        guard let d = ClockController.parseTime(pickerText, earliest: pickerEarliest) else {
            pickerProblem = clock.current == nil
                ? "Type a time that's already passed today, like 7:30."
                : "Type a time after your current timesheet started, like 11:50."
            return false
        }
        pickerProblem = nil
        clock.clockInStart = d
        return true
    }

    private func choose(_ o: ClientOption) {
        guard commitPickerTime() else { return }
        picking = false
        query = ""
        onPick(o)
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

/// The always-on-top clock: floats above every app and every Space, remembers where you put it.
@MainActor
final class WidgetController {
    private var panel: KeyPanel?
    private var watchers: [AnyCancellable] = []
    private var hovering = false
    private let settings = WidgetSettings.shared

    var isShowing: Bool { panel != nil }

    func show(clock: ClockController, updater: Updater,
              onPick: @escaping (ClientOption) -> Void,
              onClockOut: @escaping () -> Void,
              onRetry: @escaping () -> Void,
              onOpenAccessibility: @escaping () -> Void) {
        guard panel == nil else { return }
        let view = WidgetView(clock: clock, updater: updater, onPick: onPick, onClockOut: onClockOut,
                              onRetry: onRetry, onOpenAccessibility: onOpenAccessibility,
                              onHover: { [weak self] inside in
                                  self?.hovering = inside
                                  self?.applyOpacity()
                              })
        let host = DragHostingView(rootView: view)
        let size = host.fittingSize

        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.nonactivatingPanel, .borderless],
                         backing: .buffered, defer: false)
        p.contentView = host
        p.level = settings.layer.level
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = settings.layer == .desktop
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary]

        if !p.setFrameUsingName("BeelineWidget") {
            let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            p.setFrameOrigin(NSPoint(x: vf.maxX - size.width - 20, y: vf.minY + 20))
        }
        p.setFrameAutosaveName("BeelineWidget")
        p.orderFrontRegardless()
        panel = p

        host.onSizeChange = { [weak self] in
            Task { @MainActor in self?.fitToContent() }
        }
        watchers = [
            clock.objectWillChange.sink { [weak self] _ in Task { @MainActor in self?.fitToContent() } },
            updater.objectWillChange.sink { [weak self] _ in Task { @MainActor in self?.fitToContent() } },
            settings.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in
                    self?.fitToContent()
                    self?.applyOpacity()
                    self?.applyLayer()
                }
            }
        ]
        fitToContent()
        applyOpacity()
    }

    private func applyLayer() {
        guard let p = panel, p.level != settings.layer.level else { return }
        p.level = settings.layer.level
        p.collectionBehavior = settings.layer == .desktop
            ? [.canJoinAllSpaces, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.orderFrontRegardless()
    }

    private func applyOpacity() {
        panel?.animator().alphaValue = hovering ? 1.0 : CGFloat(settings.opacity)
    }

    /// Puts the widget back in the bottom-right corner of the main screen.
    func resetPosition() {
        guard let p = panel else { return }
        let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        p.setFrameOrigin(NSPoint(x: vf.maxX - p.frame.width - 20, y: vf.minY + 20))
        p.saveFrame(usingName: "BeelineWidget")
    }

    /// Grows or shrinks with the content, keeping the top edge in place and staying on screen.
    private func fitToContent() {
        guard let p = panel, let host = p.contentView else { return }
        let newSize = host.fittingSize
        var frame = p.frame
        guard abs(frame.height - newSize.height) > 0.5 || abs(frame.width - newSize.width) > 0.5 else { return }
        frame.origin.y += frame.height - newSize.height
        frame.size = newSize
        if let vf = (p.screen ?? NSScreen.main)?.visibleFrame {
            if frame.minY < vf.minY { frame.origin.y = vf.minY + 8 }
            if frame.maxY > vf.maxY { frame.origin.y = vf.maxY - frame.height - 8 }
            if frame.maxX > vf.maxX { frame.origin.x = max(vf.minX, vf.maxX - frame.width - 8) }
        }
        p.setFrame(frame, display: true)
    }

    func hide() {
        watchers = []
        panel?.orderOut(nil)
        panel = nil
    }
}
