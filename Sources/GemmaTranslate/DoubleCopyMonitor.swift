import AppKit
import ApplicationServices
import Foundation

@MainActor
final class DoubleCopyMonitor {
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var pasteboardTimer: Timer?
    private var accessibilityTimer: Timer?

    private var lastCmdCTime: TimeInterval = 0
    private var lastTriggerTime: TimeInterval = 0

    // Pasteboard double-copy fallback state (works even before Accessibility permission is granted)
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var lastPasteboardChangeTime: TimeInterval = 0
    private var lastCopiedString: String?
    private var ignoredChangeCount: Int?

    var doubleCopyWindow: TimeInterval = 0.55
    var onDoubleCopy: ((String) -> Void)?
    var onAccessibilityChanged: ((Bool) -> Void)?

    func start() {
        stop()
        lastChangeCount = NSPasteboard.general.changeCount
        updateAccessibilityState()
        installKeyMonitors()
        startPasteboardFallbackTimer()

        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkAccessibilityTransition()
            }
        }
    }

    func stop() {
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
        pasteboardTimer?.invalidate()
        pasteboardTimer = nil
        accessibilityTimer?.invalidate()
        accessibilityTimer = nil
    }

    /// Call right after GemmaTranslate itself writes to NSPasteboard so it won't re-trigger translation.
    func markInternalPasteboardWrite() {
        let current = NSPasteboard.general.changeCount
        ignoredChangeCount = current
        lastChangeCount = current
    }

    static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPrompt() {
        // 1. Call AXIsProcessTrustedWithOptions with prompt + perform a lightweight Accessibility API probe
        //    so macOS TCC registers GemmaTranslate in the Privacy & Security -> Accessibility list.
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        let systemWide = AXUIElementCreateSystemWide()
        var focusedApp: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp)

        // Attempt a transient active CGEvent tap to ensure TCC registers our bundle under Accessibility
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
            userInfo: nil
        ) {
            CFMachPortInvalidate(tap)
        }

        // 2. Open System Settings directly to Privacy & Security -> Accessibility
        //    (Exact macOS System Settings SecurityPrivacyExtension anchor.)
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private var wasTrusted: Bool = false

    private func updateAccessibilityState() {
        let trusted = Self.isAccessibilityTrusted()
        wasTrusted = trusted
        onAccessibilityChanged?(trusted)
    }

    private func checkAccessibilityTransition() {
        let trusted = Self.isAccessibilityTrusted()
        if trusted != wasTrusted {
            wasTrusted = trusted
            onAccessibilityChanged?(trusted)
            if trusted {
                installKeyMonitors()
            }
        }
    }

    private func installKeyMonitors() {
        if let m = globalKeyMonitor {
            NSEvent.removeMonitor(m)
            globalKeyMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }

        // Global monitor requires Accessibility permission; if not yet granted, macOS silently ignores it
        // and the pasteboard double-copy fallback handles Cmd+C twice automatically.
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleKeyEvent(event)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyEvent(event)
            return event
        }
    }

    private func handleKeyEvent(_ event: NSEvent) {
        // Key code 8 is 'c' on ANSI/ISO/JIS keyboards (layout-independent)
        guard event.keyCode == 8, !event.isARepeat else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == .command else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastCmdCTime <= doubleCopyWindow && (now - lastTriggerTime) > 0.6 {
            lastCmdCTime = 0
            lastTriggerTime = now

            // Give the frontmost app ~90ms to finish writing selection to the pasteboard
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
                guard let self else { return }
                self.lastChangeCount = NSPasteboard.general.changeCount
                if let text = Self.readPasteboardText() {
                    self.onDoubleCopy?(text)
                }
            }
        } else {
            lastCmdCTime = now
        }
    }

    private func startPasteboardFallbackTimer() {
        pasteboardTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
    }

    private func pollPasteboard() {
        let count = NSPasteboard.general.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        if let ignored = ignoredChangeCount, count == ignored {
            ignoredChangeCount = nil
            lastPasteboardChangeTime = 0
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        // If keystroke monitor already triggered moments ago, skip
        if now - lastTriggerTime <= 0.65 {
            lastPasteboardChangeTime = 0
            return
        }

        guard let text = Self.readPasteboardText() else {
            lastPasteboardChangeTime = 0
            lastCopiedString = nil
            return
        }

        // Two rapid copies of the same highlighted text within window -> Cmd+C twice!
        let fallbackWindow = max(doubleCopyWindow, 0.65)
        if (now - lastPasteboardChangeTime) <= fallbackWindow,
           let previous = lastCopiedString,
           previous == text {
            lastPasteboardChangeTime = 0
            lastTriggerTime = now
            onDoubleCopy?(text)
        } else {
            lastPasteboardChangeTime = now
            lastCopiedString = text
        }
    }

    static func readPasteboardText() -> String? {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : raw
    }
}
