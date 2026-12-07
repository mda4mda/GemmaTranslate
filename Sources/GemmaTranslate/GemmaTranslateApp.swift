import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
final class GemmaTranslateApp: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var panelController: FloatingPanelController!
    private var statusItem: NSStatusItem?
    private var statusMenuItem: NSMenuItem?
    private var statusObserver: AnyCancellable?
    private var pendingOpenURLs: [URL] = []

    static func main() {
        let app = NSApplication.shared
        let delegate = GemmaTranslateApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        appState = AppState()
        panelController = FloatingPanelController(appState: appState)

        // Register system-wide macOS Services provider
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()

        appState.onMenuBarVisibilityChanged = { [weak self] visible in
            self?.applyMenuBarVisibility(visible)
        }
        applyMenuBarVisibility(appState.showMenuBarIcon)

        statusObserver = appState.$serverStatus.sink { [weak self] status in
            self?.statusMenuItem?.title = "Model: \(status.label)"
        }

        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            handleOpenedURLs(urls)
        } else if !Self.wasLaunchedAsLoginItem() {
            panelController.showTranslatorWindow()
        }

        appState.warmUpModelIfAvailable()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if appState == nil {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        handleOpenedURLs(urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if appState == nil {
            pendingOpenURLs.append(url)
            return true
        }
        handleOpenedURLs([url])
        return true
    }

    private func handleOpenedURLs(_ urls: [URL]) {
        guard let first = urls.first(where: { DocumentTranslator.isSupported(url: $0) }) ?? urls.first else {
            panelController.showTranslatorWindow()
            return
        }
        appState.handleIncomingDocument(url: first, autoStart: true)
    }

    // MARK: - macOS System-Wide Services (Right-Click -> Services)

    @objc func translateDocumentService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        var foundURL: URL?
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            foundURL = first
        } else if let paths = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String],
                  let first = paths.first {
            foundURL = URL(fileURLWithPath: first)
        } else if let str = pboard.string(forType: .fileURL), let u = URL(string: str) {
            foundURL = u
        }

        guard let docURL = foundURL else {
            error.pointee = "No document file was provided to GemmaTranslate." as NSString
            return
        }
        appState.handleIncomingDocument(url: docURL, autoStart: true)
    }

    @objc func translateSelectionService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pboard.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error.pointee = "No text selected." as NSString
            return
        }
        appState.handleDoubleCopy(text: text)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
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
            button.toolTip = "GemmaTranslate (Press ⌘C twice anywhere or right-click a Word/PDF doc)"
        }

        let menu = NSMenu()

        let openItem = NSMenuItem(title: "Open GemmaTranslate", action: #selector(openTranslatorAction), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let translateClipItem = NSMenuItem(title: "Translate Clipboard to English", action: #selector(translateClipboardAction), keyEquivalent: "")
        translateClipItem.target = self
        menu.addItem(translateClipItem)

        let translateDocItem = NSMenuItem(title: "Translate Word / PDF Document…", action: #selector(chooseDocumentAction), keyEquivalent: "")
        translateDocItem.target = self
        menu.addItem(translateDocItem)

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

    // MARK: - Application Main Menu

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

        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu
        let openDocMenuItem = NSMenuItem(title: "Translate Word / PDF Document…", action: #selector(chooseDocumentAction), keyEquivalent: "o")
        openDocMenuItem.target = self
        fileMenu.addItem(openDocMenuItem)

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

    @objc private func chooseDocumentAction() {
        panelController.showTranslatorWindow()
        let panel = NSOpenPanel()
        panel.title = "Choose a Word Document or PDF to Translate"
        panel.allowedContentTypes = [
            .pdf,
            UTType(filenameExtension: "docx") ?? .data,
            UTType(filenameExtension: "doc") ?? .data,
            .rtf,
            .plainText
        ]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.handleIncomingDocument(url: url, autoStart: true)
        }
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
