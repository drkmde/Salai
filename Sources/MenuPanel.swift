import AppKit
import SwiftUI

/// Borderless window that can take keyboard focus (for Esc and the switches).
final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

struct PanelSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// Shows the SwiftUI panel just under the menu bar icon, like a menu.
/// Closes when you click anywhere else, press Esc, or click the icon again.
@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    private let panel: KeyablePanel
    private var size = CGSize(width: 320, height: 440)
    private weak var anchor: NSStatusBarButton?
    private var lastHide = Date.distantPast

    var isVisible: Bool { panel.isVisible }

    init<Content: View>(content: Content) {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 440),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.hide() }

        let root = content
            .background(GeometryReader { geo in
                Color.clear.preference(key: PanelSizeKey.self, value: geo.size)
            })
            .onPreferenceChange(PanelSizeKey.self) { [weak self] newSize in
                let controller = self
                Task { @MainActor in controller?.contentSizeChanged(newSize) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []   // the panel is sized from the reported content size instead
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        NotificationCenter.default.addObserver(self, selector: #selector(appResignedActive(_:)),
                                               name: NSApplication.didResignActiveNotification, object: nil)
    }

    func toggle(from button: NSStatusBarButton) {
        if panel.isVisible { hide(); return }
        // The click on the icon that just closed the panel shouldn't reopen it.
        if Date().timeIntervalSince(lastHide) < 0.3 { return }
        show(from: button)
    }

    func show(from button: NSStatusBarButton) {
        anchor = button
        reposition()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        lastHide = Date()
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    @objc private func appResignedActive(_ note: Notification) {
        hide()
    }

    private func contentSizeChanged(_ newSize: CGSize) {
        guard newSize.width > 1, newSize.height > 1 else { return }
        size = CGSize(width: ceil(newSize.width), height: ceil(newSize.height))
        reposition()
    }

    /// Keeps the panel's top edge just under the icon as its height changes.
    private func reposition() {
        guard let button = anchor, let buttonWindow = button.window else {
            panel.setContentSize(size)
            return
        }
        let iconRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        var x = iconRect.midX - size.width / 2
        if let screen = buttonWindow.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        }
        let top = iconRect.minY - 5
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}
