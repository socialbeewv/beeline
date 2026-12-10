import AppKit
import ServiceManagement
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var clock: ClockController
    @ObservedObject var auth: AuthController
    @ObservedObject var updater: Updater
    @ObservedObject var widgetSettings = WidgetSettings.shared
    @ObservedObject var reminders = ReminderSettings.shared

    let onSignIn: () -> Void
    let onUseToken: (String) -> Void
    let onDisconnect: () -> Void
    let isWidgetShown: () -> Bool
    let onSetWidget: (Bool) -> Void
    let onEditClients: () -> Void
    let onReloadClients: () -> Void
    let onOpenLogs: () -> Void
    let onOpenAccessibility: () -> Void
    let onResetWidgetPosition: () -> Void

    @State private var token = ""
    @State private var showToken = false
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var widgetShown = true

    private func minutesBinding(_ key: ReferenceWritableKeyPath<ReminderSettings, Int>) -> Binding<Date> {
        Binding(
            get: { ReminderSettings.date(fromMinutes: reminders[keyPath: key]) },
            set: { reminders[keyPath: key] = ReminderSettings.minutes(from: $0) })
    }

    var body: some View {
        Form {
            Section("QuickBooks Time") {
                if let user = clock.connectedUser {
                    LabeledContent("Connected as", value: user)
                    LabeledContent("Role", value: clock.isManager ? "Admin / manager (Team view on)" : "Employee")
                    Button("Disconnect", role: .destructive, action: onDisconnect)
                } else {
                    Text("Sign in with your own QuickBooks Time account. Each person connects their own; nobody shares a login or key.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button(auth.signingIn ? "Waiting for browser\u{2026}" : "Sign in with QuickBooks Time", action: onSignIn)
                            .buttonStyle(.borderedProminent)
                            .disabled(auth.signingIn || !auth.relayReady)
                        if auth.signingIn {
                            Button("Cancel") { auth.cancel() }
                        }
                    }
                    if !auth.relayReady {
                        Text("Sign-in isn't switched on yet. Use an API token below until it is.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    DisclosureGroup("Use an API token instead", isExpanded: $showToken) {
                        Text("Only paste a token you created yourself. A token clocks in whoever made it.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            SecureField("Access token", text: $token)
                            Button("Connect") {
                                let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !t.isEmpty else { return }
                                token = ""
                                onUseToken(t)
                            }
                        }
                    }
                }
                if let m = auth.message {
                    Text(m).font(.caption).foregroundStyle(.orange)
                }
                if let e = clock.error {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
            }

            Section("General") {
                Toggle("Open Beeline when my Mac starts", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            openAtLogin = SMAppService.mainApp.status == .enabled
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                Toggle("Show the desktop widget", isOn: $widgetShown)
                    .onChange(of: widgetShown) { onSetWidget($0) }
                if !AXIsProcessTrusted() {
                    Button("Allow Beeline to spot client switches\u{2026}", action: onOpenAccessibility)
                }
            }

            Section("Reminders") {
                Toggle("Remind me to clock in each morning", isOn: $reminders.morningEnabled)
                if reminders.morningEnabled {
                    DatePicker("Morning reminder time", selection: minutesBinding(\.morningMinutes), displayedComponents: .hourAndMinute)
                }
                Toggle("Ask me to clock in when I come back to my Mac in the morning", isOn: $reminders.wakeEnabled)
                Toggle("Ask \"Are you clocked in?\" when I'm using my Mac but not clocked in", isOn: $reminders.activeEnabled)
                if reminders.activeEnabled {
                    Picker("Ask after I've been working for", selection: $reminders.activeMinutes) {
                        Text("3 minutes").tag(3)
                        Text("5 minutes").tag(5)
                        Text("10 minutes").tag(10)
                        Text("15 minutes").tag(15)
                    }
                }
                Toggle("Check in while I'm clocked in (\"Still on this client?\")", isOn: $reminders.checkInEnabled)
                if reminders.checkInEnabled {
                    Picker("Check in every", selection: $reminders.checkInMinutes) {
                        Text("10 minutes").tag(10)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                    }
                }
                Toggle("Remind me if I'm still clocked in at the end of the day", isOn: $reminders.endEnabled)
                if reminders.endEnabled {
                    DatePicker("End-of-day time", selection: minutesBinding(\.endMinutes), displayedComponents: .hourAndMinute)
                }
                Toggle("Ask about time away from my Mac", isOn: $reminders.awayEnabled)
                if reminders.awayEnabled {
                    Picker("Ask after I've been away", selection: $reminders.awayMinutes) {
                        Text("5 minutes").tag(5)
                        Text("10 minutes").tag(10)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                    }
                }
                Toggle("Weekdays only (morning reminders)", isOn: $reminders.weekdaysOnly)
            }

            Section("Widget") {
                Picker("Position", selection: $widgetSettings.layer) {
                    ForEach(WidgetSettings.Layer.allCases) { Text($0.label).tag($0) }
                }
                Text("\u{201C}Like a normal window\u{201D} lets other apps cover it; click it to bring it forward. \u{201C}On the desktop\u{201D} keeps it behind everything, like a desktop widget.")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Transparency: \(Int(widgetSettings.opacity * 100))% visible")
                    Slider(value: $widgetSettings.opacity, in: 0.3...1.0)
                    Text("The widget turns fully solid while your mouse is over it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Width: \(Int(widgetSettings.width)) points")
                    Slider(value: $widgetSettings.width, in: WidgetSettings.minWidth...WidgetSettings.maxWidth)
                    Text("You can also drag the grip in the widget's bottom-right corner.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Reset widget position", action: onResetWidgetPosition)
            }

            Section("Widget colors") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Themes")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(WidgetSettings.themePresets) { preset in
                                Button(preset.name) { widgetSettings.apply(preset) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    Text("Pick a theme to start from, then change any color below. Changes show in the widget right away.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(["Text", "Buttons", "Background and highlights"], id: \.self) { group in
                    Text(group).font(.subheadline.weight(.semibold)).padding(.top, 4)
                    ForEach(WidgetSettings.ThemeKey.allCases.filter { $0.group == group }) { key in
                        ThemeColorRow(key: key, settings: widgetSettings)
                    }
                }
                Button("Reset all colors") { widgetSettings.theme = [:] }
            }

            Section("Clients and logs") {
                HStack {
                    Button("Edit clients and keywords\u{2026}", action: onEditClients)
                    Button("Reload clients", action: onReloadClients)
                }
                Button("Open log folder", action: onOpenLogs)
            }

            Section("Updates") {
                LabeledContent("Version", value: "Beeline \(updater.currentVersion)")
                if let r = updater.available {
                    Button("Update to \(r.version)\u{2026}") { updater.promptInstall() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Check for Updates") { Task { await updater.check(userInitiated: true) } }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 720)
        .tint(beeGold)
        .onAppear {
            widgetShown = isWidgetShown()
            openAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

@MainActor
final class PreferencesController {
    private var window: NSWindow?

    func show(_ view: PreferencesView) {
        NSApp.activate(ignoringOtherApps: true)
        if let w = window {
            w.contentViewController = NSHostingController(rootView: view)
            w.makeKeyAndOrderFront(nil)
            return
        }
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = "Beeline Preferences"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w
    }
}


/// One "label  [color]  reset" line in Preferences → Widget colors.
struct ThemeColorRow: View {
    let key: WidgetSettings.ThemeKey
    @ObservedObject var settings: WidgetSettings

    var body: some View {
        HStack {
            Text(key.label)
            Spacer()
            if settings.color(key) == nil {
                Text(key == .allText ? "Automatic" : "Default").font(.caption).foregroundStyle(.secondary)
            } else {
                Button {
                    settings.setColor(key, nil)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                }
                .buttonStyle(.borderless)
                .help("Back to default")
            }
            ColorPicker("", selection: Binding(
                get: { settings.color(key) ?? defaultColor },
                set: { settings.setColor(key, $0) }), supportsOpacity: false)
                .labelsHidden()
        }
    }

    private var defaultColor: Color {
        switch key {
        case .accent, .serviceItem, .stopButton, .updateButton: return beeGold
        case .background: return Color(nsColor: .windowBackgroundColor)
        default: return Color(nsColor: .labelColor)
        }
    }
}
