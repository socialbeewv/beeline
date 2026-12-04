import AppKit
import SwiftUI

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct PromptView: View {
    let clientName: String
    let detail: String
    let others: [String]
    let fullscreen: Bool
    let footnote: String
    let onYes: () -> Void
    let onPick: (String) -> Void
    let onNo: () -> Void

    var body: some View {
        let card = VStack(alignment: .leading, spacing: 12) {
            Text("ARE YOU WORKING ON A NEW CLIENT?")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(.secondary)
            Text("Looks like \(clientName)")
                .font(.system(size: 22, weight: .bold))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 10) {
                Button(action: onYes) { Text("Yes, switch").frame(minWidth: 100) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Menu("Different client") {
                    ForEach(others, id: \.self) { name in
                        Button(name) { onPick(name) }
                    }
                }
                .controlSize(.large)
                .fixedSize()
                Button("Not a switch", action: onNo)
                    .controlSize(.large)
            }
            Text(footnote)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .padding(22)
        .frame(width: 460, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(.regularMaterial))

        return Group {
            if fullscreen {
                ZStack {
                    Color.black.opacity(0.55)
                    card
                }
            } else {
                card
            }
        }
    }
}

/// Shows the switch prompt above every app and every Space, without stealing the user's work window.
@MainActor
final class PromptController {
    private var panel: KeyPanel?

    func show(clientName: String, detail: String, others: [String], fullscreen: Bool, footnote: String,
              onYes: @escaping () -> Void,
              onPick: @escaping (String) -> Void,
              onNo: @escaping () -> Void) {
        close()
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let frame: NSRect
        if fullscreen {
            frame = screen.frame
        } else {
            let w: CGFloat = 460, h: CGFloat = 200
            let vf = screen.visibleFrame
            frame = NSRect(x: vf.midX - w / 2, y: vf.maxY - h - 20, width: w, height: h)
        }

        let p = KeyPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                         backing: .buffered, defer: false)
        p.level = fullscreen ? .screenSaver : .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = !fullscreen
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PromptView(
            clientName: clientName, detail: detail, others: others, fullscreen: fullscreen, footnote: footnote,
            onYes: { [weak self] in onYes(); self?.closeSoon() },
            onPick: { [weak self] name in onPick(name); self?.closeSoon() },
            onNo: { [weak self] in onNo(); self?.closeSoon() }
        )
        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
    }

    var isShowing: Bool { panel != nil }

    private func closeSoon() {
        Task { @MainActor [weak self] in self?.close() }
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}
