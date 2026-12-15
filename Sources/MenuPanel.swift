import AppKit
import SwiftUI
import Combine

/// Borderless window that can take keyboard focus (for Esc and the switches).
final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// Shows the panel as a speech bubble just under the menu bar icon, arrow pointing at it.
/// Closes when you click anywhere else, press Esc, or click the icon again.
@MainActor
final class MenuPanelController: NSObject, NSWindowDelegate {
    /// Space between the bottom of the menu bar icon and the tip of the arrow.
    private let gapBelowIcon: CGFloat = 4

    private let panel: KeyablePanel
    private let hosting: NSHostingController<PanelContainer>
    private let layout: PanelLayout
    private var size = CGSize(width: BubbleMetrics.width, height: 480)
    private weak var anchor: NSStatusBarButton?
    private var lastHide = Date.distantPast
    private var subscriptions = Set<AnyCancellable>()

    var isVisible: Bool { panel.isVisible }

    /// - observing: when any of these change, the panel re-measures its height.
    init(content: PanelView, observing publishers: [ObservableObjectPublisher]) {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: BubbleMetrics.width, height: 480),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        let layout = PanelLayout()
        self.layout = layout
        hosting = NSHostingController(rootView: PanelContainer(layout: layout, content: content))
        hosting.sizingOptions = []   // the panel is sized by measure() instead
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

        hosting.view.frame = NSRect(origin: .zero, size: size)
        hosting.view.autoresizingMask = [.width, .height]
        panel.contentView = hosting.view

        for publisher in publishers {
            publisher
                .receive(on: DispatchQueue.main)   // objectWillChange fires before the change lands
                .sink { [weak self] _ in
                    let controller = self
                    Task { @MainActor in controller?.remeasure() }
                }
                .store(in: &subscriptions)
        }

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
        measure()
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

    // MARK: Sizing and position

    /// Asks SwiftUI how tall the content wants to be at the panel's width.
    private func measure() {
        let fitted = hosting.sizeThatFits(in: CGSize(width: BubbleMetrics.width, height: 4000))
        if fitted.height > 20 {
            size = CGSize(width: BubbleMetrics.width, height: ceil(fitted.height))
        }
    }

    private func remeasure() {
        let old = size
        measure()
        if size != old && panel.isVisible { reposition() }
    }

    /// Keeps the arrow tip just under the icon, and the panel on screen.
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
        layout.arrowX = iconRect.midX - x
        let top = iconRect.minY - gapBelowIcon
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}
