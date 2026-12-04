import AppKit
import ApplicationServices

/// What's on screen right now. Only metadata: app, window title, browser address, document path.
struct Snapshot: Equatable {
    var app: String
    var bundleID: String
    var title: String
    var url: String
    var document: String

    var text: String { [app, title, url, document].joined(separator: " | ") }
}

enum Probe {
    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
        "com.vivaldi.Vivaldi", "org.chromium.Chromium"
    ]

    static func current() -> Snapshot? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = front.localizedName ?? "Unknown app"
        let bundleID = front.bundleIdentifier ?? ""
        var title = ""
        var document = ""

        // Needs Accessibility permission. Without it these calls return nothing and the app keeps running.
        let axApp = AXUIElementCreateApplication(front.processIdentifier)
        var windowRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
           let windowRef {
            let window = windowRef as! AXUIElement
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
               let s = titleRef as? String {
                title = s
            }
            var docRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &docRef) == .success,
               let s = docRef as? String {
                document = s.removingPercentEncoding ?? s
            }
        }

        let url = browserURL(bundleID: bundleID) ?? ""
        return Snapshot(app: name, bundleID: bundleID, title: title, url: url, document: document)
    }

    /// Active tab address for supported browsers. Returns "PRIVATE" for incognito windows.
    /// Needs the Automation permission for each browser (macOS asks once per browser).
    static func browserURL(bundleID: String) -> String? {
        let source: String
        if chromiumBrowsers.contains(bundleID) {
            source = """
            tell application id "\(bundleID)"
                if (count of windows) is 0 then return ""
                if mode of front window is "incognito" then return "PRIVATE"
                return URL of active tab of front window
            end tell
            """
        } else if bundleID == "company.thebrowser.Browser" {
            source = "tell application id \"company.thebrowser.Browser\" to return URL of active tab of front window"
        } else if bundleID == "com.apple.Safari" {
            source = "tell application id \"com.apple.Safari\" to return URL of front document"
        } else {
            return nil
        }
        guard let script = NSAppleScript(source: source) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if error != nil { return nil }
        return result.stringValue
    }
}
