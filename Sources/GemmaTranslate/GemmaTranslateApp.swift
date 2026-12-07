import AppKit
import Combine
import SwiftUI

@main
@MainActor
final class GemmaTranslateApp: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var panelController: FloatingPanelController!
    private var statusItem: NSStatusItem?
    private var statusMenuItem: NSMenuItem?
    private var statusObserver: AnyCancellable?

    static func main() {
        let app = NSApplication.shared
        let delegate = GemmaTranslateApp()
        app.delegate = delegate
        // Run as background/accessory app by default so closing the window keeps it running silently
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        appState = AppState()
        panelController = FloatingPanelController(appState: appState)

        appState.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.applyMenuBarVisibility(visible)
        }
        applyMenuBarVisibility(appState.showMenuBarIcon)

        statusObserver = appState.$serverStatus.sink { [weak self] status in
            self?.statusMenuItem?.title = "Model: \(status.label)"
        }

        // Launch silently in the background when started as a macOS Login Item
        if !Self.wasLaunchedAsLoginItem() {
            panelController.showTranslatorWindow()
        }

        // Warm up Gemma 4 E4B in background so first Cmd+C Cmd+C is instant
        appState.warmUpModelIfAvailable()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Re-opening GemmaTranslate from Spotlight or /Applications brings up the translator window
        // even when both the Dock icon and Menu Bar icon are hidden.
        panelController.showTranslatorWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.shutdown()
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        let prop = event.paramDescriptor(forKeyword: keyAEPropData)
        return prop?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    // MARK: - Menu Bar (System Tray)

    private func applyMenuBarVisibility(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                setupMenuBarItem()
            }
        } else {
            if let existing = statusItem {
                NSStatusBar.system.removeStatusItem(existing)
                statusItem = nil
                statusMenuItem = nil
            }
        }
    }

    private func setupMenuBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "translate", accessibilityDescription: "GemmaTranslate")
                ?? NSImage(systemSymbolName: "globe", accessibilityDescription: "GemmaTranslate")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "GemmaTranslate (Press ⌘C twice anywhere to translate)"
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open GemmaTranslate", action: #selector(openTranslatorAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let translateClipItem = NSMenuItem(title: "Translate Clipboard to English", action: #selector(translateClipboardAction), keyEquivalent: "")
        translateClipItem.target = self
        menu.addItem(translateClipItem)

        menu.addItem(.separator())

        let modelStatus = NSMenuItem(title: "Model: \(appState.serverStatus.label)", action: nil, keyEquivalent: "")
        modelStatus.isEnabled = false
        menu.addItem(modelStatus)
        self.statusMenuItem = modelStatus

        let unloadItem = NSMenuItem(title: "Unload Gemma 4 from Memory", action: #selector(unloadModelAction), keyEquivalent: "")
        unloadItem.target = self
        menu.addItem(unloadItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let hideTrayItem = NSMenuItem(title: "Hide Menu Bar Icon (Keep Running)", action: #selector(hideMenuBarIconAction), keyEquivalent: "")
        hideTrayItem.target = self
        menu.addItem(hideTrayItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit GemmaTranslate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    // MARK: - Application Main Menu (for native Cmd+C / Cmd+V / Cmd+A / Cmd+Z in TextEditor)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        let aboutItem = NSMenuItem(title: "About GemmaTranslate", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())

        appMenu.addItem(NSMenuItem(title: "Hide GemmaTranslate", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let quitItem = NSMenuItem(title: "Quit GemmaTranslate", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenu.addItem(quitItem)

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu

        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenuItem.submenu = windowMenu
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        NSApp.mainMenu = mainMenu
    }

    @objc private func openTranslatorAction() {
        panelController.showTranslatorWindow()
    }

    @objc private func translateClipboardAction() {
        appState.translateClipboardNow()
    }

    @objc private func unloadModelAction() {
        appState.unloadModel()
    }

    @objc private func openSettingsAction() {
        panelController.showSettingsWindow()
    }

    @objc private func hideMenuBarIconAction() {
        appState.showMenuBarIcon = false
    }
}
