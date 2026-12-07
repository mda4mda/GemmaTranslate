import AppKit
import SwiftUI

final class KeyablePanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Native macOS translucent frosted-glass backdrop for SwiftUI views.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    private var panel: KeyablePanel?
    private var settingsWindow: NSWindow?
    private let appState: AppState
    private let uiHover = UIHoverModel()

    init(appState: AppState) {
        self.appState = appState
        super.init()
        appState.onRequestShowWindow = { [weak self] in
            self?.showTranslatorWindow()
        }
        appState.onRequestHideWindow = { [weak self] in
            self?.hideTranslatorWindow()
        }
        appState.onPinnedChanged = { [weak self] pinned in
            self?.panel?.level = pinned ? .floating : .normal
            self?.settingsWindow?.level = pinned ? .floating : .normal
        }
        appState.onDockIconPolicyChanged = { [weak self] _ in
            self?.updateActivationPolicy()
        }
    }

    func showTranslatorWindow() {
        let panel = ensurePanel()
        positionOnActiveScreenIfHidden(panel)
        panel.level = appState.isPinned ? .floating : .normal
        if appState.showDockIconWhenOpen {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func toggleTranslatorWindow() {
        if let panel, panel.isVisible && panel.isKeyWindow {
            hideTranslatorWindow()
        } else {
            showTranslatorWindow()
        }
    }

    func hideTranslatorWindow() {
        panel?.orderOut(nil)
        updateActivationPolicy()
    }

    func showSettingsWindow() {
        if let win = settingsWindow {
            if appState.showDockIconWhenOpen {
                NSApp.setActivationPolicy(.regular)
            }
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(appState: appState)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "GemmaTranslate Settings"
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.level = appState.isPinned ? .floating : .normal
        win.setContentSize(NSSize(width: 580, height: 680))
        win.center()
        self.settingsWindow = win

        if appState.showDockIconWhenOpen {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func updateActivationPolicy() {
        let anyVisible = (panel?.isVisible == true) || (settingsWindow?.isVisible == true)
        let desired: NSApplication.ActivationPolicy = (anyVisible && appState.showDockIconWhenOpen) ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        updateActivationPolicy()
        return false
    }

    private func ensurePanel() -> KeyablePanel {
        if let existing = panel { return existing }

        let rootView = TranslatorView(
            appState: appState,
            ui: uiHover,
            onOpenSettings: { [weak self] in self?.showSettingsWindow() },
            onClose: { [weak self] in self?.hideTranslatorWindow() }
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.contentViewController = hosting
        p.title = "GemmaTranslate"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.minSize = NSSize(width: 800, height: 420)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.delegate = self
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = appState.isPinned ? .floating : .normal
        p.onEscape = { [weak self] in
            self?.hideTranslatorWindow()
        }

        self.panel = p
        return p
    }

    private func positionOnActiveScreenIfHidden(_ panel: NSPanel) {
        guard !panel.isVisible else { return }
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first { NSMouseInRect(mouseLoc, $0.frame, false) } ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.midY - size.height / 2 + 40
        panel.setFrameOrigin(NSPoint(x: x, y: max(visible.minY + 20, min(y, visible.maxY - size.height - 20))))
    }
}
