import SwiftUI
import AppKit

/// Flow colour roles that have no system equivalent. Text uses the system's primary and secondary.
struct FlowPalette {
    let accent: Color
    let success: Color
    let divider: Color
    let field: Color

    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        accent = dark ? Color(red: 0x83 / 255, green: 0xC9 / 255, blue: 0xFF / 255)
                      : Color(red: 0x08 / 255, green: 0x73 / 255, blue: 0xCE / 255)
        success = dark ? Color(red: 0x6E / 255, green: 0xDE / 255, blue: 0xA8 / 255)
                       : Color(red: 0x13 / 255, green: 0x78 / 255, blue: 0x4B / 255)
        divider = dark ? Color.white.opacity(0.09)
                       : Color(red: 0x15 / 255, green: 0x1C / 255, blue: 0x2B / 255).opacity(0.10)
        field = dark ? Color.white.opacity(0.055)
                     : Color(red: 0x1A / 255, green: 0x23 / 255, blue: 0x30 / 255).opacity(0.04)
    }
}

struct PopupItem {
    var title: String
    var checked = false
    var action: (() -> Void)? = nil     // nil: greyed out information line
    var isSeparator = false

    static var separator: PopupItem { PopupItem(title: "", isSeparator: true) }
}

/// An invisible native button laid over custom-drawn content; clicking it opens a native menu.
/// (SwiftUI's Menu restyles its label, so it can't draw the Flow fields.)
struct PopupOverlay: NSViewRepresentable {
    let accessibilityName: String
    let help: String
    let items: () -> [PopupItem]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        button.isTransparent = true
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentHuggingPriority(.defaultLow, for: .vertical)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.items = items
        button.setAccessibilityLabel(accessibilityName)
        button.toolTip = help
    }

    final class Coordinator: NSObject {
        var items: () -> [PopupItem] = { [] }
        private var actions: [() -> Void] = []

        @objc func open(_ sender: NSButton) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            actions = []
            for item in items() {
                if item.isSeparator {
                    menu.addItem(.separator())
                    continue
                }
                let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                entry.state = item.checked ? .on : .off
                if let action = item.action {
                    entry.target = self
                    entry.action = #selector(pick(_:))
                    entry.tag = actions.count
                    actions.append(action)
                } else {
                    entry.isEnabled = false
                }
                menu.addItem(entry)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.isFlipped ? sender.bounds.height + 4 : -4), in: sender)
        }

        @objc private func pick(_ sender: NSMenuItem) {
            guard actions.indices.contains(sender.tag) else { return }
            actions[sender.tag]()
        }
    }
}

/// A 26 pt icon button.
struct FlowIconButton: View {
    let symbol: String
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}
